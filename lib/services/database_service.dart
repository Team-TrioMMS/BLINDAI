import 'dart:convert';

import 'package:http/http.dart' as http;
import 'package:path/path.dart' as p;
import 'package:sqflite/sqflite.dart';

import '../models/detection_result.dart';

/// Manages the local relational SQLite database (`blindguard.db`) and optional
/// HTTP sync with the MySQL/Node.js backend.
class DatabaseService {
  DatabaseService._();
  static final DatabaseService instance = DatabaseService._();

  static const String _dbName = 'blindguard.db';
  static const int _dbVersion = 1;
  static const Duration _detectionLogThrottle = Duration(seconds: 4);

  Database? _db;
  int? _userId;
  int? _activeSessionId;
  final Map<String, DateTime> _lastLoggedByKey = {};

  bool get isReady => _db != null;

  /// Opens `blindguard.db`, creates all 5 normalized tables if absent,
  /// seeds the default user & sample emergency contacts, and opens a session.
  Future<void> init() async {
    if (_db != null) return;
    final dbDir = await getDatabasesPath();
    final dbPath = p.join(dbDir, _dbName);

    _db = await openDatabase(
      dbPath,
      version: _dbVersion,
      onConfigure: (db) async {
        await db.execute('PRAGMA foreign_keys = ON');
      },
      onCreate: (db, version) async {
        await db.execute('''
          CREATE TABLE users (
            id INTEGER PRIMARY KEY AUTOINCREMENT,
            full_name TEXT NOT NULL,
            preferred_language TEXT NOT NULL DEFAULT 'en-US',
            server_url TEXT NOT NULL DEFAULT 'http://192.168.0.100:5000',
            created_at TEXT NOT NULL
          )
        ''');

        await db.execute('''
          CREATE TABLE emergency_contacts (
            id INTEGER PRIMARY KEY AUTOINCREMENT,
            user_id INTEGER NOT NULL,
            contact_name TEXT NOT NULL,
            phone_number TEXT NOT NULL,
            relation TEXT NOT NULL,
            is_primary INTEGER NOT NULL DEFAULT 0,
            created_at TEXT NOT NULL,
            FOREIGN KEY (user_id) REFERENCES users (id) ON DELETE CASCADE
          )
        ''');

        await db.execute('''
          CREATE TABLE navigation_sessions (
            id INTEGER PRIMARY KEY AUTOINCREMENT,
            user_id INTEGER NOT NULL,
            mode TEXT NOT NULL,
            started_at TEXT NOT NULL,
            ended_at TEXT,
            total_detections INTEGER NOT NULL DEFAULT 0,
            total_alerts INTEGER NOT NULL DEFAULT 0,
            FOREIGN KEY (user_id) REFERENCES users (id) ON DELETE CASCADE
          )
        ''');

        await db.execute('''
          CREATE TABLE detection_logs (
            id INTEGER PRIMARY KEY AUTOINCREMENT,
            session_id INTEGER NOT NULL,
            label TEXT NOT NULL,
            category TEXT NOT NULL,
            confidence REAL NOT NULL,
            direction TEXT NOT NULL,
            bbox_height REAL NOT NULL,
            is_critical INTEGER NOT NULL DEFAULT 0,
            model_source TEXT NOT NULL,
            synced INTEGER NOT NULL DEFAULT 0,
            detected_at TEXT NOT NULL,
            FOREIGN KEY (session_id) REFERENCES navigation_sessions (id) ON DELETE CASCADE
          )
        ''');

        await db.execute('''
          CREATE TABLE voice_ocr_logs (
            id INTEGER PRIMARY KEY AUTOINCREMENT,
            session_id INTEGER NOT NULL,
            event_type TEXT NOT NULL,
            input_text TEXT NOT NULL,
            spoken_response TEXT NOT NULL,
            synced INTEGER NOT NULL DEFAULT 0,
            created_at TEXT NOT NULL,
            FOREIGN KEY (session_id) REFERENCES navigation_sessions (id) ON DELETE CASCADE
          )
        ''');

        await db.execute(
          'CREATE INDEX idx_detections_label ON detection_logs (label)',
        );
        await db.execute(
          'CREATE INDEX idx_detections_time ON detection_logs (detected_at DESC)',
        );
        await db.execute(
          'CREATE INDEX idx_voice_ocr_time ON voice_ocr_logs (created_at DESC)',
        );
      },
    );

    await _ensureSeedData();
    await startSession('scan');
  }

