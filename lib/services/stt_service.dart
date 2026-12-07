import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:speech_to_text/speech_to_text.dart';

class SttService {
  final SpeechToText _speech = SpeechToText();
  bool _available = false;
  String _initError = '';
  VoidCallback? _onDone;
  void Function(String words)? _onFinal;
  void Function(String words)? _onPartial;
  void Function(String errorMsg)? _onError;
  String _latestWords = '';
  bool _delivered = false;
  Timer? _doneDelayTimer;

  bool get isAvailable => _available;
  bool get isListening => _speech.isListening;
  String get initError => _initError;

  Future<bool> init() async {
    try {
      _initError = '';
      _available = await _speech.initialize(
        onStatus: (status) {
          if (status == SpeechToText.doneStatus) {
            _scheduleFinish();
          }
        },
        onError: (error) {
          _handleError(error.errorMsg);
        },
        options: [SpeechToText.androidNoBluetooth],
      );
    } catch (e) {
      _available = false;
      _initError = '$e';
    }
    return _available;
  }

  void _scheduleFinish() {
    if (_delivered) return;
    final words = _latestWords.trim();
    if (words.isNotEmpty) {
      _finishSession();
      return;
    }
    // SpeechToTextPlugin sends `doneNoResult` synchronously before posting
    // `notifyError`, so wait briefly to let any real error arrive first.
    _doneDelayTimer?.cancel();
    _doneDelayTimer = Timer(const Duration(milliseconds: 180), _finishSession);
  }

  void _handleError(String errorMsg) {
    _doneDelayTimer?.cancel();
    _doneDelayTimer = null;
    final words = _latestWords.trim();
    if (!_delivered && words.isNotEmpty) {
      _delivered = true;
      final cb = _onFinal;
      _clearSession();
      cb?.call(words);
      return;
    }
    if (!_delivered) {
      _delivered = true;
      final errCb = _onError;
      final doneCb = _onDone;
      _clearSession();
      if (errCb != null) {
        errCb(errorMsg);
      } else {
        doneCb?.call();
      }
    }
  }

  void _finishSession() {
    _doneDelayTimer?.cancel();
    _doneDelayTimer = null;
    final callback = _onFinal;
    final doneCb = _onDone;
    final words = _latestWords.trim();
    final shouldDeliver = !_delivered && callback != null;
    _delivered = true;
    _clearSession();
    if (shouldDeliver) {
      callback(words);
    }
    doneCb?.call();
  }

  void _clearSession() {
    _doneDelayTimer?.cancel();
    _doneDelayTimer = null;
    _onFinal = null;
    _onPartial = null;
    _onError = null;
    _onDone = null;
    _latestWords = '';
  }

  Future<void> listen({
    required void Function(String words) onFinal,
    required VoidCallback onDone,
    void Function(String words)? onPartial,
    void Function(String errorMsg)? onError,
    String? localeId,
  }) async {
    if (!_available) {
      onDone();
      return;
    }
    _doneDelayTimer?.cancel();
    _latestWords = '';
    _delivered = false;
    _onFinal = onFinal;
    _onPartial = onPartial;
    _onError = onError;
    _onDone = onDone;

    try {
      await _speech.listen(
        onResult: (result) {
          final words = result.recognizedWords.trim();
          if (words.isNotEmpty) {
            _latestWords = words;
            _onPartial?.call(words);
          }
          if (result.finalResult && !_delivered) {
            _delivered = true;
            final doneCb = _onDone;
            _clearSession();
            onFinal(words);
            doneCb?.call();
          }
        },
        listenOptions: SpeechListenOptions(
          listenMode: ListenMode.confirmation,
          partialResults: true,
          cancelOnError: false,
          listenFor: const Duration(seconds: 10),
          pauseFor: const Duration(seconds: 3),
          localeId: localeId,
        ),
      );
    } catch (e) {
      _handleError('$e');
    }
  }

  Future<void> stop() async {
    await _speech.stop();
  }

  Future<void> dispose() async {
    _clearSession();
    await _speech.cancel();
  }
}
