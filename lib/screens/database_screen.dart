import 'package:flutter/material.dart';

import '../services/database_service.dart';

/// In-app SQLite Database & History Inspector for live demonstrations.
class DatabaseScreen extends StatefulWidget {
  const DatabaseScreen({super.key});

  @override
  State<DatabaseScreen> createState() => _DatabaseScreenState();
}

class _DatabaseScreenState extends State<DatabaseScreen> {
  final DatabaseService _db = DatabaseService.instance;
  final TextEditingController _serverController = TextEditingController();

  bool _loading = true;
  bool _syncing = false;
  String? _syncStatus;

  Map<String, dynamic> _stats = const {};
  List<Map<String, dynamic>> _detections = const [];
  List<Map<String, dynamic>> _voiceLogs = const [];
  List<Map<String, dynamic>> _contacts = const [];

  @override
  void initState() {
    super.initState();
    _loadAll();
  }

  @override
  void dispose() {
    _serverController.dispose();
    super.dispose();
  }

  Future<void> _loadAll() async {
    setState(() => _loading = true);
    final stats = await _db.getDatabaseStats();
    final detections = await _db.getRecentDetections(limit: 100);
    final voiceLogs = await _db.getRecentVoiceOcr(limit: 100);
    final contacts = await _db.getContacts();
    final url = await _db.getServerUrl();

    if (!mounted) return;
    _serverController.text = url;
    setState(() {
      _stats = stats;
      _detections = detections;
      _voiceLogs = voiceLogs;
      _contacts = contacts;
      _loading = false;
    });
  }

  Future<void> _syncNow() async {
    setState(() {
      _syncing = true;
      _syncStatus = null;
    });
    try {
      final msg = await _db.syncToBackend(_serverController.text);
      if (!mounted) return;
      setState(() => _syncStatus = msg);
      await _loadAll();
    } catch (e) {
      if (!mounted) return;
      setState(() => _syncStatus = 'Sync failed: $e');
    } finally {
      if (mounted) {
        setState(() => _syncing = false);
      }
    }
  }

