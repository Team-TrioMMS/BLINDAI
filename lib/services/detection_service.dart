import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui';

import 'package:camera/camera.dart';
import 'package:flutter/services.dart';
import 'package:tflite_flutter/tflite_flutter.dart';

import '../models/detection_result.dart';

class _RawBox {
  final double cx;
  final double cy;
  final double w;
  final double h;
  final double score;
  final int classId;

  const _RawBox(this.cx, this.cy, this.w, this.h, this.score, this.classId);
}

class _YoloRunner {
  final Interpreter interpreter;
  final List<String> labels;
  final int inputSize;
  final int channels;
  final int anchors;
  final bool transposed;
  final double confidenceThreshold;
  final List<List<List<double>>> output;

  _YoloRunner._({
    required this.interpreter,
    required this.labels,
    required this.inputSize,
    required this.channels,
    required this.anchors,
    required this.transposed,
    required this.confidenceThreshold,
    required this.output,
  });

  static Future<_YoloRunner> load({
    required String modelAsset,
    required String labelsAsset,
    required double confidenceThreshold,
  }) async {
    final labelText = await rootBundle.loadString(labelsAsset);
    final labels = labelText
        .split('\n')
        .map((e) => e.trim())
        .where((e) => e.isNotEmpty)
        .toList();

    final modelData = await rootBundle.load(modelAsset);
    final options = InterpreterOptions()..threads = 4;
    final interpreter = Interpreter.fromBuffer(
      modelData.buffer.asUint8List(modelData.offsetInBytes, modelData.lengthInBytes),
      options: options,
    );

    final inputShape = interpreter.getInputTensor(0).shape;
    final outputShape = interpreter.getOutputTensor(0).shape;

    final int inputSize = inputShape[1];
    final bool transposed;
    final int channels;
    final int anchors;
    if (outputShape[1] > outputShape[2]) {
      transposed = true;
      anchors = outputShape[1];
      channels = outputShape[2];
    } else {
      transposed = false;
      channels = outputShape[1];
      anchors = outputShape[2];
    }

    final output = List.generate(
      1,
      (_) => List.generate(
        outputShape[1],
        (_) => List<double>.filled(outputShape[2], 0.0),
      ),
    );

    return _YoloRunner._(
      interpreter: interpreter,
      labels: labels,
      inputSize: inputSize,
      channels: channels,
      anchors: anchors,
      transposed: transposed,
      confidenceThreshold: confidenceThreshold,
      output: output,
    );
  }

  List<DetectionResult> run(Float32List input) {
    interpreter.run(input.buffer, output);
    return _decode();
  }

  double _value(int channel, int anchor) {
    return transposed ? output[0][anchor][channel] : output[0][channel][anchor];
  }

  List<DetectionResult> _decode() {
    final classCount = channels - 4;
    final candidates = <_RawBox>[];

    for (var a = 0; a < anchors; a++) {
      var bestClass = -1;
      var bestScore = 0.0;
      for (var c = 0; c < classCount; c++) {
        final score = _value(4 + c, a);
        if (score > bestScore) {
          bestScore = score;
          bestClass = c;
        }
      }
      if (bestClass < 0 || bestScore < confidenceThreshold) {
        continue;
      }
      candidates.add(_RawBox(
        _value(0, a),
        _value(1, a),
        _value(2, a),
        _value(3, a),
        bestScore,
        bestClass,
      ));
    }

    if (candidates.isEmpty) {
      return const <DetectionResult>[];
    }

    candidates.sort((a, b) => b.score.compareTo(a.score));
    final limited = candidates.length > DetectionService.maxCandidates
        ? candidates.sublist(0, DetectionService.maxCandidates)
        : candidates;

    final pixelSpace = limited.any((r) => r.w > 2.0 || r.h > 2.0);
    final scale = pixelSpace ? 1.0 / inputSize : 1.0;

    final results = <DetectionResult>[];
    for (final r in limited) {
      final cx = r.cx * scale;
      final cy = r.cy * scale;
      final w = r.w * scale;
      final h = r.h * scale;

      final left = (cx - w / 2).clamp(0.0, 1.0).toDouble();
      final top = (cy - h / 2).clamp(0.0, 1.0).toDouble();
      final right = (cx + w / 2).clamp(0.0, 1.0).toDouble();
      final bottom = (cy + h / 2).clamp(0.0, 1.0).toDouble();

      if (right - left <= 0 || bottom - top <= 0) {
        continue;
      }

      final label = r.classId < labels.length ? labels[r.classId] : 'object';
      results.add(DetectionResult(
        classId: r.classId,
        label: label,
        confidence: r.score,
        box: Rect.fromLTRB(left, top, right, bottom),
      ));
    }

    return _nonMaxSuppression(results);
  }

