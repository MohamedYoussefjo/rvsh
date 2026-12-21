-- =============================================================================
--  Schéma SQLite de RVSH
--  Idempotent : peut être rejoué sans perte de données (IF NOT EXISTS).
--  Les données matérielles/logicielles restent dans OCS Inventory.
-- =============================================================================
PRAGMA journal_mode = WAL;
PRAGMA foreign_keys = ON;

-- Utilisateurs gérés par RVSH (indépendants des comptes Linux)
CREATE TABLE IF NOT EXISTS users (
    id          INTEGER PRIMARY KEY AUTOINCREMENT,
    login       TEXT    NOT NULL UNIQUE,
    fullname    TEXT    NOT NULL DEFAULT '',
    email       TEXT    NOT NULL DEFAULT '',
    role        TEXT    NOT NULL DEFAULT 'user' CHECK (role IN ('user', 'admin')),
    pass_hash   TEXT    NOT NULL,
    locked      INTEGER NOT NULL DEFAULT 0 CHECK (locked IN (0, 1)),
    created_at  TEXT    NOT NULL DEFAULT (datetime('now', 'localtime')),
    last_login  TEXT
);

-- Machines du réseau virtuel
CREATE TABLE IF NOT EXISTS hosts (
    id          INTEGER PRIMARY KEY AUTOINCREMENT,
    name        TEXT    NOT NULL UNIQUE,
    address     TEXT    NOT NULL,
    port        INTEGER NOT NULL DEFAULT 22 CHECK (port BETWEEN 1 AND 65535),
    ssh_user    TEXT    NOT NULL DEFAULT 'rvsh',
    description TEXT    NOT NULL DEFAULT '',
    status      TEXT    NOT NULL DEFAULT 'unknown' CHECK (status IN ('up', 'down', 'unknown')),
    last_check  TEXT,
    created_at  TEXT    NOT NULL DEFAULT (datetime('now', 'localtime'))
);

-- Associations utilisateurs <-> machines (droits d'accès)
CREATE TABLE IF NOT EXISTS user_hosts (
    user_id     INTEGER NOT NULL REFERENCES users(id) ON DELETE CASCADE,
    host_id     INTEGER NOT NULL REFERENCES hosts(id) ON DELETE CASCADE,
    granted_at  TEXT    NOT NULL DEFAULT (datetime('now', 'localtime')),
    granted_by  TEXT    NOT NULL DEFAULT '',
    PRIMARY KEY (user_id, host_id)
);

-- Sessions RVSH (une ligne par niveau : connect A -> connect B -> su ...)
CREATE TABLE IF NOT EXISTS sessions (
    id          INTEGER PRIMARY KEY AUTOINCREMENT,
    user_id     INTEGER NOT NULL REFERENCES users(id) ON DELETE CASCADE,
    host_id     INTEGER          REFERENCES hosts(id) ON DELETE SET NULL,
    parent_id   INTEGER          REFERENCES sessions(id) ON DELETE SET NULL,
    pid         INTEGER NOT NULL,
    client      TEXT    NOT NULL DEFAULT '',
    started_at  TEXT    NOT NULL DEFAULT (datetime('now', 'localtime')),
    ended_at    TEXT,
    status      TEXT    NOT NULL DEFAULT 'active' CHECK (status IN ('active', 'closed', 'killed'))
);
CREATE INDEX IF NOT EXISTS idx_sessions_status ON sessions(status);

-- Journal des opérations
CREATE TABLE IF NOT EXISTS logs (
    id          INTEGER PRIMARY KEY AUTOINCREMENT,
    ts          TEXT    NOT NULL DEFAULT (datetime('now', 'localtime')),
    level       TEXT    NOT NULL DEFAULT 'INFO' CHECK (level IN ('DEBUG', 'INFO', 'WARN', 'ERROR', 'ALERT')),
    user        TEXT    NOT NULL DEFAULT '',
    host        TEXT    NOT NULL DEFAULT '',
    action      TEXT    NOT NULL,
    detail      TEXT    NOT NULL DEFAULT ''
);
CREATE INDEX IF NOT EXISTS idx_logs_ts     ON logs(ts);
CREATE INDEX IF NOT EXISTS idx_logs_action ON logs(action, user);

-- Demandes de transfert de fichiers (validées par l'administrateur)
CREATE TABLE IF NOT EXISTS transfers (
    id           INTEGER PRIMARY KEY AUTOINCREMENT,
    user_id      INTEGER NOT NULL REFERENCES users(id) ON DELETE CASCADE,
    src_host_id  INTEGER NOT NULL REFERENCES hosts(id) ON DELETE CASCADE,
    src_path     TEXT    NOT NULL,
    dst_host_id  INTEGER NOT NULL REFERENCES hosts(id) ON DELETE CASCADE,
    dst_path     TEXT    NOT NULL,
    status       TEXT    NOT NULL DEFAULT 'pending'
                 CHECK (status IN ('pending', 'approved', 'rejected', 'done', 'failed')),
    requested_at TEXT    NOT NULL DEFAULT (datetime('now', 'localtime')),
    decided_at   TEXT,
    decided_by   TEXT
);

-- Messages entre utilisateurs (write / wall)
CREATE TABLE IF NOT EXISTS messages (
    id          INTEGER PRIMARY KEY AUTOINCREMENT,
    from_user   TEXT    NOT NULL,
    to_user     TEXT    NOT NULL,
    body        TEXT    NOT NULL,
    sent_at     TEXT    NOT NULL DEFAULT (datetime('now', 'localtime')),
    is_read     INTEGER NOT NULL DEFAULT 0
);

-- Alertes destinées à l'administrateur (évolution)
CREATE TABLE IF NOT EXISTS alerts (
    id          INTEGER PRIMARY KEY AUTOINCREMENT,
    ts          TEXT    NOT NULL DEFAULT (datetime('now', 'localtime')),
    level       TEXT    NOT NULL DEFAULT 'WARN',
    user        TEXT    NOT NULL DEFAULT '',
    message     TEXT    NOT NULL,
    ack         INTEGER NOT NULL DEFAULT 0
);

-- Métriques simples collectées par check_hosts.sh / status (évolution)
CREATE TABLE IF NOT EXISTS metrics (
    id          INTEGER PRIMARY KEY AUTOINCREMENT,
    host_id     INTEGER NOT NULL REFERENCES hosts(id) ON DELETE CASCADE,
    ts          TEXT    NOT NULL DEFAULT (datetime('now', 'localtime')),
    load1       REAL,
    mem_pct     INTEGER,
    disk_pct    INTEGER,
    uptime      TEXT
);

-- Configuration propre au programme (clé / valeur)
CREATE TABLE IF NOT EXISTS config (
    key         TEXT PRIMARY KEY,
    value       TEXT NOT NULL
);
INSERT OR IGNORE INTO config(key, value) VALUES ('schema_version', '1');