  Future<void> _ensureSeedData() async {
    final db = _db;
    if (db == null) return;

    final existingUsers = await db.query('users', limit: 1);
    final now = DateTime.now().toIso8601String();
    if (existingUsers.isEmpty) {
      _userId = await db.insert('users', {
        'full_name': 'BlindGuard User',
        'preferred_language': 'en-US',
        'server_url': 'http://192.168.0.100:5000',
        'created_at': now,
      });
    } else {
      _userId = existingUsers.first['id'] as int;
    }

    final existingContacts = await db.query('emergency_contacts', limit: 1);
    if (existingContacts.isEmpty && _userId != null) {
      await db.insert('emergency_contacts', {
        'user_id': _userId,
        'contact_name': 'Primary Guardian',
        'phone_number': '+8801700000001',
        'relation': 'Family',
        'is_primary': 1,
        'created_at': now,
      });
      await db.insert('emergency_contacts', {
        'user_id': _userId,
        'contact_name': 'Emergency Caretaker',
        'phone_number': '+8801800000002',
        'relation': 'Caretaker',
        'is_primary': 0,
        'created_at': now,
      });
    }
  }

  Future<int> startSession(String mode) async {
    final db = _db;
    if (db == null || _userId == null) return 0;
    await endActiveSession();
    final id = await db.insert('navigation_sessions', {
      'user_id': _userId,
      'mode': mode,
      'started_at': DateTime.now().toIso8601String(),
      'total_detections': 0,
      'total_alerts': 0,
    });
    _activeSessionId = id;
    return id;
  }

  Future<void> updateSessionMode(String mode) async {
    final db = _db;
    final sid = _activeSessionId;
    if (db == null || sid == null) return;
    await db.update(
      'navigation_sessions',
      {'mode': mode},
      where: 'id = ?',
      whereArgs: [sid],
    );
  }

  Future<void> endActiveSession() async {
    final db = _db;
    final sid = _activeSessionId;
    if (db == null || sid == null) return;
    await db.update(
      'navigation_sessions',
      {'ended_at': DateTime.now().toIso8601String()},
      where: 'id = ?',
      whereArgs: [sid],
    );
    _activeSessionId = null;
  }

  static String modelSourceFor(String label) {
    if (label == 'door' || label == 'stairs' || label == 'wall') {
      return 'exit_detector';
    }
    if (label == 'fan' || label == 'window') {
      return 'indoor_items';
    }
    return 'coco';
  }

  static String categoryFor(DetectionResult d) {
    if (d.isExit) return 'exit';
    if (d.isWall) return 'wall';
    if (d.isFixture) return 'fixture';
    if (d.isCritical) return 'critical_obstacle';
    if (d.isObstacle) return 'obstacle';
    return 'general';
  }

  /// Logs a detection with per-(label, direction) throttling unless `forceAlert` is true.
  Future<void> logDetection(
    DetectionResult detection,
    String direction, {
    bool forceAlert = false,
  }) async {
    final db = _db;
    final sid = _activeSessionId;
    if (db == null || sid == null) return;

    final now = DateTime.now();
    final key = '${detection.label}|$direction';
    final last = _lastLoggedByKey[key];
    if (!forceAlert &&
        last != null &&
        now.difference(last) < _detectionLogThrottle) {
      return;
    }
    _lastLoggedByKey[key] = now;

    await db.insert('detection_logs', {
      'session_id': sid,
      'label': detection.label,
      'category': categoryFor(detection),
      'confidence': double.parse(detection.confidence.toStringAsFixed(4)),
      'direction': direction,
      'bbox_height': double.parse(detection.box.height.toStringAsFixed(4)),
      'is_critical': (forceAlert || detection.isCritical) ? 1 : 0,
      'model_source': modelSourceFor(detection.label),
      'synced': 0,
      'detected_at': now.toIso8601String(),
    });

    await db.rawUpdate(
      '''
      UPDATE navigation_sessions
      SET total_detections = total_detections + 1,
          total_alerts = total_alerts + ?
      WHERE id = ?
      ''',
      [forceAlert ? 1 : 0, sid],
    );
  }