  Future<void> _showAddContactDialog() async {
    final nameCtrl = TextEditingController();
    final phoneCtrl = TextEditingController();
    final relationCtrl = TextEditingController(text: 'Family');
    bool isPrimary = false;

    final saved = await showDialog<bool>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDialogState) => AlertDialog(
          backgroundColor: const Color(0xFF1E1E1E),
          title: const Text(
            'Add Emergency Contact',
            style: TextStyle(color: Colors.white),
          ),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              TextField(
                controller: nameCtrl,
                style: const TextStyle(color: Colors.white),
                decoration: const InputDecoration(
                  labelText: 'Name',
                  labelStyle: TextStyle(color: Colors.white70),
                ),
              ),
              TextField(
                controller: phoneCtrl,
                keyboardType: TextInputType.phone,
                style: const TextStyle(color: Colors.white),
                decoration: const InputDecoration(
                  labelText: 'Phone Number',
                  labelStyle: TextStyle(color: Colors.white70),
                ),
              ),
              TextField(
                controller: relationCtrl,
                style: const TextStyle(color: Colors.white),
                decoration: const InputDecoration(
                  labelText: 'Relation',
                  labelStyle: TextStyle(color: Colors.white70),
                ),
              ),
              CheckboxListTile(
                value: isPrimary,
                onChanged: (v) => setDialogState(() => isPrimary = v ?? false),
                title: const Text(
                  'Primary Contact',
                  style: TextStyle(color: Colors.white),
                ),
                contentPadding: EdgeInsets.zero,
              ),
            ],
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: const Text('Cancel'),
            ),
            ElevatedButton(
              onPressed: () {
                if (nameCtrl.text.trim().isNotEmpty &&
                    phoneCtrl.text.trim().isNotEmpty) {
                  Navigator.pop(ctx, true);
                }
              },
              child: const Text('Save'),
            ),
          ],
        ),
      ),
    );

    if (saved == true) {
      await _db.addContact(
        name: nameCtrl.text,
        phone: phoneCtrl.text,
        relation: relationCtrl.text,
        isPrimary: isPrimary,
      );
      await _loadAll();
    }
  }

  Future<void> _confirmClearLogs() async {
    final confirm = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: const Color(0xFF1E1E1E),
        title: const Text(
          'Clear Activity Logs?',
          style: TextStyle(color: Colors.white),
        ),
        content: const Text(
          'Deletes detection_logs and voice_ocr_logs rows while keeping users and contacts.',
          style: TextStyle(color: Colors.white70),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('Cancel'),
          ),
          ElevatedButton(
            style: ElevatedButton.styleFrom(backgroundColor: Colors.redAccent),
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('Clear'),
          ),
        ],
      ),
    );

    if (confirm == true) {
      await _db.clearActivityLogs();
      await _loadAll();
    }
  }

  @override
  Widget build(BuildContext context) {
    return DefaultTabController(
      length: 4,
      child: Scaffold(
        backgroundColor: Colors.black,
        appBar: AppBar(
          backgroundColor: const Color(0xFF121212),
          foregroundColor: Colors.white,
          title: const Text('BlindGuard Database'),
          actions: [
            IconButton(
              onPressed: _loadAll,
              tooltip: 'Refresh',
              icon: const Icon(Icons.refresh),
            ),
            IconButton(
              onPressed: _confirmClearLogs,
              tooltip: 'Clear Logs',
              icon: const Icon(Icons.delete_sweep),
            ),
          ],
          bottom: const TabBar(
            isScrollable: true,
            labelColor: Colors.yellowAccent,
            unselectedLabelColor: Colors.white70,
            indicatorColor: Colors.yellowAccent,
            tabs: [
              Tab(text: 'Overview & Sync'),
              Tab(text: 'Detections'),
              Tab(text: 'OCR & Voice'),
              Tab(text: 'Contacts'),
            ],
          ),
        ),
        body: _loading
            ? const Center(child: CircularProgressIndicator())
            : TabBarView(
                children: [
                  _buildOverviewTab(),
                  _buildDetectionsTab(),
                  _buildVoiceOcrTab(),
                  _buildContactsTab(),
                ],
              ),
      ),
    );
  }

  Widget _buildOverviewTab() {
    final counts = (_stats['counts'] as Map<String, int>?) ?? {};
    final topObjects = (_stats['topObjects'] as List<Map<String, dynamic>>?) ?? [];
    final dbPath = (_stats['dbPath'] as String?) ?? '';
    final unsynced = (_stats['unsyncedCount'] as int?) ?? 0;

    return ListView(
      padding: const EdgeInsets.all(16),
      children: [
        _card(
          title: 'SQLite Engine: blindguard.db',
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                'Path: $dbPath',
                style: const TextStyle(color: Colors.white70, fontSize: 12),
              ),
              const SizedBox(height: 12),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: counts.entries
                    .map(
                      (e) => Chip(
                        backgroundColor: const Color(0xFF263238),
                        label: Text(
                          '${e.key}: ${e.value}',
                          style: const TextStyle(
                            color: Colors.cyanAccent,
                            fontWeight: FontWeight.bold,
                          ),
                        ),
                      ),
                    )
                    .toList(),
              ),
            ],
          ),
        ),
        const SizedBox(height: 12),
        _card(
          title: 'Sync SQLite → MySQL Backend ($unsynced pending)',
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              TextField(
                controller: _serverController,
                style: const TextStyle(color: Colors.white),
                decoration: const InputDecoration(
                  labelText: 'Laptop Backend URL (e.g. http://192.168.x.x:5000)',
                  labelStyle: TextStyle(color: Colors.white70),
                  border: OutlineInputBorder(),
                ),
              ),
              const SizedBox(height: 10),
              ElevatedButton.icon(
                onPressed: _syncing ? null : _syncNow,
                style: ElevatedButton.styleFrom(
                  backgroundColor: Colors.yellowAccent,
                  foregroundColor: Colors.black,
                  padding: const EdgeInsets.symmetric(vertical: 12),
                ),
                icon: _syncing
                    ? const SizedBox(
                        width: 18,
                        height: 18,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      )
                    : const Icon(Icons.cloud_upload),
                label: Text(_syncing ? 'Syncing...' : 'Sync Now to Server'),
              ),
              if (_syncStatus != null) ...[
                const SizedBox(height: 8),
                Text(
                  _syncStatus!,
                  style: TextStyle(
                    color: _syncStatus!.startsWith('Sync failed')
                        ? Colors.redAccent
                        : Colors.greenAccent,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ],
            ],
          ),
        ),
        const SizedBox(height: 12),
        _card(
          title: 'SQL Aggregate: Top Detected Objects',
          child: topObjects.isEmpty
              ? const Text(
                  'No detections logged yet. Point the camera at objects to record rows.',
                  style: TextStyle(color: Colors.white70),
                )
              : Column(
                  children: topObjects
                      .map(
                        (row) => ListTile(
                          dense: true,
                          contentPadding: EdgeInsets.zero,
                          title: Text(
                            '${row['label']}',
                            style: const TextStyle(
                              color: Colors.white,
                              fontWeight: FontWeight.bold,
                            ),
                          ),
                          subtitle: Text(
                            'Model: ${row['model_source']} | Avg conf: ${row['avg_conf']}%',
                            style: const TextStyle(color: Colors.white60),
                          ),
                          trailing: Text(
                            '${row['hits']}x',
                            style: const TextStyle(
                              color: Colors.yellowAccent,
                              fontSize: 16,
                              fontWeight: FontWeight.bold,
                            ),
                          ),
                        ),
                      )
                      .toList(),
                ),
        ),
      ],
    );
  }

  Widget _buildDetectionsTab() {
    if (_detections.isEmpty) {
      return const Center(
        child: Text(
          'No rows in detection_logs yet.',
          style: TextStyle(color: Colors.white70, fontSize: 16),
        ),
      );
    }
    return ListView.separated(
      padding: const EdgeInsets.all(12),
      itemCount: _detections.length,
      separatorBuilder: (_, __) => const Divider(color: Colors.white12),
      itemBuilder: (_, i) {
        final d = _detections[i];
        final isCritical = (d['is_critical'] as int? ?? 0) == 1;
        final confPct = ((d['confidence'] as num).toDouble() * 100).round();
        final synced = (d['synced'] as int? ?? 0) == 1;
        return ListTile(
          leading: CircleAvatar(
            backgroundColor: isCritical ? Colors.redAccent : Colors.teal,
            child: Text(
              '#${d['id']}',
              style: const TextStyle(color: Colors.white, fontSize: 11),
            ),
          ),
          title: Text(
            '${d['label']} ($confPct%) — ${d['direction']}',
            style: const TextStyle(
              color: Colors.white,
              fontWeight: FontWeight.w600,
            ),
          ),
          subtitle: Text(
            '${d['model_source']} | ${d['category']} | ${_shortTime(d['detected_at'] as String)}',
            style: const TextStyle(color: Colors.white60, fontSize: 12),
          ),
          trailing: Icon(
            synced ? Icons.cloud_done : Icons.storage,
            color: synced ? Colors.greenAccent : Colors.white38,
            size: 18,
          ),
        );
      },
    );
  }

  Widget _buildVoiceOcrTab() {
    if (_voiceLogs.isEmpty) {
      return const Center(
        child: Text(
          'No rows in voice_ocr_logs yet.',
          style: TextStyle(color: Colors.white70, fontSize: 16),
        ),
      );
    }
    return ListView.separated(
      padding: const EdgeInsets.all(12),
      itemCount: _voiceLogs.length,
      separatorBuilder: (_, __) => const Divider(color: Colors.white12),
      itemBuilder: (_, i) {
        final log = _voiceLogs[i];
        return ListTile(
          leading: CircleAvatar(
            backgroundColor: const Color(0xFF1565C0),
            child: Text(
              '#${log['id']}',
              style: const TextStyle(color: Colors.white, fontSize: 11),
            ),
          ),
          title: Text(
            '[${log['event_type']}] ${log['input_text']}',
            style: const TextStyle(
              color: Colors.cyanAccent,
              fontWeight: FontWeight.w600,
            ),
          ),
          subtitle: Text(
            '${log['spoken_response']}\n${_shortTime(log['created_at'] as String)}',
            style: const TextStyle(color: Colors.white70, fontSize: 12),
          ),
        );
      },
    );
  }

  Widget _buildContactsTab() {
    return Scaffold(
      backgroundColor: Colors.black,
      floatingActionButton: FloatingActionButton.extended(
        onPressed: _showAddContactDialog,
        backgroundColor: Colors.yellowAccent,
        foregroundColor: Colors.black,
        icon: const Icon(Icons.person_add),
        label: const Text('Add Contact'),
      ),
      body: _contacts.isEmpty
          ? const Center(
              child: Text(
                'No emergency contacts stored.',
                style: TextStyle(color: Colors.white70),
              ),
            )
          : ListView.separated(
              padding: const EdgeInsets.all(12),
              itemCount: _contacts.length,
              separatorBuilder: (_, __) => const Divider(color: Colors.white12),
              itemBuilder: (_, i) {
                final c = _contacts[i];
                final primary = (c['is_primary'] as int? ?? 0) == 1;
                return ListTile(
                  leading: Icon(
                    primary ? Icons.star : Icons.contact_phone,
                    color: primary ? Colors.yellowAccent : Colors.white70,
                  ),
                  title: Text(
                    '${c['contact_name']} (${c['relation']})',
                    style: const TextStyle(
                      color: Colors.white,
                      fontWeight: FontWeight.bold,
                    ),
                  ),
                  subtitle: Text(
                    '${c['phone_number']}',
                    style: const TextStyle(color: Colors.cyanAccent),
                  ),
                  trailing: IconButton(
                    icon: const Icon(Icons.delete, color: Colors.redAccent),
                    onPressed: () async {
                      await _db.deleteContact(c['id'] as int);
                      await _loadAll();
                    },
                  ),
                );
              },
            ),
    );
  }

  Widget _card({required String title, required Widget child}) {
    return Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: const Color(0xFF141414),
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: Colors.white12),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            title,
            style: const TextStyle(
              color: Colors.yellowAccent,
              fontSize: 15,
              fontWeight: FontWeight.bold,
            ),
          ),
          const SizedBox(height: 10),
          child,
        ],
      ),
    );
  }

  String _shortTime(String iso) {
    return iso.length >= 19 ? iso.substring(11, 19) : iso;
  }
}
