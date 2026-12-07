import 'dart:async';
import 'dart:math' as math;

import 'package:camera/camera.dart';
import 'package:flutter/material.dart';
import 'package:permission_handler/permission_handler.dart';
import 'package:vibration/vibration.dart';

import '../models/detection_result.dart';
import '../services/database_service.dart';
import '../services/detection_service.dart';
import '../services/ocr_service.dart';
import '../services/stt_service.dart';
import '../services/tts_service.dart';
import '../widgets/detection_overlay.dart';
import 'database_screen.dart';

class _LaneInfo {
  double score = 0.0;
  DetectionResult? primary;
}

class HomeScreen extends StatefulWidget {
  final List<CameraDescription> cameras;

  const HomeScreen({super.key, required this.cameras});

  @override
  State<HomeScreen> createState() => _HomeScreenState();
}

class _HomeScreenState extends State<HomeScreen> with WidgetsBindingObserver {
  static const double _alertHeightThreshold = 0.35;
  static const double _alertConfidenceThreshold = 0.55;
  static const Duration _alertCooldown = Duration(seconds: 3);
  static const Duration _duplicateWindow = Duration(seconds: 10);
  static const Duration _announceCooldown = Duration(seconds: 3);
  static const Duration _labelRepeatWindow = Duration(seconds: 8);
  static const Duration _escapeCooldown = Duration(milliseconds: 2600);
  static const Duration _escapeRepeatWindow = Duration(seconds: 5);
  static const Duration _inferenceInterval = Duration(milliseconds: 200);

  final DetectionService _detector = DetectionService();
  final OcrService _ocr = OcrService();
  final TtsService _tts = TtsService();
  final SttService _stt = SttService();

  CameraController? _controller;
  CameraImage? _latestFrame;
  List<DetectionResult> _detections = [];
  int _sensorRotation = 90;

  bool _cameraReady = false;
  bool _cameraStarting = false;
  bool _permissionsGranted = false;
  bool _permissionDenied = false;
  bool _inferenceBusy = false;
  bool _ocrBusy = false;
  bool _readingText = false;
  bool _listening = false;
  bool _startingListen = false;
  bool _autoAnnounce = true;
  bool _escapeMode = false;
  bool _doorWasVisible = false;
  bool _disposed = false;