  Future<void> logVoiceOcr({
    required String eventType,
    required String inputText,
    required String spokenResponse,
  }) async {
    final db = _db;
    final sid = _activeSessionId;
    if (db == null || sid == null) return;

    await db.insert('voice_ocr_logs', {
      'session_id': sid,
      'event_type': eventType,
      'input_text': inputText,
      'spoken_response': spokenResponse,
      'synced': 0,
      'created_at': DateTime.now().toIso8601String(),
    });
  }

  Future<String> getDatabaseFilePath() async {
    final dbDir = await getDatabasesPath();
    return p.join(dbDir, _dbName);
  }

  Future<String> getServerUrl() async {
    final db = _db;
    if (db == null) return 'http://192.168.0.100:5000';
    final rows = await db.query('users', columns: ['server_url'], limit: 1);
    if (rows.isEmpty) return 'http://192.168.0.100:5000';
    return (rows.first['server_url'] as String?) ?? 'http://192.168.0.100:5000';
  }

  Future<void> saveServerUrl(String url) async {
    final db = _db;
    final uid = _userId;
    if (db == null || uid == null) return;
    await db.update(
      'users',
      {'server_url': url.trim()},
      where: 'id = ?',
      whereArgs: [uid],
    );
  }

  Future<Map<String, dynamic>> getDatabaseStats() async {
    final db = _db;
    if (db == null) {
      return {
        'dbPath': '',
        'counts': <String, int>{},
        'topObjects': <Map<String, dynamic>>[],
        'unsyncedCount': 0,
      };
    }

    Future<int> countTable(String table) async {
      final res = await db.rawQuery('SELECT COUNT(*) AS cnt FROM $table');
      return Sqflite.firstIntValue(res) ?? 0;
    }

    final counts = <String, int>{
      'users': await countTable('users'),
      'emergency_contacts': await countTable('emergency_contacts'),
      'navigation_sessions': await countTable('navigation_sessions'),
      'detection_logs': await countTable('detection_logs'),
      'voice_ocr_logs': await countTable('voice_ocr_logs'),
    };

    final unsyncedDet = Sqflite.firstIntValue(
          await db.rawQuery(
            'SELECT COUNT(*) FROM detection_logs WHERE synced = 0',
          ),
        ) ??
        0;
    final unsyncedVoice = Sqflite.firstIntValue(
          await db.rawQuery(
            'SELECT COUNT(*) FROM voice_ocr_logs WHERE synced = 0',
          ),
        ) ??
        0;

    final topObjects = await db.rawQuery('''
      SELECT label,
             model_source,
             COUNT(*) AS hits,
             ROUND(AVG(confidence) * 100, 1) AS avg_conf
      FROM detection_logs
      GROUP BY label, model_source
      ORDER BY hits DESC
      LIMIT 10
    ''');

    return {
      'dbPath': await getDatabaseFilePath(),
      'counts': counts,
      'topObjects': topObjects,
      'unsyncedCount': unsyncedDet + unsyncedVoice,
    };
  }

  Future<List<Map<String, dynamic>>> getRecentDetections({int limit = 100}) async {
    final db = _db;
    if (db == null) return const [];
    return db.query(
      'detection_logs',
      orderBy: 'id DESC',
      limit: limit,
    );
  }

  Future<List<Map<String, dynamic>>> getRecentVoiceOcr({int limit = 100}) async {
    final db = _db;
    if (db == null) return const [];
    return db.query(
      'voice_ocr_logs',
      orderBy: 'id DESC',
      limit: limit,
    );
  }

