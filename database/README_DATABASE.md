# BlindGuard Database Architecture

BlindGuard uses a **dual-layer relational database** built around the same **5-table 3NF schema**:
1. **On-Device SQLite (`blindguard.db`)** inside the Flutter Android app — works **100% offline** in real time, storing every critical alert, detected object, Exit Guide event, OCR text reading, voice command, and emergency contact. Viewable directly on the phone via the **DB** button in the top bar.
2. **MySQL 8.0 (`blindguard_db`) + Node.js/Express Backend (`D:/blindguard/backend`)** — for laptop database inspection (**MySQL Workbench** / **XAMPP phpMyAdmin** / **Web Dashboard at `http://localhost:5000`**) and one-tap **Sync SQLite → MySQL** from the phone over Wi-Fi.

## Entity-Relationship Diagram

```mermaid
erDiagram
    USERS ||--o{ EMERGENCY_CONTACTS : has
    USERS ||--o{ NAVIGATION_SESSIONS : starts
    NAVIGATION_SESSIONS ||--o{ DETECTION_LOGS : records
    NAVIGATION_SESSIONS ||--o{ VOICE_OCR_LOGS : records

    USERS {
        int id PK
        varchar full_name
        varchar preferred_language
        varchar server_url
        datetime created_at
    }
    EMERGENCY_CONTACTS {
        int id PK
        int user_id FK
        varchar contact_name
        varchar phone_number
        varchar relation
        tinyint is_primary
    }
    NAVIGATION_SESSIONS {
        int id PK
        int user_id FK
        enum mode "scan | exit_guide"
        datetime started_at
        datetime ended_at
        int total_detections
        int total_alerts
    }
    DETECTION_LOGS {
        bigint id PK
        int session_id FK
        varchar label
        enum category
        decimal confidence
        enum direction
        decimal bbox_height
        tinyint is_critical
        enum model_source "coco | exit_detector | indoor_items"
        datetime detected_at
    }
    VOICE_OCR_LOGS {
        bigint id PK
        int session_id FK
        enum event_type "ocr_read | voice_command | safety_alert | exit_guide"
        varchar input_text
        text spoken_response
        datetime created_at
    }
```

## How to Show the Database in Your Presentation

### Option 1: In-App SQLite Viewer (On Phone)
1. Open **BlindGuard** on your Android phone.
2. Scan surroundings (`chair`, `door`, `wall`, `fan`, `window`) or use **Tap to Speak** (`"read the text in front of me"`).
3. Tap **DB** (top-right button) — or say **"open database"** / **"history"** — to show live rows across **Overview & Sync**, **Detections**, **OCR & Voice**, and **Contacts**.

### Option 2: MySQL Workbench / XAMPP phpMyAdmin (On Laptop)
1. Import `D:/blindguard/database/blindguard_mysql.sql` into MySQL Workbench or phpMyAdmin.
2. Run `SELECT * FROM v_detection_summary;` or `SELECT * FROM v_session_overview;` to show live relational joins and aggregates.

### Option 3: Live Phone → Laptop Server Sync Dashboard
1. Copy `D:/blindguard/backend/.env.example` to `.env` and fill your MySQL root password (`DB_PASS`). *(Even without MySQL credentials, the server automatically starts with a local SQLite mirror `blindguard_server.db`.)*
2. Run `node server.js` inside `D:/blindguard/backend`.
3. Open `http://localhost:5000` in your laptop browser.
4. On the phone (`DB -> Overview & Sync`), enter `http://<YOUR_LAPTOP_IP>:5000` and tap **Sync Now to Server**, then refresh the browser dashboard or MySQL Workbench!
