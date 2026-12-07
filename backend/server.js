const path = require('path');
const express = require('express');
const cors = require('cors');
const mysql = require('mysql2/promise');
const { DatabaseSync } = require('node:sqlite');
require('dotenv').config();

const app = express();
const PORT = Number(process.env.PORT || 5000);

app.use(cors());
app.use(express.json({ limit: '5mb' }));

let storageEngine = 'sqlite';
let mysqlPool = null;
let sqliteDb = null;

function toMySqlDateTime(iso) {
  const d = iso ? new Date(iso) : new Date();
  if (Number.isNaN(d.getTime())) {
    return new Date().toISOString().slice(0, 19).replace('T', ' ');
  }
  return d.toISOString().slice(0, 19).replace('T', ' ');
}

async function initMySql() {
  const host = process.env.DB_HOST || '127.0.0.1';
  const port = Number(process.env.DB_PORT || 3306);
  const user = process.env.DB_USER || 'root';
  const password = process.env.DB_PASS ?? '';
  const database = process.env.DB_NAME || 'blindguard_db';

  const boot = await mysql.createConnection({ host, port, user, password });
  await boot.query(
    `CREATE DATABASE IF NOT EXISTS \`${database}\` CHARACTER SET utf8mb4 COLLATE utf8mb4_unicode_ci`
  );
  await boot.end();

  const pool = mysql.createPool({
    host,
    port,
    user,
    password,
    database,
    waitForConnections: true,
    connectionLimit: 10,
  });

  await pool.query(`
    CREATE TABLE IF NOT EXISTS users (
      id INT AUTO_INCREMENT PRIMARY KEY,
      full_name VARCHAR(120) NOT NULL,
      preferred_language VARCHAR(20) NOT NULL DEFAULT 'en-US',
      server_url VARCHAR(255) NOT NULL DEFAULT 'http://192.168.0.100:5000',
      created_at DATETIME NOT NULL DEFAULT CURRENT_TIMESTAMP
    ) ENGINE=InnoDB
  `);

  await pool.query(`
    CREATE TABLE IF NOT EXISTS emergency_contacts (
      id INT AUTO_INCREMENT PRIMARY KEY,
      user_id INT NOT NULL,
      contact_name VARCHAR(120) NOT NULL,
      phone_number VARCHAR(32) NOT NULL,
      relation VARCHAR(60) NOT NULL,
      is_primary TINYINT(1) NOT NULL DEFAULT 0,
      created_at DATETIME NOT NULL DEFAULT CURRENT_TIMESTAMP,
      FOREIGN KEY (user_id) REFERENCES users(id) ON DELETE CASCADE
    ) ENGINE=InnoDB
  `);

  await pool.query(`
    CREATE TABLE IF NOT EXISTS navigation_sessions (
      id INT AUTO_INCREMENT PRIMARY KEY,
      user_id INT NOT NULL,
      mode VARCHAR(20) NOT NULL DEFAULT 'scan',
      started_at DATETIME NOT NULL DEFAULT CURRENT_TIMESTAMP,
      ended_at DATETIME NULL,
      total_detections INT NOT NULL DEFAULT 0,
      total_alerts INT NOT NULL DEFAULT 0,
      FOREIGN KEY (user_id) REFERENCES users(id) ON DELETE CASCADE
    ) ENGINE=InnoDB
  `);

  await pool.query(`
    CREATE TABLE IF NOT EXISTS detection_logs (
      id BIGINT AUTO_INCREMENT PRIMARY KEY,
      session_id INT NOT NULL,
      label VARCHAR(80) NOT NULL,
      category VARCHAR(40) NOT NULL DEFAULT 'general',
      confidence DECIMAL(5,4) NOT NULL,
      direction VARCHAR(30) NOT NULL DEFAULT 'ahead',
      bbox_height DECIMAL(5,4) NOT NULL,
      is_critical TINYINT(1) NOT NULL DEFAULT 0,
      model_source VARCHAR(30) NOT NULL DEFAULT 'coco',
      detected_at DATETIME NOT NULL DEFAULT CURRENT_TIMESTAMP,
      FOREIGN KEY (session_id) REFERENCES navigation_sessions(id) ON DELETE CASCADE
    ) ENGINE=InnoDB
  `);

  await pool.query(`
    CREATE TABLE IF NOT EXISTS voice_ocr_logs (
      id BIGINT AUTO_INCREMENT PRIMARY KEY,
      session_id INT NOT NULL,
      event_type VARCHAR(30) NOT NULL,
      input_text VARCHAR(500) NOT NULL,
      spoken_response TEXT NOT NULL,
      created_at DATETIME NOT NULL DEFAULT CURRENT_TIMESTAMP,
      FOREIGN KEY (session_id) REFERENCES navigation_sessions(id) ON DELETE CASCADE
    ) ENGINE=InnoDB
  `);

  const [userRows] = await pool.query('SELECT COUNT(*) AS cnt FROM users');
  if (userRows[0].cnt === 0) {
    await pool.query(
      "INSERT INTO users (id, full_name, preferred_language, server_url) VALUES (1, 'BlindGuard User', 'en-US', 'http://192.168.0.100:5000')"
    );
    await pool.query(
      "INSERT INTO emergency_contacts (user_id, contact_name, phone_number, relation, is_primary) VALUES (1, 'Primary Guardian', '+8801700000001', 'Family', 1), (1, 'Emergency Caretaker', '+8801800000002', 'Caretaker', 0)"
    );
    await pool.query(
      "INSERT INTO navigation_sessions (id, user_id, mode, total_detections, total_alerts) VALUES (1, 1, 'exit_guide', 3, 1)"
    );
    await pool.query(
      "INSERT INTO detection_logs (session_id, label, category, confidence, direction, bbox_height, is_critical, model_source) VALUES (1, 'door', 'exit', 0.72, 'ahead', 0.54, 0, 'exit_detector'), (1, 'chair', 'critical_obstacle', 0.85, 'ahead', 0.43, 1, 'coco'), (1, 'wall', 'wall', 0.76, 'on your left', 0.71, 0, 'exit_detector')"
    );
    await pool.query(
      "INSERT INTO voice_ocr_logs (session_id, event_type, input_text, spoken_response) VALUES (1, 'ocr_read', 'OCR scan', 'It says: EXIT ROOM 302')"
    );
  }

  mysqlPool = pool;
  storageEngine = `MySQL (${database})`;
}

