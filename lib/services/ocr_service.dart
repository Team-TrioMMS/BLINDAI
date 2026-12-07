import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui';

import 'package:camera/camera.dart';
import 'package:flutter/foundation.dart';
import 'package:google_mlkit_text_recognition/google_mlkit_text_recognition.dart';

class OcrService {
  final TextRecognizer _recognizer =
      TextRecognizer(script: TextRecognitionScript.latin);
  bool _running = false;

  bool get isRunning => _running;

  Future<String> readText(CameraImage image, int rotationDegrees) async {
    if (_running) {
      return '';
    }
    _running = true;
    try {
      final inputImage = _toInputImage(image, rotationDegrees);
      final recognized = await _recognizer.processImage(inputImage);
      final blocks = [...recognized.blocks]
        ..sort((a, b) {
          final dy = a.boundingBox.top.compareTo(b.boundingBox.top);
          if (dy.abs() > 20) return dy;
          return a.boundingBox.left.compareTo(b.boundingBox.left);
        });
      final parts = blocks
          .map((block) => block.text.replaceAll('\n', ' ').trim())
          .where((text) => text.isNotEmpty)
          .toList();
      return parts.join('. ');
    } catch (_) {
      return '';
    } finally {
      _running = false;
    }
  }

  InputImage _toInputImage(CameraImage image, int rotationDegrees) {
    final bytes = _yuv420ToNv21(image);
    final rotation = InputImageRotationValue.fromRawValue(rotationDegrees) ??
        InputImageRotation.rotation0deg;
    return InputImage.fromBytes(
      bytes: bytes,
      metadata: InputImageMetadata(
        size: Size(image.width.toDouble(), image.height.toDouble()),
        rotation: rotation,
        format: InputImageFormat.nv21,
        bytesPerRow: image.width,
      ),
    );
  }

  Uint8List _yuv420ToNv21(CameraImage image) {
    if (image.planes.length == 1) {
      return image.planes[0].bytes;
    }

    final width = image.width;
    final height = image.height;
    final yPlane = image.planes[0];
    final uPlane = image.planes[1];
    final vPlane = image.planes[2];

    final yBytes = Uint8List(width * height);
    for (var row = 0; row < height; row++) {
      final srcStart = row * yPlane.bytesPerRow;
      final copyLen = math.min(width, yPlane.bytes.length - srcStart);
      if (copyLen <= 0) break;
      yBytes.setRange(
        row * width,
        row * width + copyLen,
        yPlane.bytes,
        srcStart,
      );
    }

    final chromaWidth = width ~/ 2;
    final chromaHeight = height ~/ 2;
    final uPixelStride = uPlane.bytesPerPixel ?? 1;
    final uRowStride = uPlane.bytesPerRow;
    final vPixelStride = vPlane.bytesPerPixel ?? 1;
    final vRowStride = vPlane.bytesPerRow;
    final vuBytes = Uint8List(chromaWidth * chromaHeight * 2);

    var offset = 0;
    for (var row = 0; row < chromaHeight; row++) {
      for (var col = 0; col < chromaWidth; col++) {
        final vIndex = row * vRowStride + col * vPixelStride;
        final uIndex = row * uRowStride + col * uPixelStride;
        vuBytes[offset++] = vIndex < vPlane.bytes.length ? vPlane.bytes[vIndex] : 128;
        vuBytes[offset++] = uIndex < uPlane.bytes.length ? uPlane.bytes[uIndex] : 128;
      }
    }

    final buffer = WriteBuffer();
    buffer.putUint8List(yBytes);
    buffer.putUint8List(vuBytes);
    return buffer.done().buffer.asUint8List();
  }

  void dispose() {
    _recognizer.close();
  }
}