  List<DetectionResult> _nonMaxSuppression(List<DetectionResult> detections) {
    detections.sort((a, b) => b.confidence.compareTo(a.confidence));
    final kept = <DetectionResult>[];
    for (final candidate in detections) {
      var keep = true;
      for (final existing in kept) {
        if (existing.classId == candidate.classId &&
            _iou(existing.box, candidate.box) > DetectionService.iouThreshold) {
          keep = false;
          break;
        }
      }
      if (keep) {
        kept.add(candidate);
      }
    }
    return kept;
  }

  double _iou(Rect a, Rect b) {
    final left = math.max(a.left, b.left);
    final top = math.max(a.top, b.top);
    final right = math.min(a.right, b.right);
    final bottom = math.min(a.bottom, b.bottom);
    final width = right - left;
    final height = bottom - top;
    if (width <= 0 || height <= 0) {
      return 0.0;
    }
    final intersection = width * height;
    final union = a.width * a.height + b.width * b.height - intersection;
    if (union <= 0) {
      return 0.0;
    }
    return intersection / union;
  }

  void dispose() {
    interpreter.close();
  }
}

class DetectionService {
  static const double confidenceThreshold = 0.35;
  static const double exitConfidenceThreshold = 0.33;
  static const double stairsConfidenceThreshold = 0.50;
  static const double wallConfidenceThreshold = 0.34;
  static const double indoorConfidenceThreshold = 0.35;
  static const double iouThreshold = 0.45;
  static const int maxCandidates = 100;

  _YoloRunner? _cocoRunner;
  _YoloRunner? _exitRunner;
  _YoloRunner? _indoorRunner;
  int _inputSize = 320;
  int _frameTick = 0;
  List<DetectionResult> _lastExitResults = const <DetectionResult>[];
  List<DetectionResult> _lastIndoorResults = const <DetectionResult>[];
  late Float32List _input;

  bool get isLoaded => _cocoRunner != null;
  bool get hasExitModel => _exitRunner != null;
  bool get hasIndoorModel => _indoorRunner != null;

  Future<void> load() async {
    final coco = await _YoloRunner.load(
      modelAsset: 'assets/models/yolov8n.tflite',
      labelsAsset: 'assets/models/labels.txt',
      confidenceThreshold: confidenceThreshold,
    );
    _inputSize = coco.inputSize;
    _input = Float32List(_inputSize * _inputSize * 3);
    _cocoRunner = coco;

    try {
      final exit = await _YoloRunner.load(
        modelAsset: 'assets/models/exit_detector.tflite',
        labelsAsset: 'assets/models/exit_labels.txt',
        confidenceThreshold: exitConfidenceThreshold,
      );
      if (exit.inputSize == _inputSize) {
        _exitRunner = exit;
      } else {
        exit.dispose();
      }
    } catch (_) {
      _exitRunner = null;
    }

    try {
      final indoor = await _YoloRunner.load(
        modelAsset: 'assets/models/indoor_items.tflite',
        labelsAsset: 'assets/models/indoor_labels.txt',
        confidenceThreshold: indoorConfidenceThreshold,
      );
      if (indoor.inputSize == _inputSize) {
        _indoorRunner = indoor;
      } else {
        indoor.dispose();
      }
    } catch (_) {
      _indoorRunner = null;
    }
  }

  List<DetectionResult> detect(CameraImage image, int rotation) {
    final coco = _cocoRunner;
    if (coco == null) {
      return const <DetectionResult>[];
    }
    _fillInput(image, rotation);
    final results = <DetectionResult>[...coco.run(_input)];

    final secondary = <_YoloRunner>[
      if (_exitRunner != null) _exitRunner!,
      if (_indoorRunner != null) _indoorRunner!,
    ];

    if (secondary.isNotEmpty) {
      final runner = secondary[_frameTick % secondary.length];
      _frameTick++;
      if (identical(runner, _exitRunner)) {
        final exitHits = <DetectionResult>[];
        for (final d in runner.run(_input)) {
          if (d.label == 'stairs' && d.confidence < stairsConfidenceThreshold) {
            continue;
          }
          if (d.label == 'wall' && d.confidence < wallConfidenceThreshold) {
            continue;
          }
          exitHits.add(d);
        }
        _lastExitResults = exitHits;
      } else if (identical(runner, _indoorRunner)) {
        _lastIndoorResults = runner.run(_input);
      }
    }

    results.addAll(_lastExitResults);
    results.addAll(_lastIndoorResults);

    if (!results.any((d) => d.isWall) && _isCloseBlankWall(results)) {
      results.add(
        const DetectionResult(
          classId: 2,
          label: 'wall',
          confidence: 0.75,
          box: Rect.fromLTRB(0.05, 0.05, 0.95, 0.95),
        ),
      );
    }
    return results;
  }

