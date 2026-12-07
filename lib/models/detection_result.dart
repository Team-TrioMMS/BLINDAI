import 'dart:ui';

class DetectionResult {
  static const Set<String> criticalLabels = {
    'person',
    'chair',
    'table',
    'dining table',
    'bicycle',
    'car',
    'motorcycle',
    'dog',
    'stairs',
  };

  static const Set<String> obstacleLabels = {
    'person',
    'bicycle',
    'car',
    'motorcycle',
    'bus',
    'train',
    'truck',
    'bench',
    'dog',
    'backpack',
    'suitcase',
    'chair',
    'couch',
    'potted plant',
    'bed',
    'table',
    'dining table',
    'toilet',
    'tv',
    'laptop',
    'microwave',
    'oven',
    'refrigerator',
    'stairs',
    'wall',
  };

  final int classId;
  final String label;
  final double confidence;
  final Rect box;

  const DetectionResult({
    required this.classId,
    required this.label,
    required this.confidence,
    required this.box,
  });

  bool get isExit => label == 'door';
  bool get isWall => label == 'wall';
  bool get isFixture => label == 'fan' || label == 'window';
  bool get isCritical => criticalLabels.contains(label);
  bool get isObstacle =>
      !isExit &&
      label != 'window' &&
      (label != 'fan' || box.bottom > 0.65) &&
      (obstacleLabels.contains(label) || box.height > 0.28);
}