  String _status = 'Starting BlindGuard...';
  String _lastSpoken = '';
  DateTime _lastInference = DateTime.fromMillisecondsSinceEpoch(0);
  DateTime? _lastAlertTime;
  DateTime? _lastAnnounceTime;
  DateTime? _lastEscapeTime;
  String _lastAlertMessage = '';
  String _lastEscapeMessage = '';
  final Map<String, DateTime> _lastSpokenByKey = {};

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _bootstrap();
  }

  Future<void> _bootstrap() async {
    final statuses = await [
      Permission.camera,
      Permission.microphone,
      Permission.location,
    ].request();

    final cameraOk = statuses[Permission.camera]?.isGranted ?? false;
    final micOk = statuses[Permission.microphone]?.isGranted ?? false;

    if (!mounted) return;

    if (!cameraOk || !micOk) {
      setState(() {
        _permissionDenied = true;
        _status = 'Camera and microphone permissions are required.';
      });
      return;
    }

    _permissionsGranted = true;

    await _tts.init();
    await _stt.init();
    await DatabaseService.instance.init();

    try {
      await _detector.load();
    } catch (e) {
      if (mounted) {
        setState(() => _status = 'Failed to load model: $e');
      }
      return;
    }

    await _startCamera();

    if (mounted && _cameraReady) {
      await _speakAndShow(
        'BlindGuard is ready. Tap Exit Guide or say help for commands.',
      );
    }
  }

  Future<void> _startCamera() async {
    if (_cameraStarting || _controller != null) return;
    if (widget.cameras.isEmpty) {
      if (mounted) setState(() => _status = 'No camera found on this device.');
      return;
    }
    _cameraStarting = true;
    try {
      final description = widget.cameras.firstWhere(
        (c) => c.lensDirection == CameraLensDirection.back,
        orElse: () => widget.cameras.first,
      );
      _sensorRotation = description.sensorOrientation;

      CameraController controller;
      try {
        controller = CameraController(
          description,
          ResolutionPreset.high,
          enableAudio: false,
          imageFormatGroup: ImageFormatGroup.yuv420,
        );
        await controller.initialize();
      } catch (_) {
        controller = CameraController(
          description,
          ResolutionPreset.medium,
          enableAudio: false,
          imageFormatGroup: ImageFormatGroup.yuv420,
        );
        await controller.initialize();
      }

      if (!mounted || _disposed) {
        await controller.dispose();
        return;
      }

      _controller = controller;
      await controller.startImageStream(_onFrame);

      if (mounted) {
        setState(() {
          _cameraReady = true;
          _status = _escapeMode ? 'Exit Guide active' : 'Scanning surroundings';
        });
      }
    } catch (e) {
      _controller = null;
      if (mounted) setState(() => _status = 'Camera error: $e');
    } finally {
      _cameraStarting = false;
    }
  }

  Future<void> _releaseCamera({bool update = true}) async {
    final controller = _controller;
    _controller = null;
    _cameraReady = false;
    if (controller == null) return;

    if (update && mounted) {
      setState(() {});
      await Future.delayed(const Duration(milliseconds: 50));
    }

    try {
      if (controller.value.isStreamingImages) {
        await controller.stopImageStream();
      }
    } catch (_) {}
    try {
      await controller.dispose();
    } catch (_) {}
  }

  void _onFrame(CameraImage image) {
    _latestFrame = image;
    if (_disposed || _inferenceBusy || _ocrBusy || !_detector.isLoaded) return;

    final now = DateTime.now();
    if (now.difference(_lastInference) < _inferenceInterval) return;
    _lastInference = now;
    _inferenceBusy = true;

    try {
      final results = _detector.detect(image, _sensorRotation);
      if (mounted && !_disposed) {
        setState(() => _detections = results);
      }
      if (results.isNotEmpty) {
        final top = [...results]..sort((a, b) => b.confidence.compareTo(a.confidence));
        for (final d in top.take(2)) {
          unawaited(DatabaseService.instance.logDetection(d, _directionFor(d)));
        }
      }
      if (_readingText && _tts.isSpeaking) return;
      _readingText = false;
      final alerted = _checkSafety(results);
      if (!alerted) {
        if (_escapeMode) {
          _guideEscape(results);
        } else {
          _announceDetections(results);
        }
      }
    } catch (_) {
    } finally {
      _inferenceBusy = false;
    }
  }

  String _directionFor(DetectionResult detection) {
    final centerX = detection.box.center.dx;
    if (centerX < 0.35) return 'on your left';
    if (centerX > 0.65) return 'on your right';
    return 'ahead';
  }

  bool _checkSafety(List<DetectionResult> results) {
    DetectionResult? closest;
    for (final d in results) {
      final isCriticalObstacle = d.isCritical &&
          d.confidence > _alertConfidenceThreshold &&
          d.box.height > _alertHeightThreshold;
      final isFrontWall = d.isWall &&
          d.confidence > 0.40 &&
          d.box.left < 0.45 &&
          d.box.right > 0.55 &&
          d.box.height > 0.62 &&
          d.box.bottom > 0.72;
      if ((isCriticalObstacle || isFrontWall) &&
          (closest == null || d.box.height > closest.box.height)) {
        closest = d;
      }
    }
    if (closest == null) return false;

    final now = DateTime.now();
    final lastTime = _lastAlertTime;
    final direction = _directionFor(closest);
    final message = closest.isWall
        ? 'Warning! Wall directly ahead.'
        : 'Warning! ${closest.label} very close $direction.';

    if (lastTime != null) {
      final elapsed = now.difference(lastTime);
      if (elapsed < _alertCooldown) return false;
      if (message == _lastAlertMessage && elapsed < _duplicateWindow) {
        return false;
      }
    }

    _lastAlertTime = now;
    _lastAlertMessage = message;
    _lastAnnounceTime = now;
    _lastEscapeTime = now;
    _lastSpokenByKey['${closest.label}|$direction'] = now;
    unawaited(
      DatabaseService.instance.logDetection(
        closest,
        direction,
        forceAlert: true,
      ),
    );
    unawaited(
      DatabaseService.instance.logVoiceOcr(
        eventType: 'safety_alert',
        inputText: closest.label,
        spokenResponse: message,
      ),
    );
    _raiseAlert(message);
    return true;
  }

  void _guideEscape(List<DetectionResult> results) {
    if (_listening || _ocrBusy) return;

    final left = _LaneInfo();
    final center = _LaneInfo();
    final right = _LaneInfo();

    DetectionResult? bestDoor;
    DetectionResult? closeStairs;

    for (final d in results) {
      if (d.isExit) {
        if (bestDoor == null ||
            (d.box.height * d.confidence) >
                (bestDoor.box.height * bestDoor.confidence)) {
          bestDoor = d;
        }
      }
    }

    final doorInCenter = bestDoor != null &&
        bestDoor.box.left < 0.58 &&
        bestDoor.box.right > 0.42;

    for (final d in results) {
      if (d.isExit) continue;

      if (d.label == 'stairs' && d.box.height > 0.22) {
        if (closeStairs == null || d.box.height > closeStairs.box.height) {
          closeStairs = d;
        }
      }

      if (!d.isObstacle) continue;
      if (d.isWall) {
        if (doorInCenter) {
          continue;
        }
        if (d.box.height < 0.55 && d.box.bottom < 0.68) {
          continue;
        }
      }
      if (d.box.height < 0.20 && d.box.bottom < 0.58) continue;

      final weight = d.box.height + (d.box.bottom > 0.72 ? 0.15 : 0.0);
      _accumulateLane(left, d, 0.0, 0.34, weight);
      _accumulateLane(center, d, 0.34, 0.66, weight);
      _accumulateLane(right, d, 0.66, 1.0, weight);
    }

    final doorNewlySpotted = bestDoor != null && !_doorWasVisible;
    _doorWasVisible = bestDoor != null;

    if (_tts.isSpeaking && !doorNewlySpotted) return;

    final now = DateTime.now();
    if (!doorNewlySpotted &&
        _lastEscapeTime != null &&
        now.difference(_lastEscapeTime!) < _escapeCooldown) {
      return;
    }

    String message;
    if (closeStairs != null) {
      final stairDir = _directionFor(closeStairs);
      message = 'Caution, stairs $stairDir. Step carefully.';
    } else if (bestDoor != null) {
      final doorDir = _directionFor(bestDoor);
      if (bestDoor.box.height > 0.55 &&
          doorDir == 'ahead' &&
          center.score < 0.35) {
        message = 'Exit door right in front of you. Reach forward.';
      } else if (center.score > 0.28 && center.primary != null) {
        final clearSide = left.score <= right.score ? 'left' : 'right';
        message =
            'Exit door $doorDir, ${center.primary!.label} ahead. Step $clearSide.';
      } else if (doorDir == 'ahead') {
        message = 'Exit door straight ahead. Walk forward.';
      } else {
        final turn = doorDir == 'on your left' ? 'left' : 'right';
        message = 'Exit door $doorDir. Turn slightly $turn and walk forward.';
      }
    } else if (center.score > 0.26 && center.primary != null) {
      final obs = center.primary!.label;
      if (left.score < 0.24 && left.score <= right.score) {
        message = '$obs ahead. Turn left, left path is clear.';
      } else if (right.score < 0.24) {
        message = '$obs ahead. Turn right, right path is clear.';
      } else if (left.score + 0.06 < right.score) {
        message = '$obs ahead. More room on your left, turn slowly left.';
      } else if (right.score + 0.06 < left.score) {
        message = '$obs ahead. More room on your right, turn slowly right.';
      } else {
        message = 'Blocked ahead by $obs. Turn slowly to find an open aisle.';
      }
    } else {
      if (left.score > 0.32 && left.primary != null && right.score < 0.25) {
        message =
            'Path ahead is clear, ${left.primary!.label} on your left. Walk forward and scan for exit.';
      } else if (right.score > 0.32 &&
          right.primary != null &&
          left.score < 0.25) {
        message =
            'Path ahead is clear, ${right.primary!.label} on your right. Walk forward and scan for exit.';
      } else {
        message =
            'Path ahead is clear. Walk forward and scan slowly for the exit door.';
      }
    }

    if (!doorNewlySpotted &&
        message == _lastEscapeMessage &&
        _lastEscapeTime != null &&
        now.difference(_lastEscapeTime!) < _escapeRepeatWindow) {
      return;
    }

    _lastEscapeTime = now;
    _lastEscapeMessage = message;
    if (doorNewlySpotted) {
      _vibrateShort(90);
    }
    _speakAndShow(message);
  }

  void _accumulateLane(
    _LaneInfo lane,
    DetectionResult d,
    double minX,
    double maxX,
    double weight,
  ) {
    final overlap = math.min(d.box.right, maxX) - math.max(d.box.left, minX);
    if (overlap <= 0.06) return;
    if (weight > lane.score) {
      lane.score = weight;
      lane.primary = d;
    }
  }

  void _announceDetections(List<DetectionResult> results) {
    if (!_autoAnnounce || _listening || _ocrBusy || results.isEmpty) return;
    if (_tts.isSpeaking) return;

    final now = DateTime.now();
    if (_lastAnnounceTime != null &&
        now.difference(_lastAnnounceTime!) < _announceCooldown) {
      return;
    }
    if (_lastAlertTime != null &&
        now.difference(_lastAlertTime!) < _announceCooldown) {
      return;
    }

    final sorted = [...results]
      ..sort((a, b) => b.confidence.compareTo(a.confidence));

    final phrases = <String>[];
    final seenInBatch = <String>{};

    for (final d in sorted) {
      final direction = _directionFor(d);
      final key = '${d.label}|$direction';
      if (!seenInBatch.add(key)) continue;

      final lastSpoken = _lastSpokenByKey[key];
      if (lastSpoken != null &&
          now.difference(lastSpoken) < _labelRepeatWindow) {
        continue;
      }

      phrases.add('${d.label} $direction');
      _lastSpokenByKey[key] = now;
      if (phrases.length == 3) break;
    }

    if (phrases.isEmpty) return;

    _lastAnnounceTime = now;
    _speakAndShow('${phrases.join(', ')}.');
  }

  Future<void> _vibrateShort(int ms) async {
    final hasVibrator = await Vibration.hasVibrator();
    if (hasVibrator == true) {
      Vibration.vibrate(duration: ms);
    }
  }

  Future<void> _speakAndShow(String message) async {
    if (mounted && !_disposed) {
      setState(() => _lastSpoken = message);
    }
    await _tts.speak(message);
  }

  Future<void> _raiseAlert(String message) async {
    await _vibrateShort(500);
    await _tts.stop();
    await _speakAndShow(message);
  }

  Future<void> _toggleAutoAnnounce() async {
    final next = !_autoAnnounce;
    setState(() => _autoAnnounce = next);
    if (next) {
      _lastSpokenByKey.clear();
      await _speakAndShow('Object audio announcements enabled.');
    } else {
      _readingText = false;
      await _tts.stop();
      await _speakAndShow('Object audio announcements muted.');
    }
  }

  Future<void> _toggleEscapeMode() async {
    await _setEscapeMode(!_escapeMode);
  }

  Future<void> _setEscapeMode(bool enabled) async {
    _readingText = false;
    _doorWasVisible = false;
    _lastEscapeMessage = '';
    _lastEscapeTime = null;
    setState(() {
      _escapeMode = enabled;
      _status = enabled ? 'Exit Guide active' : 'Scanning surroundings';
    });
    unawaited(
      DatabaseService.instance
          .updateSessionMode(enabled ? 'exit_guide' : 'scan'),
    );
    await _tts.stop();
    if (enabled) {
      await _vibrateShort(100);
      await _speakAndShow(
        'Exit guide active. Hold your phone forward and scan slowly to find the exit door.',
      );
    } else {
      _lastSpokenByKey.clear();
      await _speakAndShow('Exit guide turned off.');
    }
  }

  Future<void> _beginListening() async {
    if (_listening || _startingListen) return;
    _startingListen = true;
    try {
      if (!_stt.isAvailable) {
        final ok = await _stt.init();
        if (!ok) {
          final reason = _stt.initError.isEmpty ? '' : ' (${_stt.initError})';
          if (mounted && !_disposed) {
            setState(() => _status = 'Speech unavailable$reason');
          }
          await _speakAndShow('Speech recognition is not available on this device.');
          return;
        }
      }
      _readingText = false;
      await _tts.stop();
      await Future.delayed(const Duration(milliseconds: 250));
      await _vibrateShort(60);
      if (!mounted) return;
      setState(() {
        _listening = true;
        _status = 'Listening for command...';
      });
      await _stt.listen(
        onPartial: (words) {
          if (mounted && !_disposed) {
            setState(() => _status = 'Listening: $words');
          }
        },
        onFinal: (words) {
          if (mounted) setState(() => _listening = false);
          _handleCommand(words);
        },
        onError: (errorMsg) {
          if (mounted) {
            setState(() {
              _listening = false;
              _status = 'Voice error: $errorMsg';
            });
          }
          _handleSpeechError(errorMsg);
        },
        onDone: () {
          if (mounted) setState(() => _listening = false);
        },
      );
    } finally {
      _startingListen = false;
    }
  }

  Future<void> _handleSpeechError(String errorMsg) async {
    if (errorMsg == 'error_network' || errorMsg == 'error_network_timeout') {
      await _speakAndShow('Voice recognition needs an internet connection.');
    } else if (errorMsg == 'error_no_match' || errorMsg == 'error_speech_timeout') {
      await _speakAndShow('I did not hear anything. Please try again.');
    } else if (errorMsg == 'error_permission') {
      await _speakAndShow('Microphone permission is required for voice commands.');
    } else {
      await _speakAndShow('Voice command failed. Error: $errorMsg');
    }
  }

  Future<void> _endListening() async {
    if (!_listening) return;
    await _stt.stop();
    if (mounted) setState(() => _listening = false);
  }

  Future<void> _handleCommand(String raw) async {
    final text = raw.toLowerCase().trim();
    if (text.isEmpty) {
      await _speakAndShow('I did not hear anything. Please try again.');
      return;
    }

    if (mounted && !_disposed) {
      setState(() => _status = 'Heard: $text');
    }

    unawaited(
      DatabaseService.instance.logVoiceOcr(
        eventType: 'voice_command',
        inputText: text,
        spokenResponse: 'Processed voice command',
      ),
    );

    if (text.contains('history') || text.contains('database')) {
      await _openDatabaseScreen();
      return;
    }

    if (text.contains('stop exit') ||
        text.contains('exit off') ||
        text.contains('cancel exit') ||
        text.contains('normal mode')) {
      await _setEscapeMode(false);
      return;
    }

    if (text.contains('escape') ||
        text.contains('exit') ||
        text.contains('find door') ||
        text.contains('find the door') ||
        text.contains('get out') ||
        text.contains('way out') ||
        text.contains('guide me')) {
      await _setEscapeMode(true);
      return;
    }

    if (text.contains('unmute') ||
        text.contains('audio on') ||
        text.contains('voice on')) {
      setState(() => _autoAnnounce = true);
      _lastSpokenByKey.clear();
      await _speakAndShow('Object audio announcements enabled.');
      return;
    }

    if (text.contains('mute') ||
        text.contains('audio off') ||
        text.contains('voice off')) {
      setState(() => _autoAnnounce = false);
      _readingText = false;
      await _tts.stop();
      await _speakAndShow('Object audio announcements muted.');
      return;
    }

    if (text.contains('stop') || text.contains('quiet')) {
      _readingText = false;
      await _tts.stop();
      return;
    }

    if (text.contains('help')) {
      await _speakAndShow(
        'You can say: find exit, escape room, read the text in front of me, describe scene, mute, unmute, stop, or help.',
      );
      return;
    }

    final wantsRead = text.contains('read') ||
        text.contains('written') ||
        text.contains('what does it say') ||
        text.contains('scan text') ||
        (text.contains('red') &&
            (text.contains('text') ||
                text.contains('sign') ||
                text.contains('front') ||
                text.contains('this')));
    if (wantsRead) {
      await _readSign();
      return;
    }

    final wantsDescribe = text.contains('describe') ||
        text.contains('what is around') ||
        text.contains("what's around");
    if (wantsDescribe) {
      await _describeScene();
      return;
    }

    await _speakAndShow('Command not recognized. Say help to hear available commands.');
  }

  Future<void> _readSign() async {
    if (_latestFrame == null) {
      await _speakAndShow('The camera is not ready yet.');
      return;
    }
    _ocrBusy = true;
    if (mounted && !_disposed) {
      setState(() => _status = 'Reading text...');
    }

    String text = '';
    try {
      for (var attempt = 0; attempt < 3; attempt++) {
        final frame = _latestFrame;
        if (frame != null) {
          text = await _ocr.readText(frame, _sensorRotation);
          if (text.isNotEmpty) break;
        }
        if (attempt < 2) {
          await Future.delayed(const Duration(milliseconds: 150));
        }
      }
    } finally {
      _ocrBusy = false;
      if (mounted && !_disposed) {
        setState(() => _status =
            _escapeMode ? 'Exit Guide active' : 'Scanning surroundings');
      }
    }

    if (text.isEmpty) {
      await _speakAndShow('No text found. Hold steady, move closer, and try again.');
      return;
    }
    final spoken = text.length > 3000 ? text.substring(0, 3000) : text;
    unawaited(
      DatabaseService.instance.logVoiceOcr(
        eventType: 'ocr_read',
        inputText: 'OCR scan',
        spokenResponse: spoken,
      ),
    );
    _readingText = true;
    await _speakAndShow('It says: $spoken');
  }

  Future<void> _describeScene() async {
    final sorted = [..._detections]
      ..sort((a, b) => b.confidence.compareTo(a.confidence));
    final unique = <String>[];
    for (final d in sorted) {
      final phrase = '${d.label} ${_directionFor(d)}';
      if (!unique.contains(phrase)) {
        unique.add(phrase);
      }
      if (unique.length == 5) break;
    }

    if (unique.isEmpty) {
      await _speakAndShow('I do not see any objects right now.');
      return;
    }
    await _speakAndShow('I can see: ${unique.join(', ')}.');
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (!_permissionsGranted) return;
    if (state == AppLifecycleState.inactive || state == AppLifecycleState.paused) {
      _releaseCamera();
      _readingText = false;
      _tts.stop();
    } else if (state == AppLifecycleState.resumed) {
      _startCamera();
    }
  }

  @override
  void dispose() {
    _disposed = true;
    WidgetsBinding.instance.removeObserver(this);
    _releaseCamera(update: false);
    _detector.dispose();
    _ocr.dispose();
    _tts.dispose();
    _stt.dispose();
    unawaited(DatabaseService.instance.close());
    super.dispose();
  }

  Future<void> _openDatabaseScreen() async {
    _readingText = false;
    await _tts.stop();
    await _releaseCamera();
    if (!mounted) return;
    await Navigator.of(context).push(
      MaterialPageRoute(builder: (_) => const DatabaseScreen()),
    );
    if (mounted && !_disposed && _permissionsGranted) {
      await _startCamera();
    }
  }

  Widget _buildTopControls() {
    return Row(
      children: [
        Expanded(
          child: Semantics(
            button: true,
            toggled: _autoAnnounce,
            label: _autoAnnounce
                ? 'Auto audio on. Tap to mute.'
                : 'Auto audio muted. Tap to enable.',
            child: InkWell(
              onTap: _toggleAutoAnnounce,
              child: Container(
                color: _autoAnnounce
                    ? const Color(0xFF1B5E20)
                    : const Color(0xFF424242),
                padding:
                    const EdgeInsets.symmetric(horizontal: 8, vertical: 12),
                child: Row(
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    Icon(
                      _autoAnnounce ? Icons.volume_up : Icons.volume_off,
                      color: Colors.white,
                      size: 20,
                    ),
                    const SizedBox(width: 5),
                    Text(
                      _autoAnnounce ? 'Audio: ON' : 'Audio: OFF',
                      style: const TextStyle(
                        fontSize: 15,
                        fontWeight: FontWeight.bold,
                        color: Colors.white,
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
        const SizedBox(width: 2),
        Expanded(
          child: Semantics(
            button: true,
            toggled: _escapeMode,
            label: _escapeMode
                ? 'Exit Guide active. Tap to turn off.'
                : 'Exit Guide off. Tap to guide out of room.',
            child: InkWell(
              onTap: _toggleEscapeMode,
              child: Container(
                color: _escapeMode
                    ? Colors.cyanAccent
                    : const Color(0xFF0D47A1),
                padding:
                    const EdgeInsets.symmetric(horizontal: 8, vertical: 12),
                child: Row(
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    Icon(
                      Icons.door_front_door_outlined,
                      color: _escapeMode ? Colors.black : Colors.white,
                      size: 20,
                    ),
                    const SizedBox(width: 5),
                    Text(
                      _escapeMode ? 'Exit Guide: ON' : 'Exit Guide: OFF',
                      style: TextStyle(
                        fontSize: 15,
                        fontWeight: FontWeight.bold,
                        color: _escapeMode ? Colors.black : Colors.white,
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
        const SizedBox(width: 2),
        Semantics(
          button: true,
          label: 'Open BlindGuard database and history.',
          child: InkWell(
            onTap: _openDatabaseScreen,
            child: Container(
              color: const Color(0xFF37474F),
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 12),
              child: const Row(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  Icon(Icons.storage, color: Colors.yellowAccent, size: 20),
                  SizedBox(width: 4),
                  Text(
                    'DB',
                    style: TextStyle(
                      fontSize: 15,
                      fontWeight: FontWeight.bold,
                      color: Colors.yellowAccent,
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ],
    );
  }

  Widget _buildPreview() {
    final controller = _controller;
    if (controller == null || !_cameraReady || !controller.value.isInitialized) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(
                _status,
                textAlign: TextAlign.center,
                style: const TextStyle(fontSize: 24, color: Colors.white),
              ),
              if (_permissionDenied) ...[
                const SizedBox(height: 24),
                ElevatedButton(
                  onPressed: openAppSettings,
                  style: ElevatedButton.styleFrom(
                    backgroundColor: Colors.yellowAccent,
                    foregroundColor: Colors.black,
                    padding: const EdgeInsets.symmetric(horizontal: 32, vertical: 20),
                  ),
                  child: const Text(
                    'Open Settings',
                    style: TextStyle(fontSize: 22, fontWeight: FontWeight.bold),
                  ),
                ),
              ],
            ],
          ),
        ),
      );
    }

    return Center(
      child: AspectRatio(
        aspectRatio: 1 / controller.value.aspectRatio,
        child: Stack(
          fit: StackFit.expand,
          children: [
            CameraPreview(controller),
            DetectionOverlay(detections: _detections),
          ],
        ),
      ),
    );
  }

  Widget _buildStatusBar() {
    final count = _detections.length;
    final header = _cameraReady
        ? '$_status  |  $count object${count == 1 ? '' : 's'}'
        : _status;
    return Semantics(
      liveRegion: true,
      child: Container(
        width: double.infinity,
        color: Colors.black,
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(
              header,
              textAlign: TextAlign.center,
              style: const TextStyle(
                fontSize: 18,
                fontWeight: FontWeight.w600,
                color: Colors.white,
              ),
            ),
            if (_lastSpoken.isNotEmpty) ...[
              const SizedBox(height: 4),
              Text(
                _lastSpoken,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                textAlign: TextAlign.center,
                style: TextStyle(
                  fontSize: 15,
                  color: _escapeMode ? Colors.cyanAccent : Colors.yellowAccent,
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }

  Widget _buildSpeakButton() {
    return Semantics(
      button: true,
      excludeSemantics: true,
      label: _listening ? 'Listening. Tap to stop.' : 'Tap to speak a command',
      onTap: _listening ? _endListening : _beginListening,
      child: GestureDetector(
        onTap: _listening ? _endListening : _beginListening,
        onLongPressStart: (_) {
          if (!_listening) {
            _beginListening();
          }
        },
        child: Container(
          width: double.infinity,
          height: 130,
          color: _listening ? Colors.redAccent : Colors.yellowAccent,
          alignment: Alignment.center,
          child: Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              Icon(
                _listening ? Icons.mic : Icons.mic_none,
                size: 48,
                color: Colors.black,
              ),
              const SizedBox(width: 16),
              Text(
                _listening ? 'Listening...' : 'Tap to Speak',
                style: const TextStyle(
                  fontSize: 28,
                  fontWeight: FontWeight.bold,
                  color: Colors.black,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: Colors.black,
      body: SafeArea(
        child: Column(
          children: [
            _buildTopControls(),
            Expanded(child: _buildPreview()),
            _buildStatusBar(),
            _buildSpeakButton(),
          ],
        ),
      ),
    );
  }
}