function initSqliteFallback() {
  const dbPath = path.join(__dirname, 'blindguard_server.db');
  const db = new DatabaseSync(dbPath);
  db.exec('PRAGMA foreign_keys = ON');
  db.exec(`
    CREATE TABLE IF NOT EXISTS users (
      id INTEGER PRIMARY KEY AUTOINCREMENT,
      full_name TEXT NOT NULL,
      preferred_language TEXT NOT NULL DEFAULT 'en-US',
      server_url TEXT NOT NULL DEFAULT 'http://192.168.0.100:5000',
      created_at TEXT NOT NULL
    );
    CREATE TABLE IF NOT EXISTS emergency_contacts (
      id INTEGER PRIMARY KEY AUTOINCREMENT,
      user_id INTEGER NOT NULL,
      contact_name TEXT NOT NULL,
      phone_number TEXT NOT NULL,
      relation TEXT NOT NULL,
      is_primary INTEGER NOT NULL DEFAULT 0,
      created_at TEXT NOT NULL,
      FOREIGN KEY (user_id) REFERENCES users(id) ON DELETE CASCADE
    );
    CREATE TABLE IF NOT EXISTS navigation_sessions (
      id INTEGER PRIMARY KEY AUTOINCREMENT,
      user_id INTEGER NOT NULL,
      mode TEXT NOT NULL DEFAULT 'scan',
      started_at TEXT NOT NULL,
      ended_at TEXT,
      total_detections INTEGER NOT NULL DEFAULT 0,
      total_alerts INTEGER NOT NULL DEFAULT 0,
      FOREIGN KEY (user_id) REFERENCES users(id) ON DELETE CASCADE
    );
    CREATE TABLE IF NOT EXISTS detection_logs (
      id INTEGER PRIMARY KEY AUTOINCREMENT,
      session_id INTEGER NOT NULL,
      label TEXT NOT NULL,
      category TEXT NOT NULL,
      confidence REAL NOT NULL,
      direction TEXT NOT NULL,
      bbox_height REAL NOT NULL,
      is_critical INTEGER NOT NULL DEFAULT 0,
      model_source TEXT NOT NULL,
      detected_at TEXT NOT NULL,
      FOREIGN KEY (session_id) REFERENCES navigation_sessions(id) ON DELETE CASCADE
    );
    CREATE TABLE IF NOT EXISTS voice_ocr_logs (
      id INTEGER PRIMARY KEY AUTOINCREMENT,
      session_id INTEGER NOT NULL,
      event_type TEXT NOT NULL,
      input_text TEXT NOT NULL,
      spoken_response TEXT NOT NULL,
      created_at TEXT NOT NULL,
      FOREIGN KEY (session_id) REFERENCES navigation_sessions(id) ON DELETE CASCADE
    );
  `);

  const userCount = db.prepare('SELECT COUNT(*) AS cnt FROM users').get().cnt;
  if (userCount === 0) {
    const now = new Date().toISOString();
    db.prepare(
      'INSERT INTO users (id, full_name, preferred_language, server_url, created_at) VALUES (1, ?, ?, ?, ?)'
    ).run('BlindGuard User', 'en-US', 'http://192.168.0.100:5000', now);
    db.prepare(
      'INSERT INTO emergency_contacts (user_id, contact_name, phone_number, relation, is_primary, created_at) VALUES (?, ?, ?, ?, ?, ?)'
    ).run(1, 'Primary Guardian', '+8801700000001', 'Family', 1, now);
    db.prepare(
      'INSERT INTO emergency_contacts (user_id, contact_name, phone_number, relation, is_primary, created_at) VALUES (?, ?, ?, ?, ?, ?)'
    ).run(1, 'Emergency Caretaker', '+8801800000002', 'Caretaker', 0, now);
    db.prepare(
      'INSERT INTO navigation_sessions (id, user_id, mode, started_at, total_detections, total_alerts) VALUES (1, 1, ?, ?, 3, 1)'
    ).run('exit_guide', now);
    const insDet = db.prepare(
      'INSERT INTO detection_logs (session_id, label, category, confidence, direction, bbox_height, is_critical, model_source, detected_at) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?)'
    );
    insDet.run(1, 'door', 'exit', 0.72, 'ahead', 0.54, 0, 'exit_detector', now);
    insDet.run(1, 'chair', 'critical_obstacle', 0.85, 'ahead', 0.43, 1, 'coco', now);
    insDet.run(1, 'wall', 'wall', 0.76, 'on your left', 0.71, 0, 'exit_detector', now);
    db.prepare(
      'INSERT INTO voice_ocr_logs (session_id, event_type, input_text, spoken_response, created_at) VALUES (?, ?, ?, ?, ?)'
    ).run(1, 'ocr_read', 'OCR scan', 'It says: EXIT ROOM 302', now);
  }

  sqliteDb = db;
  storageEngine = `SQLite (${path.basename(dbPath)})`;
}

