-- ============================================================================
-- BlindGuard Assistive Vision System - MySQL 8.0 / MariaDB Database Schema
-- Compatible with MySQL Workbench, MySQL CLI, and XAMPP phpMyAdmin
-- ============================================================================

CREATE DATABASE IF NOT EXISTS blindguard_db
  CHARACTER SET utf8mb4
  COLLATE utf8mb4_unicode_ci;

USE blindguard_db;

-- Drop in reverse dependency order for clean re-import
DROP VIEW IF EXISTS v_session_overview;
DROP VIEW IF EXISTS v_detection_summary;
DROP TABLE IF EXISTS voice_ocr_logs;
DROP TABLE IF EXISTS detection_logs;
DROP TABLE IF EXISTS navigation_sessions;
DROP TABLE IF EXISTS emergency_contacts;
DROP TABLE IF EXISTS users;

-- 1. Users & Preferences
CREATE TABLE users (
  id INT AUTO_INCREMENT PRIMARY KEY,
  full_name VARCHAR(120) NOT NULL,
  preferred_language VARCHAR(20) NOT NULL DEFAULT 'en-US',
  server_url VARCHAR(255) NOT NULL DEFAULT 'http://192.168.0.100:5000',
  created_at DATETIME NOT NULL DEFAULT CURRENT_TIMESTAMP
) ENGINE=InnoDB;

-- 2. Emergency Contacts (1:N with users)
CREATE TABLE emergency_contacts (
  id INT AUTO_INCREMENT PRIMARY KEY,
  user_id INT NOT NULL,
  contact_name VARCHAR(120) NOT NULL,
  phone_number VARCHAR(32) NOT NULL,
  relation VARCHAR(60) NOT NULL,
  is_primary TINYINT(1) NOT NULL DEFAULT 0,
  created_at DATETIME NOT NULL DEFAULT CURRENT_TIMESTAMP,
  CONSTRAINT fk_contacts_user
    FOREIGN KEY (user_id) REFERENCES users(id)
    ON DELETE CASCADE ON UPDATE CASCADE
) ENGINE=InnoDB;

-- 3. Navigation & Exit Guide Sessions (1:N with users)
CREATE TABLE navigation_sessions (
  id INT AUTO_INCREMENT PRIMARY KEY,
  user_id INT NOT NULL,
  mode ENUM('scan', 'exit_guide') NOT NULL DEFAULT 'scan',
  started_at DATETIME NOT NULL DEFAULT CURRENT_TIMESTAMP,
  ended_at DATETIME NULL,
  total_detections INT NOT NULL DEFAULT 0,
  total_alerts INT NOT NULL DEFAULT 0,
  CONSTRAINT fk_sessions_user
    FOREIGN KEY (user_id) REFERENCES users(id)
    ON DELETE CASCADE ON UPDATE CASCADE
) ENGINE=InnoDB;

-- 4. Object, Exit & Indoor Detection Logs (1:N with navigation_sessions)
CREATE TABLE detection_logs (
  id BIGINT AUTO_INCREMENT PRIMARY KEY,
  session_id INT NOT NULL,
  label VARCHAR(80) NOT NULL,
  category ENUM('exit', 'wall', 'fixture', 'critical_obstacle', 'obstacle', 'general') NOT NULL DEFAULT 'general',
  confidence DECIMAL(5,4) NOT NULL,
  direction ENUM('on your left', 'ahead', 'on your right') NOT NULL DEFAULT 'ahead',
  bbox_height DECIMAL(5,4) NOT NULL,
  is_critical TINYINT(1) NOT NULL DEFAULT 0,
  model_source ENUM('coco', 'exit_detector', 'indoor_items') NOT NULL DEFAULT 'coco',
  detected_at DATETIME NOT NULL DEFAULT CURRENT_TIMESTAMP,
  CONSTRAINT fk_detections_session
    FOREIGN KEY (session_id) REFERENCES navigation_sessions(id)
    ON DELETE CASCADE ON UPDATE CASCADE,
  INDEX idx_det_label (label),
  INDEX idx_det_model (model_source),
  INDEX idx_det_time (detected_at DESC)
) ENGINE=InnoDB;

-- 5. Voice Command, OCR Reading & Safety Alert Logs (1:N with navigation_sessions)
CREATE TABLE voice_ocr_logs (
  id BIGINT AUTO_INCREMENT PRIMARY KEY,
  session_id INT NOT NULL,
  event_type ENUM('ocr_read', 'voice_command', 'safety_alert', 'exit_guide') NOT NULL,
  input_text VARCHAR(500) NOT NULL,
  spoken_response TEXT NOT NULL,
  created_at DATETIME NOT NULL DEFAULT CURRENT_TIMESTAMP,
  CONSTRAINT fk_voice_ocr_session
    FOREIGN KEY (session_id) REFERENCES navigation_sessions(id)
    ON DELETE CASCADE ON UPDATE CASCADE,
  INDEX idx_voice_type (event_type),
  INDEX idx_voice_time (created_at DESC)
) ENGINE=InnoDB;