  Future<List<Map<String, dynamic>>> getSessions({int limit = 30}) async {
    final db = _db;
    if (db == null) return const [];
    return db.query(
      'navigation_sessions',
      orderBy: 'id DESC',
      limit: limit,
    );
  }

  Future<List<Map<String, dynamic>>> getContacts() async {
    final db = _db;
    if (db == null) return const [];
    return db.query('emergency_contacts', orderBy: 'is_primary DESC, id ASC');
  }

  Future<void> addContact({
    required String name,
    required String phone,
    required String relation,
    bool isPrimary = false,
  }) async {
    final db = _db;
    final uid = _userId;
    if (db == null || uid == null) return;
    if (isPrimary) {
      await db.update('emergency_contacts', {'is_primary': 0});
    }
    await db.insert('emergency_contacts', {
      'user_id': uid,
      'contact_name': name.trim(),
      'phone_number': phone.trim(),
      'relation': relation.trim(),
      'is_primary': isPrimary ? 1 : 0,
      'created_at': DateTime.now().toIso8601String(),
    });
  }

  Future<void> deleteContact(int id) async {
    final db = _db;
    if (db == null) return;
    await db.delete('emergency_contacts', where: 'id = ?', whereArgs: [id]);
  }

  Future<void> clearActivityLogs() async {
    final db = _db;
    if (db == null) return;
    await db.delete('detection_logs');
    await db.delete('voice_ocr_logs');
    _lastLoggedByKey.clear();
  }

  /// Pushes unsynced SQLite detections, voice/OCR logs, sessions, and contacts
  /// to the MySQL/Node.js backend (`/api/sync`).
  Future<String> syncToBackend(String baseUrl) async {
    final db = _db;
    if (db == null) return 'Database is not initialized.';

    final normalizedUrl = baseUrl.trim().replaceAll(RegExp(r'/+$'), '');
    if (normalizedUrl.isEmpty) {
      return 'Enter your laptop server URL first.';
    }
    await saveServerUrl(normalizedUrl);

    final users = await db.query('users');
    final contacts = await db.query('emergency_contacts');
    final sessions = await db.query('navigation_sessions');
    final detections = await db.query(
      'detection_logs',
      where: 'synced = 0',
      orderBy: 'id ASC',
      limit: 500,
    );
    final voiceLogs = await db.query(
      'voice_ocr_logs',
      where: 'synced = 0',
      orderBy: 'id ASC',
      limit: 500,
    );

    final uri = Uri.parse('$normalizedUrl/api/sync');
    final response = await http
        .post(
          uri,
          headers: {'Content-Type': 'application/json'},
          body: jsonEncode({
            'users': users,
            'emergency_contacts': contacts,
            'navigation_sessions': sessions,
            'detection_logs': detections,
            'voice_ocr_logs': voiceLogs,
          }),
        )
        .timeout(const Duration(seconds: 10));

    if (response.statusCode < 200 || response.statusCode >= 300) {
      throw Exception('Server returned HTTP ${response.statusCode}');
    }

    if (detections.isNotEmpty) {
      final ids = detections.map((e) => e['id']).toList();
      final placeholders = List.filled(ids.length, '?').join(',');
      await db.rawUpdate(
        'UPDATE detection_logs SET synced = 1 WHERE id IN ($placeholders)',
        ids,
      );
    }
    if (voiceLogs.isNotEmpty) {
      final ids = voiceLogs.map((e) => e['id']).toList();
      final placeholders = List.filled(ids.length, '?').join(',');
      await db.rawUpdate(
        'UPDATE voice_ocr_logs SET synced = 1 WHERE id IN ($placeholders)',
        ids,
      );
    }

    final decoded = jsonDecode(response.body) as Map<String, dynamic>;
    final engine = decoded['storageEngine'] ?? 'backend';
    return 'Synced ${detections.length} detections & ${voiceLogs.length} voice/OCR logs to $engine.';
  }

  Future<void> close() async {
    await endActiveSession();
    await _db?.close();
    _db = null;
  }
}
