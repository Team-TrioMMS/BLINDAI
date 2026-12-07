import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../models/detection_result.dart';

class DetectionOverlay extends StatelessWidget {
  final List<DetectionResult> detections;

  const DetectionOverlay({super.key, required this.detections});

  @override
  Widget build(BuildContext context) {
    return IgnorePointer(
      child: RepaintBoundary(
        child: CustomPaint(
          painter: _OverlayPainter(detections),
          child: const SizedBox.expand(),
        ),
      ),
    );
  }
}

class _OverlayPainter extends CustomPainter {
  final List<DetectionResult> detections;

  _OverlayPainter(this.detections);

  @override
  void paint(Canvas canvas, Size size) {
    for (final detection in detections) {
      final Color color;
      if (detection.isExit) {
        color = Colors.cyanAccent;
      } else if (detection.isWall) {
        color = Colors.orangeAccent;
      } else if (detection.label == 'fan') {
        color = Colors.amberAccent;
      } else if (detection.label == 'window') {
        color = Colors.lightBlueAccent;
      } else if (detection.isCritical) {
        color = Colors.redAccent;
      } else {
        color = Colors.greenAccent;
      }

      final rect = Rect.fromLTRB(
        detection.box.left * size.width,
        detection.box.top * size.height,
        detection.box.right * size.width,
        detection.box.bottom * size.height,
      );

      final stroke = Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = detection.isExit ? 4 : 3
        ..color = color;
      canvas.drawRect(rect, stroke);

      final prefix = detection.isExit ? 'EXIT: ' : '';
      final label =
          '$prefix${detection.label} ${(detection.confidence * 100).round()}%';
      final painter = TextPainter(
        text: TextSpan(
          text: label,
          style: TextStyle(
            color: Colors.black,
            fontSize: 14,
            fontWeight: FontWeight.bold,
            backgroundColor: color,
          ),
        ),
        textDirection: TextDirection.ltr,
      )..layout(maxWidth: size.width);

      final dy = rect.top - painter.height < 0 ? rect.top : rect.top - painter.height;
      final maxDx = math.max(0.0, size.width - painter.width);
      final dx = rect.left.clamp(0.0, maxDx).toDouble();
      painter.paint(canvas, Offset(dx, dy));
    }
  }

  @override
  bool shouldRepaint(covariant _OverlayPainter oldDelegate) {
    return oldDelegate.detections != detections;
  }
}