-- Helpful Analytical Views for Project Demo
CREATE VIEW v_detection_summary AS
SELECT
  label,
  model_source,
  category,
  COUNT(*) AS total_hits,
  SUM(is_critical) AS critical_alerts,
  ROUND(AVG(confidence) * 100, 1) AS avg_confidence_pct,
  MAX(detected_at) AS last_seen
FROM detection_logs
GROUP BY label, model_source, category
ORDER BY total_hits DESC;

CREATE VIEW v_session_overview AS
SELECT
  s.id AS session_id,
  u.full_name AS user_name,
  s.mode,
  s.started_at,
  s.ended_at,
  COUNT(DISTINCT d.id) AS logged_detections,
  COUNT(DISTINCT v.id) AS logged_voice_ocr_events,
  SUM(COALESCE(d.is_critical, 0)) AS critical_events
FROM navigation_sessions s
JOIN users u ON u.id = s.user_id
LEFT JOIN detection_logs d ON d.session_id = s.id
LEFT JOIN voice_ocr_logs v ON v.session_id = s.id
GROUP BY s.id, u.full_name, s.mode, s.started_at, s.ended_at
ORDER BY s.id DESC;

-- ============================================================================
-- Seed Data for Immediate Presentation / Demonstration
-- ============================================================================
INSERT INTO users (id, full_name, preferred_language, server_url)
VALUES
  (1, 'BlindGuard User', 'en-US', 'http://192.168.0.100:5000');

INSERT INTO emergency_contacts (user_id, contact_name, phone_number, relation, is_primary)
VALUES
  (1, 'Primary Guardian', '+8801700000001', 'Family', 1),
  (1, 'Emergency Caretaker', '+8801800000002', 'Caretaker', 0);

INSERT INTO navigation_sessions (id, user_id, mode, started_at, ended_at, total_detections, total_alerts)
VALUES
  (1, 1, 'exit_guide', NOW() - INTERVAL 15 MINUTE, NOW() - INTERVAL 5 MINUTE, 6, 2),
  (2, 1, 'scan', NOW() - INTERVAL 4 MINUTE, NULL, 4, 1);

INSERT INTO detection_logs (session_id, label, category, confidence, direction, bbox_height, is_critical, model_source, detected_at)
VALUES
  (1, 'chair', 'critical_obstacle', 0.8420, 'ahead', 0.4200, 1, 'coco', NOW() - INTERVAL 14 MINUTE),
  (1, 'wall', 'wall', 0.7510, 'on your left', 0.7800, 0, 'exit_detector', NOW() - INTERVAL 13 MINUTE),
  (1, 'door', 'exit', 0.6950, 'on your right', 0.5600, 0, 'exit_detector', NOW() - INTERVAL 12 MINUTE),
  (1, 'stairs', 'critical_obstacle', 0.6640, 'ahead', 0.3900, 1, 'exit_detector', NOW() - INTERVAL 10 MINUTE),
  (1, 'fan', 'fixture', 0.7830, 'ahead', 0.2400, 0, 'indoor_items', NOW() - INTERVAL 8 MINUTE),
  (1, 'window', 'fixture', 0.7120, 'on your right', 0.3500, 0, 'indoor_items', NOW() - INTERVAL 6 MINUTE),
  (2, 'person', 'critical_obstacle', 0.9100, 'ahead', 0.5100, 1, 'coco', NOW() - INTERVAL 3 MINUTE),
  (2, 'laptop', 'obstacle', 0.8050, 'on your left', 0.2900, 0, 'coco', NOW() - INTERVAL 2 MINUTE),
  (2, 'bottle', 'general', 0.7340, 'on your right', 0.2200, 0, 'coco', NOW() - INTERVAL 1 MINUTE),
  (2, 'door', 'exit', 0.7680, 'ahead', 0.6100, 0, 'exit_detector', NOW());

INSERT INTO voice_ocr_logs (session_id, event_type, input_text, spoken_response, created_at)
VALUES
  (1, 'safety_alert', 'chair', 'Warning! chair very close ahead.', NOW() - INTERVAL 14 MINUTE),
  (1, 'exit_guide', 'exit_detector:door', 'Exit door on your right. Turn slightly right and walk forward.', NOW() - INTERVAL 12 MINUTE),
  (2, 'voice_command', 'read the text in front of me', 'Processed voice command', NOW() - INTERVAL 2 MINUTE),
  (2, 'ocr_read', 'OCR scan', 'It says: EXIT ROOM 302 COMPUTER LAB', NOW() - INTERVAL 2 MINUTE);

-- Sample Demo Queries:
-- SELECT * FROM v_detection_summary;
-- SELECT * FROM v_session_overview;
-- SELECT * FROM detection_logs WHERE is_critical = 1 ORDER BY detected_at DESC;