async function queryAll(sql, params = []) {
  if (mysqlPool) {
    const [rows] = await mysqlPool.query(sql, params);
    return rows;
  }
  return sqliteDb.prepare(sql).all(...params);
}

async function executeSql(sql, params = []) {
  if (mysqlPool) {
    const [res] = await mysqlPool.query(sql, params);
    return { lastInsertRowid: res.insertId, changes: res.affectedRows };
  }
  return sqliteDb.prepare(sql).run(...params);
}

async function ensureDefaultSession() {
  const users = await queryAll('SELECT id FROM users ORDER BY id ASC LIMIT 1');
  let userId = users.length ? users[0].id : null;
  if (!userId) {
    const r = await executeSql(
      'INSERT INTO users (full_name, preferred_language, server_url, created_at) VALUES (?, ?, ?, ?)',
      ['BlindGuard User', 'en-US', 'http://localhost:5000', toMySqlDateTime()]
    );
    userId = r.lastInsertRowid;
  }
  const sessions = await queryAll(
    'SELECT id FROM navigation_sessions ORDER BY id DESC LIMIT 1'
  );
  if (sessions.length) return { userId, sessionId: sessions[0].id };
  const s = await executeSql(
    'INSERT INTO navigation_sessions (user_id, mode, started_at) VALUES (?, ?, ?)',
    [userId, 'scan', toMySqlDateTime()]
  );
  return { userId, sessionId: s.lastInsertRowid };
}