  bool _isCloseBlankWall(List<DetectionResult> existing) {
    final hasCenterObject = existing.any(
      (d) => d.box.left < 0.70 && d.box.right > 0.30 && d.box.height > 0.18,
    );
    if (hasCenterObject) return false;

    final size = _inputSize;
    final start = (size * 0.22).round();
    final end = (size * 0.78).round();
    const step = 8;

    var count = 0;
    var sum = 0.0;
    var sumSq = 0.0;
    var edgeSum = 0.0;
    var edgeCount = 0;

    for (var y = start; y < end; y += step) {
      for (var x = start; x < end; x += step) {
        final idx = (y * size + x) * 3;
        final lum =
            0.299 * _input[idx] + 0.587 * _input[idx + 1] + 0.114 * _input[idx + 2];
        sum += lum;
        sumSq += lum * lum;
        count++;

        if (x + step < end) {
          final rIdx = (y * size + (x + step)) * 3;
          final rLum = 0.299 * _input[rIdx] +
              0.587 * _input[rIdx + 1] +
              0.114 * _input[rIdx + 2];
          edgeSum += (lum - rLum).abs();
          edgeCount++;
        }
        if (y + step < end) {
          final dIdx = ((y + step) * size + x) * 3;
          final dLum = 0.299 * _input[dIdx] +
              0.587 * _input[dIdx + 1] +
              0.114 * _input[dIdx + 2];
          edgeSum += (lum - dLum).abs();
          edgeCount++;
        }
      }
    }

    if (count == 0 || edgeCount == 0) return false;
    final mean = sum / count;
    if (mean < 0.06) return false;
    final variance = math.max(0.0, (sumSq / count) - (mean * mean));
    final stdDev = math.sqrt(variance);
    final meanEdge = edgeSum / edgeCount;
    return stdDev < 0.055 && meanEdge < 0.015;
  }

  void _fillInput(CameraImage image, int rotation) {
    final size = _inputSize;
    final srcW = image.width;
    final srcH = image.height;
    final yPlane = image.planes[0];
    final uPlane = image.planes[1];
    final vPlane = image.planes[2];
    final yBytes = yPlane.bytes;
    final uBytes = uPlane.bytes;
    final vBytes = vPlane.bytes;
    final yRowStride = yPlane.bytesPerRow;
    final uRowStride = uPlane.bytesPerRow;
    final uPixelStride = uPlane.bytesPerPixel ?? 1;
    final vRowStride = vPlane.bytesPerRow;
    final vPixelStride = vPlane.bytesPerPixel ?? 1;
    final denom = (size - 1).toDouble();

    var index = 0;
    for (var oy = 0; oy < size; oy++) {
      final nv = oy / denom;
      for (var ox = 0; ox < size; ox++) {
        final nu = ox / denom;
        double fx;
        double fy;
        if (rotation == 90) {
          fx = nv;
          fy = 1.0 - nu;
        } else if (rotation == 270) {
          fx = 1.0 - nv;
          fy = nu;
        } else if (rotation == 180) {
          fx = 1.0 - nu;
          fy = 1.0 - nv;
        } else {
          fx = nu;
          fy = nv;
        }

        final sx = (fx * (srcW - 1)).round();
        final sy = (fy * (srcH - 1)).round();

        final yIndex = sy * yRowStride + sx;
        final uIndex = (sy >> 1) * uRowStride + (sx >> 1) * uPixelStride;
        final vIndex = (sy >> 1) * vRowStride + (sx >> 1) * vPixelStride;

        final yVal = yBytes[yIndex];
        final uVal = uBytes[uIndex];
        final vVal = vBytes[vIndex];

        final r = yVal + 1.402 * (vVal - 128);
        final g = yVal - 0.344136 * (uVal - 128) - 0.714136 * (vVal - 128);
        final b = yVal + 1.772 * (uVal - 128);

        _input[index++] = _clamp255(r) / 255.0;
        _input[index++] = _clamp255(g) / 255.0;
        _input[index++] = _clamp255(b) / 255.0;
      }
    }
  }

  double _clamp255(double value) {
    if (value < 0.0) return 0.0;
    if (value > 255.0) return 255.0;
    return value;
  }

  void dispose() {
    _cocoRunner?.dispose();
    _cocoRunner = null;
    _exitRunner?.dispose();
    _exitRunner = null;
    _indoorRunner?.dispose();
    _indoorRunner = null;
  }
}
