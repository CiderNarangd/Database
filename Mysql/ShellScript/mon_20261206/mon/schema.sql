-- MySQL 5.5 경량 모니터링 저장소 스키마. 적용: mysql -D <schema> < schema.sql

CREATE TABLE IF NOT EXISTS hosts (
  id          INT AUTO_INCREMENT PRIMARY KEY,
  hostname    VARCHAR(64) NOT NULL,
  host_ip     VARCHAR(45) NOT NULL,
  port        INT NOT NULL DEFAULT 3306,
  os_version  TINYINT NOT NULL,
  enabled     TINYINT NOT NULL DEFAULT 1,
  UNIQUE KEY uk_hostname (hostname)
) DEFAULT CHARSET=utf8mb4;

CREATE TABLE IF NOT EXISTS metrics (
  id                        BIGINT AUTO_INCREMENT PRIMARY KEY,
  ts                        DATETIME NOT NULL,
  host_id                   INT NOT NULL,
  os_up                     TINYINT NULL,
  ssh_ok                    TINYINT NULL,
  db_up                     TINYINT NULL,
  uptime                    BIGINT NULL,
  threads_connected         INT NULL,
  threads_running           INT NULL,
  max_connections           INT NULL,
  conn_usage_pct            DECIMAL(5,1) NULL,
  max_used_connections      INT NULL,
  aborted_connects          BIGINT NULL,
  questions                 BIGINT NULL,
  slow_queries              BIGINT NULL,
  table_locks_waited        BIGINT NULL,
  table_locks_immediate     BIGINT NULL,
  key_reads                 BIGINT NULL,
  key_read_requests         BIGINT NULL,
  created_tmp_disk_tables   BIGINT NULL,
  questions_delta           BIGINT NULL,
  slow_queries_delta        BIGINT NULL,
  table_locks_waited_delta  BIGINT NULL,
  key_reads_delta           BIGINT NULL,
  key_read_requests_delta   BIGINT NULL,
  key_hit_pct               DECIMAL(5,2) NULL,
  lock_wait_sessions        INT NULL,
  lock_wait_max_sec         INT NULL,
  cpu_used_pct              DECIMAL(5,1) NULL,
  cpu_iowait_pct            DECIMAL(5,1) NULL,
  load1                     DECIMAL(6,2) NULL,
  load5                     DECIMAL(6,2) NULL,
  mem_total_mb              INT NULL,
  mem_used_pct              DECIMAL(5,1) NULL,
  swap_used_mb              INT NULL,
  KEY idx_host_ts (host_id, ts),
  KEY idx_ts (ts)
) DEFAULT CHARSET=utf8mb4;

CREATE TABLE IF NOT EXISTS os_disk (
  id        BIGINT AUTO_INCREMENT PRIMARY KEY,
  ts        DATETIME NOT NULL,
  host_id   INT NOT NULL,
  mount     VARCHAR(255) NOT NULL,
  size_mb   BIGINT NULL,
  used_mb   BIGINT NULL,
  used_pct  TINYINT NULL,
  KEY idx_host_ts (host_id, ts),
  KEY idx_ts (ts)
) DEFAULT CHARSET=utf8mb4;

CREATE TABLE IF NOT EXISTS lock_events (
  id            BIGINT AUTO_INCREMENT PRIMARY KEY,
  host_id       INT NOT NULL,
  pl_id         BIGINT NOT NULL,
  first_seen    DATETIME NOT NULL,
  last_seen     DATETIME NOT NULL,
  max_wait_sec  INT NOT NULL,
  user          VARCHAR(64) NULL,
  db            VARCHAR(64) NULL,
  state         VARCHAR(64) NULL,
  info          VARCHAR(300) NULL,
  holder_guess  TEXT NULL,
  UNIQUE KEY uk_episode (host_id, pl_id, first_seen),
  KEY idx_last_seen (last_seen)
) DEFAULT CHARSET=utf8mb4;

CREATE TABLE IF NOT EXISTS alert_log (
  id        BIGINT AUTO_INCREMENT PRIMARY KEY,
  ts        DATETIME NOT NULL,
  hostname  VARCHAR(64) NOT NULL,
  rule      VARCHAR(255) NOT NULL,
  severity  VARCHAR(10) NOT NULL,
  kind      VARCHAR(10) NOT NULL,
  message   TEXT NOT NULL,
  KEY idx_ts (ts)
) DEFAULT CHARSET=utf8mb4;