app.get('/api/health', (req, res) => {
  res.json({ status: 'ok', storageEngine });
});

app.get('/api/stats', async (req, res) => {
  try {
    const tables = ['users', 'emergency_contacts', 'navigation_sessions', 'detection_logs', 'voice_ocr_logs'];
    const counts = {};
    for (const t of tables) {
      const rows = await queryAll(`SELECT COUNT(*) AS cnt FROM ${t}`);
      counts[t] = Number(rows[0].cnt || 0);
    }
    const topObjects = await queryAll(`
      SELECT label, model_source, COUNT(*) AS hits, ROUND(AVG(confidence) * 100, 1) AS avg_conf
      FROM detection_logs
      GROUP BY label, model_source
      ORDER BY hits DESC
      LIMIT 10
    `);
    res.json({ storageEngine, counts, topObjects });
  } catch (err) {
    res.status(500).json({ error: err.message });
  }
});

app.get('/api/detections', async (req, res) => {
  try {
    const rows = await queryAll('SELECT * FROM detection_logs ORDER BY id DESC LIMIT 100');
    res.json({ storageEngine, detections: rows });
  } catch (err) {
    res.status(500).json({ error: err.message });
  }
});

app.get('/api/logs', async (req, res) => {
  try {
    const rows = await queryAll('SELECT * FROM voice_ocr_logs ORDER BY id DESC LIMIT 100');
    res.json({ storageEngine, logs: rows });
  } catch (err) {
    res.status(500).json({ error: err.message });
  }
});

app.get('/api/contacts', async (req, res) => {
  try {
    const rows = await queryAll(
      'SELECT * FROM emergency_contacts ORDER BY is_primary DESC, id ASC'
    );
    res.json({ storageEngine, contacts: rows });
  } catch (err) {
    res.status(500).json({ error: err.message });
  }
});

app.post('/api/contacts', async (req, res) => {
  try {
    const { contact_name, phone_number, relation = 'Family', is_primary = 0 } = req.body;
    const { userId } = await ensureDefaultSession();
    const r = await executeSql(
      'INSERT INTO emergency_contacts (user_id, contact_name, phone_number, relation, is_primary, created_at) VALUES (?, ?, ?, ?, ?, ?)',
      [userId, contact_name, phone_number, relation, is_primary ? 1 : 0, toMySqlDateTime()]
    );
    res.json({ success: true, id: r.lastInsertRowid });
  } catch (err) {
    res.status(500).json({ error: err.message });
  }
});

app.delete('/api/contacts/:id', async (req, res) => {
  try {
    await executeSql('DELETE FROM emergency_contacts WHERE id = ?', [Number(req.params.id)]);
    res.json({ success: true });
  } catch (err) {
    res.status(500).json({ error: err.message });
  }
});

app.post('/api/sync', async (req, res) => {
  try {
    const {
      emergency_contacts = [],
      detection_logs = [],
      voice_ocr_logs = [],
    } = req.body || {};
    const { userId, sessionId } = await ensureDefaultSession();

    let insertedDetections = 0;
    for (const d of detection_logs) {
      await executeSql(
        'INSERT INTO detection_logs (session_id, label, category, confidence, direction, bbox_height, is_critical, model_source, detected_at) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?)',
        [
          sessionId,
          d.label || 'object',
          d.category || 'general',
          Number(d.confidence || 0),
          d.direction || 'ahead',
          Number(d.bbox_height || 0),
          d.is_critical ? 1 : 0,
          d.model_source || 'coco',
          toMySqlDateTime(d.detected_at),
        ]
      );
      insertedDetections++;
    }

    let insertedVoiceLogs = 0;
    for (const v of voice_ocr_logs) {
      await executeSql(
        'INSERT INTO voice_ocr_logs (session_id, event_type, input_text, spoken_response, created_at) VALUES (?, ?, ?, ?, ?)',
        [
          sessionId,
          v.event_type || 'voice_command',
          String(v.input_text || '').slice(0, 500),
          String(v.spoken_response || ''),
          toMySqlDateTime(v.created_at),
        ]
      );
      insertedVoiceLogs++;
    }

    for (const c of emergency_contacts) {
      const existing = await queryAll(
        'SELECT id FROM emergency_contacts WHERE phone_number = ? LIMIT 1',
        [c.phone_number || '']
      );
      if (!existing.length && c.contact_name && c.phone_number) {
        await executeSql(
          'INSERT INTO emergency_contacts (user_id, contact_name, phone_number, relation, is_primary, created_at) VALUES (?, ?, ?, ?, ?, ?)',
          [
            userId,
            c.contact_name,
            c.phone_number,
            c.relation || 'Family',
            c.is_primary ? 1 : 0,
            toMySqlDateTime(c.created_at),
          ]
        );
      }
    }

    res.json({
      success: true,
      storageEngine,
      insertedDetections,
      insertedVoiceLogs,
    });
  } catch (err) {
    res.status(500).json({ error: err.message });
  }
});

app.post('/api/emergency', async (req, res) => {
  try {
    const { location = 'Unknown location' } = req.body || {};
    const { sessionId } = await ensureDefaultSession();
    await executeSql(
      'INSERT INTO voice_ocr_logs (session_id, event_type, input_text, spoken_response, created_at) VALUES (?, ?, ?, ?, ?)',
      [sessionId, 'safety_alert', 'emergency_trigger', `Emergency triggered at ${location}`, toMySqlDateTime()]
    );
    res.json({ success: true, storageEngine, message: 'Emergency alert logged.' });
  } catch (err) {
    res.status(500).json({ error: err.message });
  }
});

app.get('/', (req, res) => {
  res.send(`<!DOCTYPE html>
<html lang="en">
<head>
<meta charset="utf-8">
<title>BlindGuard Database Dashboard</title>
<style>
  body { font-family: system-ui, sans-serif; background: #0d1117; color: #e6edf3; margin: 0; padding: 24px; }
  h1 { color: #f0e14a; margin-bottom: 4px; }
  .badge { display: inline-block; background: #1f6feb; padding: 4px 10px; border-radius: 99px; font-size: 13px; margin-bottom: 18px; }
  .grid { display: grid; grid-template-columns: repeat(auto-fit, minmax(170px, 1fr)); gap: 12px; margin-bottom: 24px; }
  .card { background: #161b22; border: 1px solid #30363d; border-radius: 10px; padding: 14px; }
  .card h3 { margin: 0 0 6px; font-size: 13px; color: #8b949e; text-transform: uppercase; }
  .card .val { font-size: 26px; font-weight: 700; color: #58a6ff; }
  table { width: 100%; border-collapse: collapse; margin-top: 8px; background: #161b22; border-radius: 8px; overflow: hidden; }
  th, td { padding: 10px 12px; border-bottom: 1px solid #21262d; text-align: left; font-size: 14px; }
  th { background: #1f242c; color: #f0e14a; }
  .crit { color: #ff7b72; font-weight: 700; }
  .section { margin-top: 26px; }
  button { background: #f0e14a; color: #000; border: none; padding: 8px 14px; border-radius: 6px; font-weight: 700; cursor: pointer; }
</style>
</head>
<body>
  <h1>BlindGuard Database Inspector</h1>
  <div class="badge" id="engine">Loading...</div>
  <button onclick="loadData()">Refresh Live Data</button>
  <div class="grid" id="counts" style="margin-top:14px;"></div>

  <div class="section">
    <h2>Recent Detection Logs (<code>detection_logs</code>)</h2>
    <table><thead><tr><th>ID</th><th>Label</th><th>Model</th><th>Conf</th><th>Direction</th><th>Critical</th><th>Time</th></tr></thead><tbody id="detRows"></tbody></table>
  </div>

  <div class="section">
    <h2>OCR & Voice Command Logs (<code>voice_ocr_logs</code>)</h2>
    <table><thead><tr><th>ID</th><th>Type</th><th>Input</th><th>Spoken Response</th><th>Time</th></tr></thead><tbody id="logRows"></tbody></table>
  </div>

  <div class="section">
    <h2>Emergency Contacts (<code>emergency_contacts</code>)</h2>
    <table><thead><tr><th>ID</th><th>Name</th><th>Phone</th><th>Relation</th><th>Primary</th></tr></thead><tbody id="contactRows"></tbody></table>
  </div>

<script>
async function loadData() {
  const [st, det, lg, ct] = await Promise.all([
    fetch('/api/stats').then(r => r.json()),
    fetch('/api/detections').then(r => r.json()),
    fetch('/api/logs').then(r => r.json()),
    fetch('/api/contacts').then(r => r.json()),
  ]);
  document.getElementById('engine').textContent = 'Active Database Engine: ' + st.storageEngine;
  document.getElementById('counts').innerHTML = Object.entries(st.counts).map(([k,v]) =>
    '<div class="card"><h3>' + k + '</h3><div class="val">' + v + '</div></div>'
  ).join('');
  document.getElementById('detRows').innerHTML = (det.detections || []).slice(0, 20).map(d =>
    '<tr><td>#' + d.id + '</td><td><b>' + d.label + '</b></td><td>' + d.model_source + '</td><td>' + Math.round(d.confidence*100) + '%</td><td>' + d.direction + '</td><td class="' + (d.is_critical ? 'crit' : '') + '">' + (d.is_critical ? 'ALERT' : 'normal') + '</td><td>' + String(d.detected_at).slice(0,19) + '</td></tr>'
  ).join('');
  document.getElementById('logRows').innerHTML = (lg.logs || []).slice(0, 20).map(l =>
    '<tr><td>#' + l.id + '</td><td>' + l.event_type + '</td><td>' + l.input_text + '</td><td>' + l.spoken_response + '</td><td>' + String(l.created_at).slice(0,19) + '</td></tr>'
  ).join('');
  document.getElementById('contactRows').innerHTML = (ct.contacts || []).map(c =>
    '<tr><td>#' + c.id + '</td><td>' + c.contact_name + '</td><td>' + c.phone_number + '</td><td>' + c.relation + '</td><td>' + (c.is_primary ? 'YES' : 'no') + '</td></tr>'
  ).join('');
}
loadData();
setInterval(loadData, 4000);
</script>
</body>
</html>`);
});

async function start() {
  try {
    await initMySql();
    console.log('[DB] Connected cleanly to', storageEngine);
  } catch (err) {
    console.warn('[DB] MySQL unavailable (' + err.message + '). Falling back to SQLite mirror...');
    initSqliteFallback();
    console.log('[DB] Active fallback:', storageEngine);
  }

  app.listen(PORT, '0.0.0.0', () => {
    console.log(`BlindGuard Backend & DB Dashboard running at http://localhost:${PORT}`);
  });
}

start();
