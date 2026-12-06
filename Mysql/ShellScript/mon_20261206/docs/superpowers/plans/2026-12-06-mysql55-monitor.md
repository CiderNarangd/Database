# MySQL 5.5 경량 모니터링 Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Manager(192.168.56.51)에서 cron으로 MySQL 5.5 대상들의 OS/DB 메트릭을 pull 수집해 로컬 MySQL 8.4 `mon` 스키마에 14일 보관하고, 장애 시 Slack(웹훅 미설정 시 outbox 파일)으로 알린다.

**Architecture:** bash 라이브러리 5개(`lib/`)와 진입 스크립트 2개(`mon_collect.sh`, `mon_purge.sh`)로 구성한다. 파싱과 판정은 stdin/인자를 받아 stdout으로 내보내는 순수 함수라서 fixture로 단위 테스트한다. 원격 접속(TCP, ssh, mysql)과 저장소 접근은 얇은 함수로 분리해 랩(orcl-19c-rman)에서 통합 테스트한다. 알람 상태는 `state/` 파일에 두어 저장소와 독립적으로 동작한다.

**Tech Stack:** bash 5.1(Manager), mysql 8.4 client(`/usr/local/mysql/bin/mysql`), curl, sshpass, flock, timeout. 추가 설치 없음.

**Spec:** `/storage/scripts/docs/superpowers/specs/2026-12-06-mysql55-monitor-design.md`

> 이 디렉터리는 git 저장소가 아니므로 commit 단계가 없다. 각 Task의 마지막 테스트 통과가 체크포인트다.

## Global Constraints

- 설치 위치: `/storage/scripts/mon/` (MON_HOME). 상태 `state/`, 로그 `logs/`
- 대상에는 아무것도 설치하지 않는다. 원격 명령은 `cat /proc/stat; cat /proc/meminfo; cat /proc/loadavg; df -P ...`만 쓴다
- 대상 DB 조회는 `SHOW GLOBAL STATUS`, `SHOW GLOBAL VARIABLES`, `SHOW FULL PROCESSLIST`만 쓴다. 테이블 SELECT와 `information_schema.TABLES`는 금지(MyISAM 락 유발)
- mysql 호출은 항상 `--ssl-mode=DISABLED --connect-timeout=5 -N -B`, 비밀번호는 `MYSQL_PWD` 환경변수로 넘긴다
- 타임아웃: TCP 3초, ssh `ConnectTimeout=5`, mysql connect 5초, 원격 호출 전체 `timeout 20`
- ping 사용 금지(사내 ICMP 차단). OS 생존은 TCP 22/3306 응답으로만 판정한다
- os_version 4/5 호스트에만 ssh 레거시 옵션: `-o KexAlgorithms=+diffie-hellman-group1-sha1,diffie-hellman-group14-sha1 -o HostKeyAlgorithms=+ssh-rsa -o PubkeyAcceptedAlgorithms=+ssh-rsa -o Ciphers=+aes128-cbc,3des-cbc`
- 기본 임계치: 시스템 다운 연속 3회 / DB 다운 연속 2회 / 락 30초 / 커넥션 80% 연속 2회 / 슬로우 10건/분 / CPU 90% 연속 5회 / 메모리 90% 연속 5회 / 디스크 85% WARNING, 95% CRITICAL / 재알림 3600초 / 보관 14일 / purge 배치 10000건
- `SLACK_WEBHOOK_URL`이 비어 있으면 `logs/slack_outbox.log`에 기록한다
- 직전 값(prev)이 180초보다 오래됐으면 없는 것으로 보고, 델타와 CPU를 NULL로 둔다
- 시간 의존 함수는 `MON_NOW`(epoch)가 설정되어 있으면 그 값을 현재 시각으로 쓴다(테스트용)

## Review Focus

1. **PROCESSLIST Info에 따옴표, 백슬래시, 탭, 개행이 있는 쿼리**: SQL INSERT나 Slack JSON이 깨지지 않고 저장·발송돼야 한다 → Task 5 `json_escape` 테스트, Task 6 `sql_val` 테스트
2. **수집기 공백(cron 정지 후 재개), MySQL 재시작으로 카운터가 줄어든 경우**: 델타가 NULL이어야 하고 슬로우 쿼리 오알람이 나면 안 된다 → Task 1 `prev_get` 만료 테스트, Task 4 `counter_delta` 테스트
3. **특수문자가 든 마운트 경로(`/`, `/u01/app`, `/data-1`)**: state 파일 이름이 안전해야 하고 마운트끼리 상태가 섞이면 안 된다 → Task 5 `rule_key` 테스트
4. **수집 중 저장소 DB 장애**: 대상 알람은 그대로 나가고 "저장소 장애" 알람이 1회만 나가야 한다 → Task 7 통합 테스트 `repo down`
5. **처음 등록된 호스트(prev 없음)**: CPU와 델타가 NULL이고 알람이 나지 않아야 한다 → Task 3 `cpu_pct` 첫 실행 테스트, Task 7 첫 실행 검증

---

## File Structure

```
/storage/scripts/mon/
  mon.conf                # 설정 (Task 1)
  schema.sql              # mon 스키마 DDL (Task 1)
  lib/common.sh           # 설정 로드, 로그, 시각, prev 상태 저장 (Task 1)
  lib/remote.sh           # TCP probe, ssh 옵션/수집, 섹션 분리 (Task 2)
  lib/os_parse.sh         # /proc, df 파싱 (Task 3)
  lib/db.sh               # mysql 조회, 오류 분류, status/delta, 락 파싱 (Task 4)
  lib/alert.sh            # 알람 상태기계, 메시지, Slack/outbox (Task 5)
  lib/store.sh            # SQL 생성, 저장소 실행, 락 에피소드 (Task 6)
  mon_collect.sh          # 수집 진입점, --check (Task 7)
  mon_purge.sh            # 보관기간 정리 (Task 8)
  tests/assert.sh         # 테스트 하네스 (Task 1)
  tests/run_unit.sh       # tests/test_*.sh 전부 실행 (Task 1)
  tests/fixtures/         # /proc, df, processlist 샘플
  tests/test_*.sh         # 단위 테스트 (네트워크 불필요)
  tests/it_*.sh           # 통합 테스트 (랩 rman + 저장소 mon_test 스키마 필요)
```

---

### Task 1: 뼈대, 설정, 스키마, 테스트 하네스, 랩 준비

**Files:**
- Create: `mon/mon.conf`, `mon/schema.sql`, `mon/lib/common.sh`, `mon/tests/assert.sh`, `mon/tests/run_unit.sh`, `mon/tests/test_common.sh`, `mon/tests/it_schema.sh`

**Interfaces:**
- Produces:
  - `mon.conf` 변수: `REPO_HOST=localhost REPO_PORT=3306 REPO_USER=root REPO_PASS=oracle REPO_DB=mon`, `MON_DB_USER=monitor MON_DB_PASS=monitor`, `SSH_USER=root SSH_PASS=oracle`, `SLACK_WEBHOOK_URL=""`, `TCP_TIMEOUT=3 SSH_CONNECT_TIMEOUT=5 MYSQL_CONNECT_TIMEOUT=5 REMOTE_TIMEOUT=20`, `REMIND_SEC=3600 PREV_MAX_AGE=180`, `SYS_DOWN_CONSEC=3 DB_DOWN_CONSEC=2 SSH_ERR_CONSEC=2 LOCK_WAIT_SEC=30 CONN_PCT=80 CONN_CONSEC=2 SLOW_PER_MIN=10 CPU_PCT=90 CPU_CONSEC=5 MEM_PCT=90 MEM_CONSEC=5 DISK_WARN_PCT=85 DISK_CRIT_PCT=95`, `RETENTION_DAYS=14 PURGE_BATCH=10000`. 모든 변수는 `: "${VAR:=default}"` 형태로 써서 환경변수로 덮어쓸 수 있게 한다
  - `common.sh`: `MON_HOME`(lib의 상위 디렉터리), `mon_load_conf [path]`(conf를 source한 뒤 `MON_STATE_DIR`/`MON_LOG_DIR`를 기본값 `$MON_HOME/state`·`$MON_HOME/logs`로 정하고 mkdir, `PATH`에 `/usr/local/mysql/bin` 추가), `now_epoch`(→`${MON_NOW:-$(date +%s)}`), `fmt_ts EPOCH`(→`YYYY-mm-dd HH:MM:SS`), `log MSG...`(`[ts] msg`를 `$MON_LOG_DIR/mon_collect.log`에 append), `prev_save HOST KEY=VAL...`(`state/<host>.prev`를 `ts=<now>`와 함께 덮어씀), `prev_get HOST KEY`(→값. 파일이 없거나 `now-ts > PREV_MAX_AGE`면 빈 문자열)
  - `schema.sql` (`CREATE ... IF NOT EXISTS`, 스키마 이름은 하드코딩하지 않음. 적용할 때 `-D`로 지정):
    - `hosts(id PK AI, hostname UNIQUE, host_ip, port INT DEFAULT 3306, os_version TINYINT, enabled TINYINT DEFAULT 1)`
    - `metrics(id BIGINT PK AI, ts DATETIME, host_id INT, <METRIC_COLS>, KEY(host_id,ts), KEY(ts))`. METRIC_COLS(순서 고정, Task 6에서 재사용): `os_up ssh_ok db_up uptime threads_connected threads_running max_connections conn_usage_pct max_used_connections aborted_connects questions slow_queries table_locks_waited table_locks_immediate key_reads key_read_requests created_tmp_disk_tables questions_delta slow_queries_delta table_locks_waited_delta key_reads_delta key_read_requests_delta key_hit_pct lock_wait_sessions lock_wait_max_sec cpu_used_pct cpu_iowait_pct load1 load5 mem_total_mb mem_used_pct swap_used_mb`. pct는 DECIMAL(5,1)(key_hit_pct만 DECIMAL(5,2)), load는 DECIMAL(6,2), 카운터는 BIGINT, 나머지는 INT/TINYINT. 모두 NULL 허용
    - `os_disk(id PK AI, ts, host_id, mount VARCHAR(255), size_mb BIGINT, used_mb BIGINT, used_pct TINYINT, KEY(host_id,ts), KEY(ts))`
    - `lock_events(id PK AI, host_id, pl_id BIGINT, first_seen DATETIME, last_seen DATETIME, max_wait_sec INT, user VARCHAR(64), db VARCHAR(64), state VARCHAR(64), info VARCHAR(300), holder_guess TEXT, UNIQUE(host_id,pl_id,first_seen), KEY(last_seen))`
    - `alert_log(id PK AI, ts DATETIME, hostname VARCHAR(64), rule VARCHAR(100), severity VARCHAR(10), kind VARCHAR(10), message TEXT, KEY(ts))`
  - `assert.sh`: `assert_eq EXPECTED ACTUAL NAME`, `assert_contains HAYSTACK NEEDLE NAME`, `finish`(→ `pass=N fail=M`을 출력하고 fail>0이면 exit 1). 테스트 파일은 `MON_STATE_DIR`/`MON_LOG_DIR`를 `mktemp -d`로 잡는다

- [ ] **Step 1: 하네스, 설정, common.sh 테스트 작성** — `tests/test_common.sh`

```bash
source "$(dirname "$0")/assert.sh"
export MON_STATE_DIR=$(mktemp -d) MON_LOG_DIR=$(mktemp -d)
source "$(dirname "$0")/../lib/common.sh"; mon_load_conf
MON_NOW=1000 prev_save h1 questions=100 cpu="cpu 1 2 3"
MON_NOW=1100; assert_eq 100 "$(prev_get h1 questions)" "prev fresh"
assert_eq "cpu 1 2 3" "$(prev_get h1 cpu)" "prev value with spaces"
MON_NOW=1181; assert_eq "" "$(prev_get h1 questions)" "prev stale >180s"
assert_eq "" "$(prev_get nohost questions)" "prev missing host"
assert_eq "1970-01-01 09:16:40" "$(TZ=Asia/Seoul fmt_ts 1000)" "fmt_ts"
assert_eq "/usr/local/mysql/bin" "$(tr ':' '\n' <<<"$PATH" | grep -x /usr/local/mysql/bin | head -1)" "PATH has mysql"
finish
```

- [ ] **Step 2: 실행해서 실패 확인** — Run: `bash /storage/scripts/mon/tests/run_unit.sh` / Expected: `test_common.sh` FAIL (`common.sh` 없음)

- [ ] **Step 3: `mon.conf`, `lib/common.sh`, `tests/run_unit.sh` 구현** — `run_unit.sh`는 `tests/test_*.sh`를 순서대로 bash로 실행하고, 하나라도 실패하면 exit 1

- [ ] **Step 4: 단위 테스트 통과 확인** — Run: `bash /storage/scripts/mon/tests/run_unit.sh` / Expected: `test_common.sh: pass=6 fail=0`

- [ ] **Step 5: `schema.sql` 작성 후 운영 스키마 `mon`과 테스트용 `mon_test`에 적용**

Run:
```bash
cd /storage/scripts/mon
for db in mon mon_test; do MYSQL_PWD=oracle mysql -uroot -e "CREATE DATABASE IF NOT EXISTS $db"; MYSQL_PWD=oracle mysql -uroot -D $db < schema.sql; done
```
Expected: 오류 없음. 한 번 더 실행해도 오류 없음(멱등)

- [ ] **Step 6: `tests/it_schema.sh` 작성 및 실행** — 두 스키마에 테이블 5개(`hosts metrics os_disk lock_events alert_log`)가 있고, `metrics`의 컬럼 순서가 `id ts host_id` + METRIC_COLS와 같은지 `information_schema.COLUMNS`로 비교한다 / Expected: `pass=... fail=0`

- [ ] **Step 7: 랩 대상 준비 (orcl-19c-rman)**

Run:
```bash
sshpass -p oracle ssh root@192.168.56.199 "mysql -uroot -poralce -e \"
SET SESSION old_passwords=0;
GRANT PROCESS ON *.* TO 'monitor'@'192.168.56.51' IDENTIFIED BY 'monitor';
CREATE DATABASE IF NOT EXISTS montest;
CREATE TABLE IF NOT EXISTS montest.t1 (id INT PRIMARY KEY, v VARCHAR(10)) ENGINE=MyISAM;
INSERT IGNORE INTO montest.t1 VALUES (1,'a'),(2,'b');\""
MYSQL_PWD=oracle mysql -uroot -D mon -e "INSERT IGNORE INTO hosts (hostname,host_ip,port,os_version) VALUES ('orcl-19c-rman','192.168.56.199',3306,7)"
MYSQL_PWD=monitor mysql -h192.168.56.199 -umonitor --ssl-mode=DISABLED -N -e "SHOW FULL PROCESSLIST" | head -1
```
Expected: 마지막 명령이 processlist 한 행을 출력(monitor 계정으로 접속되고 PROCESS 권한이 있음)

---

### Task 2: 원격 접근 (TCP probe, ssh)

**Files:**
- Create: `mon/lib/remote.sh`, `mon/tests/test_remote.sh`, `mon/tests/it_remote.sh`

**Interfaces:**
- Consumes: `common.sh` 설정 변수
- Produces:
  - `tcp_probe IP PORT` → `open`(rc 0) | `refused`(rc 1) | `timeout`(rc 124). `timeout $TCP_TIMEOUT bash -c "</dev/tcp/$IP/$PORT"`의 종료 코드로 판정
  - `os_alive P22 P3306` → 둘 중 하나라도 `timeout`이 아니면 rc 0
  - `ssh_opts_for OS_VERSION` → ssh 옵션을 한 줄에 하나씩 출력. 공통: `-o ConnectTimeout=$SSH_CONNECT_TIMEOUT -o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null -o LogLevel=ERROR`. `SSH_PASS`가 비어 있으면 `-o BatchMode=yes` 추가. 4/5면 Global Constraints의 레거시 옵션 추가
  - `ssh_collect IP OS_VERSION` → stdout에 `@@STAT`, `@@MEM`, `@@LOAD`, `@@DF` 마커로 구분된 원본 출력. 실패하면 rc≠0. 원격 명령: `echo @@STAT; cat /proc/stat; echo @@MEM; cat /proc/meminfo; echo @@LOAD; cat /proc/loadavg; echo @@DF; df -P -l -x tmpfs -x devtmpfs -x iso9660`. `SSH_PASS`가 있으면 `sshpass -p`로 감싸고, 전체를 `timeout $REMOTE_TIMEOUT`으로 감싼다
  - `split_section NAME` (stdin) → `@@NAME` 다음 줄부터 다음 `@@` 마커 전까지 출력

- [ ] **Step 1: 단위 테스트 작성** — `tests/test_remote.sh`

```bash
raw=$'@@STAT\ncpu  1 2 3\n@@MEM\nMemTotal: 10 kB\n@@LOAD\n0.1 0.2 0.3 1/2 3\n@@DF\nhdr\n/dev/x 10 5 5 50% /'
assert_eq "cpu  1 2 3" "$(split_section STAT <<<"$raw")" "split STAT"
assert_eq $'hdr\n/dev/x 10 5 5 50% /' "$(split_section DF <<<"$raw")" "split DF last section"
assert_contains "$(ssh_opts_for 5)" "KexAlgorithms=+diffie-hellman-group1-sha1,diffie-hellman-group14-sha1" "legacy kex for 5"
assert_contains "$(ssh_opts_for 4)" "Ciphers=+aes128-cbc,3des-cbc" "legacy cipher for 4"
assert_eq "" "$(ssh_opts_for 6 | grep -i kex)" "no legacy for 6"
assert_contains "$(SSH_PASS= ssh_opts_for 7)" "BatchMode=yes" "key auth uses BatchMode"
os_alive timeout refused; assert_eq 0 $? "refused means alive"
os_alive timeout timeout; assert_eq 1 $? "both timeout means dead"
```

- [ ] **Step 2: 실패 확인** — Run: `bash mon/tests/test_remote.sh` / Expected: FAIL(함수 없음)
- [ ] **Step 3: `lib/remote.sh` 구현**
- [ ] **Step 4: 단위 테스트 통과** — Expected: `fail=0`
- [ ] **Step 5: 통합 테스트 작성 및 실행** — `tests/it_remote.sh`: `tcp_probe 192.168.56.199 22`→`open`, `tcp_probe 192.168.56.199 3307`→`refused`, `tcp_probe 192.168.56.250 22`→`timeout`. `ssh_collect 192.168.56.199 7 | split_section STAT | head -1`이 `cpu `로 시작. `SSH_PASS=wrong ssh_collect ...`은 rc≠0 / Expected: `fail=0`

---

### Task 3: OS 메트릭 파서

**Files:**
- Create: `mon/lib/os_parse.sh`, `mon/tests/test_os_parse.sh`, `mon/tests/fixtures/{meminfo_el7,meminfo_el5,df_el7}`

**Interfaces:**
- Produces (모두 순수 함수, 소수점은 `%.1f`):
  - `cpu_pct PREV_LINE CUR_LINE` → `"used iowait"`. prev가 비었거나 total 델타 ≤0이면 `"NULL NULL"`. 필드 2~9(user..steal)를 있는 만큼만 합산하고 guest/guest_nice는 뺀다(user에 이미 포함). used = total − idle − iowait
  - `mem_stats` (stdin meminfo) → `"total_mb used_pct swap_used_mb"`. MB는 정수(kB/1024 버림). avail = MemAvailable, 없으면 MemFree+Buffers+Cached
  - `load_stats` (stdin loadavg) → `"load1 load5"`
  - `disk_rows` (stdin `df -P`) → 줄마다 `mount<TAB>size_mb<TAB>used_mb<TAB>used_pct`. 헤더와 Filesystem이 `tmpfs|devtmpfs|none|udev|shm`인 줄은 뺀다. pct는 Capacity 컬럼에서 `%`를 떼서 쓴다

- [ ] **Step 1: fixture와 테스트 작성** — fixture 값: `meminfo_el7` = MemTotal 8000000, MemFree 1000000, MemAvailable 2000000, Buffers 100000, Cached 500000, SwapTotal 2048000, SwapFree 1024000. `meminfo_el5` = 같은 값에서 MemAvailable 줄만 없음. `df_el7` = 헤더 + `/dev/mapper/ol-root 94320640 35651584 58669056 38% /`, `devtmpfs 4000000 0 4000000 0% /dev`, `tmpfs 4000000 1000 3999000 1% /dev/shm`, `/dev/sda1 1038336 200000 838336 20% /boot`

```bash
assert_eq "25.0 12.5" "$(cpu_pct 'cpu  100 0 100 700 100 0 0 0 0 0' 'cpu  200 0 200 1200 200 0 0 0 0 0')" "cpu el7"
assert_eq "25.0 12.5" "$(cpu_pct 'cpu  10 0 10 70 10 0 0' 'cpu  20 0 20 120 20 0 0')" "cpu 2.6.9 7 fields"
assert_eq "25.0 12.5" "$(cpu_pct 'cpu  100 0 100 700 100 0 0 0 50 0' 'cpu  200 0 200 1200 200 0 0 0 150 0')" "guest excluded"
assert_eq "NULL NULL" "$(cpu_pct '' 'cpu  200 0 200 1200 200 0 0')" "first run"
assert_eq "NULL NULL" "$(cpu_pct 'cpu  200 0 200 1200 200 0 0' 'cpu  200 0 200 1200 200 0 0')" "no delta"
assert_eq "7812 75.0 1000" "$(mem_stats < $FX/meminfo_el7)" "mem MemAvailable"
assert_eq "7812 80.0 1000" "$(mem_stats < $FX/meminfo_el5)" "mem fallback"
assert_eq "0.52 0.40" "$(load_stats <<<'0.52 0.40 0.31 1/234 5678')" "load"
assert_eq $'/\t92110\t34816\t38\n/boot\t1014\t195\t20' "$(disk_rows < $FX/df_el7)" "disk rows"
```

- [ ] **Step 2: 실패 확인** / Expected: FAIL
- [ ] **Step 3: `lib/os_parse.sh` 구현** (awk 사용)
- [ ] **Step 4: 통과 확인** — Run: `bash mon/tests/run_unit.sh` / Expected: 모든 파일 `fail=0`

---

### Task 4: DB 수집, 오류 분류, 락 파싱

**Files:**
- Create: `mon/lib/db.sh`, `mon/tests/test_db.sh`, `mon/tests/fixtures/{status.tsv,processlist.tsv}`, `mon/tests/it_db.sh`

**Interfaces:**
- Consumes: `MON_DB_USER/MON_DB_PASS`, 타임아웃 변수
- Produces:
  - `db_collect IP PORT` → 연결 1회로 `SHOW GLOBAL STATUS; SHOW GLOBAL VARIABLES WHERE Variable_name='max_connections'; SELECT '@@PL'; SHOW FULL PROCESSLIST`를 실행한다. stdout은 status·변수 행, `@@PL`, processlist 행 순서. 실패하면 rc≠0이고 stderr 원문을 전역 `DB_ERR`에 넣는다. `timeout $REMOTE_TIMEOUT`으로 감싸고, timeout(124)이면 `DB_ERR="timeout"`
  - `classify_mysql_error TEXT` → `down` | `saturated` | `auth`. `ERROR 1040`→saturated. `ERROR 1045|1044|1130|2059`→auth. 그 외(2003, 2013, 2002, timeout, 빈 문자열, 알 수 없는 오류)→down. 알 수 없는 오류를 down으로 보는 이유: 누락보다 과잉 알람이 낫다
  - `status_get NAME` (stdin, `@@PL` 앞부분) → 값. 없으면 빈 문자열
  - `counter_delta PREV CUR PREV_UPTIME CUR_UPTIME` → 정수 또는 `NULL`. prev가 비었거나, CUR_UPTIME < PREV_UPTIME이거나, CUR < PREV면 NULL
  - `lock_wait_summary` (stdin processlist) → `"count max_sec"`. State가 `Waiting for table level lock` 또는 `Waiting for table metadata lock`인 세션 기준. 없으면 `"0 0"`
  - `lock_waits MIN_SEC` (stdin processlist) → 위 조건이면서 Time ≥ MIN_SEC인 줄마다 `id<TAB>user<TAB>db<TAB>time<TAB>state<TAB>info(앞 300자)`
  - `lock_holder_candidates DB WAIT_SEC` (stdin processlist) → `running<TAB>id<TAB>user<TAB>time<TAB>state<TAB>info`를 최대 1줄(같은 db, Command≠Sleep, 락 대기 아님, User≠`$MON_DB_USER`, Time 최대), 이어서 `sleep<TAB>...`를 최대 3줄(같은 db, Command=Sleep, Time ≥ WAIT_SEC, Time 내림차순)
- processlist 컬럼: `Id User Host db Command Time State Info`(mysql `-B`는 NULL을 `NULL`로, 탭과 개행을 `\t` `\n`으로 이스케이프해서 출력)

- [ ] **Step 1: fixture와 테스트 작성** — `processlist.tsv`(탭 구분):

```
10	app	10.0.0.5:5000	shop	Query	45	Waiting for table level lock	update orders set x=1
11	app	10.0.0.5:5001	shop	Query	12	Waiting for table level lock	select * from orders
12	app	10.0.0.6:6000	shop	Query	50	Sending data	select sleep(100) from orders
13	app	10.0.0.6:6001	shop	Sleep	80	NULL	NULL
14	app	10.0.0.6:6002	shop	Sleep	5	NULL	NULL
15	monitor	192.168.56.51:4000	NULL	Query	0	NULL	SHOW FULL PROCESSLIST
16	app	10.0.0.7:7000	other	Query	300	Sending data	select 1
17	app	10.0.0.8:8000	shop	Query	40	Waiting for table metadata lock	alter table orders add c int
```

```bash
assert_eq down      "$(classify_mysql_error "ERROR 2003 (HY000): Can't connect to MySQL server on '1.2.3.4:3306' (111)")" "2003"
assert_eq down      "$(classify_mysql_error "ERROR 2013 (HY000): Lost connection to MySQL server")" "2013"
assert_eq down      "$(classify_mysql_error "timeout")" "timeout"
assert_eq saturated "$(classify_mysql_error "ERROR 1040 (08004): Too many connections")" "1040"
assert_eq auth      "$(classify_mysql_error "ERROR 1045 (28000): Access denied for user 'monitor'")" "1045"
assert_eq auth      "$(classify_mysql_error "ERROR 2059 (HY000): Authentication plugin 'mysql_old_password' cannot be loaded")" "2059"
assert_eq auth      "$(classify_mysql_error "ERROR 1130 (HY000): Host '1.2.3.4' is not allowed")" "1130"
assert_eq 50   "$(counter_delta 100 150 1000 1060)" "delta"
assert_eq NULL "$(counter_delta '' 150 '' 1060)" "delta no prev"
assert_eq NULL "$(counter_delta 100 20 1000 30)" "delta restart (uptime down)"
assert_eq NULL "$(counter_delta 100 90 1000 1060)" "delta counter down"
assert_eq 151 "$(status_get Max_connections < $FX/status.tsv)" "status_get variable row"
assert_eq "3 45" "$(lock_wait_summary < $FX/processlist.tsv)" "lock summary"
assert_eq "10 17" "$(lock_waits 30 < $FX/processlist.tsv | cut -f1 | xargs)" "lock waits >=30"
cand=$(MON_DB_USER=monitor lock_holder_candidates shop 40 < $FX/processlist.tsv)
assert_eq $'running\t12\nsleep\t13' "$(cut -f1,2 <<<"$cand")" "holder candidates"
```
(`status.tsv`에는 최소 `Uptime 1060`, `Threads_connected 9`, `Max_connections 151` 등 탭 구분 행을 넣는다)

- [ ] **Step 2: 실패 확인** / Expected: FAIL
- [ ] **Step 3: `lib/db.sh` 구현**
- [ ] **Step 4: 통과 확인** / Expected: `fail=0`
- [ ] **Step 5: 통합 테스트** — `tests/it_db.sh`: `db_collect 192.168.56.199 3306` 결과에 `@@PL`이 있고 `status_get Uptime`이 숫자. `MON_DB_PASS=bad db_collect ...` → rc≠0, `classify_mysql_error "$DB_ERR"`=auth. `db_collect 192.168.56.199 3307` → down. rman에 old 해시 계정 `oldpw_t`를 만든 뒤 그 계정으로 접속 → `DB_ERR`에 `2059`, 분류 auth. 마지막에 계정 삭제 / Expected: `fail=0`

---

### Task 5: 알람 엔진과 Slack/outbox

**Files:**
- Create: `mon/lib/alert.sh`, `mon/tests/test_alert.sh`

**Interfaces:**
- Consumes: `now_epoch`, `fmt_ts`, `log`, `REMIND_SEC`, `SLACK_WEBHOOK_URL`, `MON_STATE_DIR`, `MON_LOG_DIR`
- Produces:
  - `rule_key TEXT` → 영숫자와 `_`만 남긴다(나머지 문자는 `_`). 예: `disk:/u01/app` → `disk__u01_app`
  - `alert_eval HOST IP RULE LEVEL NEED TITLE DETAIL` — LEVEL은 `OK|WARNING|CRITICAL`. 상태 파일은 `state/<host>.<rule_key RULE>`이고 내용은 `level consec last_notify`
    - 비정상(LEVEL≠OK): consec+1. consec ≥ NEED이고 저장된 level이 OK면 `fire`. 이미 비정상인데 level이 달라졌으면 즉시 `fire`(격상·격하). 같은 level이고 now−last_notify ≥ REMIND_SEC면 `remind`
    - OK: 저장된 level이 비정상이면 `recover`. consec=0
    - NEED에 못 미친 비정상은 저장 level을 OK로 둔다(알림 없음)
  - `alert_lock HOST IP IDS DETAIL` — IDS는 공백 구분 processlist id. 비어 있지 않으면 비정상. 상태 파일 `state/<host>.lock`에 알린 id 집합을 저장하고, 새 id가 있으면 즉시 `fire`(WARNING). 같은 집합이면 REMIND_SEC 규칙. 비면 `recover`
  - `notify KIND SEVERITY HOST IP TITLE DETAIL` — 메시지 형식(정확히):
    - fire: `:red_circle: [CRITICAL] <TITLE> - <HOST> (<IP>)` 또는 `:warning: [WARNING] ...`
    - remind: 첫 줄 앞에 `(지속) `
    - recover: `:large_green_circle: [복구] <TITLE> - <HOST> (<IP>)`
    - 둘째 줄: `<DETAIL> | <fmt_ts now>`
    - 메시지를 `slack_send`로 보내고, `logs/alerts.log`에 한 줄로 기록하고, `state/pending_alerts.tsv`에 `ts<TAB>host<TAB>rule<TAB>severity<TAB>kind<TAB>message`를 append(Task 6이 저장소로 flush)
  - `slack_send TEXT` — URL이 비면 `logs/slack_outbox.log`에 TEXT와 구분선 `----`를 append. URL이 있으면 `curl -s -m 10 -X POST -H 'Content-type: application/json' --data "{\"text\":\"$(json_escape TEXT)\"}"`. 실패하면 log만 남긴다
  - `json_escape TEXT` → `\`→`\\`, `"`→`\"`, 개행→`\n`, 탭→`\t`, CR→`\r`

- [ ] **Step 1: 테스트 작성** — 각 테스트 앞에서 state와 log 디렉터리를 새로 만든다. `outbox_count`는 `grep -c '^----$' $MON_LOG_DIR/slack_outbox.log`

```bash
for t in 0 60; do MON_NOW=$t alert_eval h 1.1.1.1 sys_down CRITICAL 3 "시스템 다운" "TCP 무응답"; done
assert_eq 0 "$(outbox_count)" "no alert before NEED"
MON_NOW=120 alert_eval h 1.1.1.1 sys_down CRITICAL 3 "시스템 다운" "TCP 무응답"
assert_eq 1 "$(outbox_count)" "fire at 3rd"
assert_contains "$(cat $MON_LOG_DIR/slack_outbox.log)" ":red_circle: [CRITICAL] 시스템 다운 - h (1.1.1.1)" "fire format"
MON_NOW=180 alert_eval h 1.1.1.1 sys_down CRITICAL 3 "시스템 다운" "x"; assert_eq 1 "$(outbox_count)" "no repeat"
MON_NOW=3720 alert_eval h 1.1.1.1 sys_down CRITICAL 3 "시스템 다운" "x"; assert_eq 2 "$(outbox_count)" "remind after 3600"
assert_contains "$(tail -3 $MON_LOG_DIR/slack_outbox.log)" "(지속)" "remind prefix"
MON_NOW=3780 alert_eval h 1.1.1.1 sys_down OK 3 "시스템 다운" ""; assert_eq 3 "$(outbox_count)" "recover"
assert_contains "$(tail -3 $MON_LOG_DIR/slack_outbox.log)" "[복구]" "recover format"
# disk escalation (fresh dirs)
MON_NOW=0  alert_eval h 1.1.1.1 "disk:/u01" WARNING 1 "디스크" "86%"
MON_NOW=60 alert_eval h 1.1.1.1 "disk:/u01" CRITICAL 1 "디스크" "96%"
assert_eq 2 "$(outbox_count)" "escalation notifies immediately"
assert_eq disk__u01_app "$(rule_key 'disk:/u01/app')" "rule_key"
assert_eq disk__data_1 "$(rule_key 'disk:/data-1')" "rule_key dash"
# lock (fresh dirs)
MON_NOW=0   alert_lock h 1.1.1.1 "10" "d"; MON_NOW=60 alert_lock h 1.1.1.1 "10" "d"
assert_eq 1 "$(outbox_count)" "lock same id once"
MON_NOW=120 alert_lock h 1.1.1.1 "10 17" "d"; assert_eq 2 "$(outbox_count)" "new lock id realerts"
MON_NOW=180 alert_lock h 1.1.1.1 "" "";       assert_eq 3 "$(outbox_count)" "lock recover"
assert_eq '{\"a\\b\"}\n\tx' "$(json_escape $'{"a\\b"}\n\tx')" "json_escape"
assert_eq 3 "$(wc -l < $MON_STATE_DIR/pending_alerts.tsv)" "pending alerts recorded"
```

- [ ] **Step 2: 실패 확인** / Expected: FAIL
- [ ] **Step 3: `lib/alert.sh` 구현**
- [ ] **Step 4: 통과 확인** / Expected: `fail=0`

---

### Task 6: 저장소 계층 (SQL 생성, 락 에피소드, flush)

**Files:**
- Create: `mon/lib/store.sh`, `mon/tests/test_store.sh`, `mon/tests/it_store.sh`

**Interfaces:**
- Consumes: `REPO_*` 변수, Task 1의 METRIC_COLS, Task 4의 `lock_waits` 출력 형식, Task 5의 `pending_alerts.tsv`
- Produces:
  - `METRIC_COLS` 배열(Task 1 순서 그대로)
  - `sql_val V` → `NULL`(V가 빈 문자열이거나 `NULL`일 때) 또는 `'escaped'`(`\`→`\\`, `'`→`\'`)
  - `sql_metrics HOST_ID TS_EPOCH` → 전역 연관배열 `M[col]`을 읽어 `INSERT INTO metrics (ts,host_id,<cols>) VALUES (FROM_UNIXTIME(ts),...);` 한 문장을 출력. 없는 키는 NULL
  - `sql_disk HOST_ID TS_EPOCH` (stdin `disk_rows`) → os_disk INSERT 문들
  - `lock_episodes HOST TS_EPOCH` (stdin `lock_waits` 출력) → 줄마다 `first_seen_epoch<TAB><원래 줄>`. `state/<host>.lockep`(`pl_id first_seen`)으로 진행 중인 에피소드를 이어가고, 이번에 안 보인 id는 닫는다(파일에서 삭제)
  - `sql_lock_events HOST_ID TS_EPOCH HOLDER_TEXT` (stdin `lock_episodes` 출력) → `INSERT ... ON DUPLICATE KEY UPDATE last_seen=VALUES(last_seen), max_wait_sec=GREATEST(max_wait_sec,VALUES(max_wait_sec)), holder_guess=VALUES(holder_guess)`
  - `sql_pending_alerts` → `pending_alerts.tsv`를 alert_log INSERT 문으로 바꿔 출력
  - `repo_exec` (stdin SQL) → `MYSQL_PWD=$REPO_PASS mysql -h$REPO_HOST -P$REPO_PORT -u$REPO_USER -D$REPO_DB --connect-timeout=5` 실행. rc 그대로 반환. 성공하면 호출자가 `pending_alerts.tsv`를 비운다(`flush_pending_alerts` = `sql_pending_alerts | repo_exec && : > pending_alerts.tsv`)

- [ ] **Step 1: 단위 테스트 작성**

```bash
assert_eq NULL "$(sql_val '')" "sql_val empty"
assert_eq NULL "$(sql_val NULL)" "sql_val NULL"
assert_eq "'it\\'s a\\\\b'" "$(sql_val "it's a\\b")" "sql_val escape"
declare -A M=([os_up]=1 [cpu_used_pct]=25.0 [db_up]=0)
s=$(sql_metrics 7 1000)
assert_contains "$s" "INSERT INTO metrics (ts,host_id,os_up,ssh_ok,db_up," "metrics col order"
assert_contains "$s" "VALUES (FROM_UNIXTIME(1000),7,'1',NULL,'0'," "metrics values"
w1=$'10\tapp\tshop\t45\tWaiting for table level lock\tq1'
w2=$'17\tapp\tshop\t40\tWaiting for table metadata lock\tq2'
assert_eq "1000" "$(MON_NOW=1000 lock_episodes h 1000 <<<"$w1" | cut -f1)" "episode start"
assert_eq "1000" "$(MON_NOW=1060 lock_episodes h 1060 <<<"$w1" | cut -f1)" "episode continues"
assert_eq "1120" "$(MON_NOW=1120 lock_episodes h 1120 <<<"$w2" | cut -f1)" "new episode id17"
assert_eq "1180" "$(MON_NOW=1180 lock_episodes h 1180 <<<"$w1" | cut -f1)" "id10 returns = new episode"
```

- [ ] **Step 2: 실패 확인** / Expected: FAIL
- [ ] **Step 3: `lib/store.sh` 구현**
- [ ] **Step 4: 통과 확인** / Expected: `fail=0`
- [ ] **Step 5: 통합 테스트** — `tests/it_store.sh`(`REPO_DB=mon_test`): Info가 `it's "x"\ty`인 lock 이벤트를 같은 에피소드로 두 번 저장 → `lock_events`에 1행, max_wait_sec이 더 큰 값, info가 원문과 같음. `sql_metrics` → `repo_exec` 후 SELECT로 `cpu_used_pct=25.0`. `REPO_PORT=3399 repo_exec <<<"SELECT 1"` → rc≠0. 끝나면 테스트 행 삭제 / Expected: `fail=0`

---

### Task 7: 수집 진입점 `mon_collect.sh` (+ `--check`)

**Files:**
- Create: `mon/mon_collect.sh`, `mon/tests/it_collect.sh`

**Interfaces:**
- Consumes: Task 1~6의 모든 함수
- Produces:
  - `mon_collect.sh` (인자 없음): `mon_load_conf` → `flock -n`(`state/collect.lock`, 이미 실행 중이면 log 남기고 exit 0) → `SELECT id,hostname,host_ip,port,os_version FROM hosts WHERE enabled=1`(저장소 장애면 `state/hosts.cache`의 마지막 목록 사용, 성공하면 캐시 갱신) → 호스트별 `collect_host` → `flush_pending_alerts` → 저장소 상태로 `alert_eval manager <REPO_HOST> repo ...` 평가(NEED 1, CRITICAL, 제목 "모니터링 저장소 장애")
  - `collect_host ID HOST IP PORT OSVER` 순서(스펙 6.1~6.4). 아래의 `alert_eval <rule> <LEVEL> <NEED>`는 `alert_eval "$HOST" "$IP" <rule> <LEVEL> <NEED> <TITLE> <DETAIL>`을 줄여 쓴 것이다. TITLE은 규칙별로 `시스템 다운`, `DB 인스턴스 다운`, `모니터링 계정 접속 오류`, `ssh 접속 오류`, `커넥션 사용률`, `커넥션 포화(1040)`, `슬로우 쿼리 급증`, `CPU 사용률`, `메모리 사용률`, `디스크 사용률 <mount>`, `락 대기`:
    1. `tcp_probe` 22와 PORT → `os_alive`. 죽었으면 `M[os_up]=0`, `alert_eval sys_down CRITICAL $SYS_DOWN_CONSEC`, metrics 1행 저장 후 **다른 규칙은 평가하지 않고** return. 살았으면 sys_down OK
    2. `ssh_collect` 성공 → cpu(prev `cpu` 줄 사용)/mem/load/disk 계산, `ssh_ok=1`, cpu·mem 알람(`CPU_CONSEC`/`MEM_CONSEC`), 마운트별 `disk:<mount>` 알람(≥CRIT → CRITICAL, ≥WARN → WARNING, 아니면 OK, NEED 1), `ssh_err` OK. 실패 → `ssh_ok=0`, `ssh_err` WARNING `$SSH_ERR_CONSEC`
    3. `db_collect` 성공 → status 컬럼, delta(`prev_get`), key_hit_pct(read_requests_delta>0일 때만), conn_usage_pct, `lock_wait_summary`, `conn` 알람(≥CONN_PCT, CONN_CONSEC), `slow` 알람(slow_queries_delta ≥ SLOW_PER_MIN, NEED 1), `lock_waits $LOCK_WAIT_SEC` → `alert_lock`(DETAIL에 대기 세션과 `lock_holder_candidates` 포함) → 락 에피소드 저장. `db_down`·`db_auth` OK. 실패 → `classify_mysql_error`: down → `db_down` CRITICAL `$DB_DOWN_CONSEC` / saturated → `conn` CRITICAL NEED 1(제목 "커넥션 포화(1040)"), db_down OK / auth → `db_auth` WARNING NEED 1. `db_up=0`
    4. `prev_save`(cpu 줄, 카운터들, uptime) — 수집에 성공한 값만
    5. metrics, os_disk, lock_events SQL을 모아 `repo_exec` 한 번 실행. 실패하면 전역 `REPO_FAILED=1`로 표시
  - `mon_collect.sh --check IP [PORT=3306] [OSVER=6]`: 저장하거나 알람을 보내지 않고 `[OK]`/`[NG]` 줄을 출력한다: `tcp 22`, `tcp <port>`, `ssh`(`ssh_collect`가 성공하고 STAT 섹션이 비어 있지 않으면 OK), `mysql`(실패하면 분류 결과 출력. `DB_ERR`에 2059가 있으면 `old_passwords 계정입니다. monitor 계정을 새 해시로 생성하세요: SET SESSION old_passwords=0; GRANT PROCESS ON *.* TO 'monitor'@'<Manager IP>' IDENTIFIED BY '...';`), `PROCESS 권한`(processlist에 자기 세션 외 행이 보이는지). 모두 OK면 exit 0, 아니면 1

- [ ] **Step 1: 통합 테스트 작성** — `tests/it_collect.sh`(`REPO_DB=mon_test`, 임시 state/log, mon_test.hosts에 rman 1행). 시나리오:
  - 1회 실행 → `mon_test.metrics`에 rman 1행, `os_up=1 ssh_ok=1 db_up=1`, `cpu_used_pct IS NULL`(첫 실행), `os_disk`에 `/` 행, outbox 없음
  - 5초 후 2회 실행 → 최신 행의 `cpu_used_pct IS NOT NULL`, `questions_delta IS NOT NULL`
  - `MON_DB_PASS=bad`로 실행 → outbox에 `모니터링 계정` WARNING 1건, `db_down` 알람 없음
  - repo down: `REPO_PORT=3399`로 실행 → outbox에 `모니터링 저장소 장애` 1건. 한 번 더 실행해도 추가 없음. `REPO_PORT` 원복 후 실행 → `[복구]` 1건, `mon_test.alert_log`에 쌓인 알람 행 존재
  - 중복 실행: `flock state/collect.lock sleep 5 &` 동안 실행 → 즉시 exit 0, log에 "still running"
  - `--check 192.168.56.199 3306 7` → exit 0, `[OK] mysql` 포함. `--check 192.168.56.199 3307 7` → exit 1
- [ ] **Step 2: 실패 확인** / Expected: FAIL(스크립트 없음)
- [ ] **Step 3: `mon_collect.sh` 구현** (`chmod +x`)
- [ ] **Step 4: 통과 확인** — Run: `bash mon/tests/it_collect.sh` / Expected: `fail=0`
- [ ] **Step 5: 전체 단위 테스트 회귀 확인** — Run: `bash mon/tests/run_unit.sh` / Expected: 모두 `fail=0`

---

### Task 8: 보관기간 정리, cron 등록, 운영 준비

**Files:**
- Create: `mon/mon_purge.sh`, `mon/tests/it_purge.sh`

**Interfaces:**
- Produces: `mon_purge.sh` — 테이블과 시각 컬럼 쌍 `metrics/ts, os_disk/ts, lock_events/last_seen, alert_log/ts`마다 `DELETE FROM t WHERE col < NOW() - INTERVAL $RETENTION_DAYS DAY LIMIT $PURGE_BATCH`를 `ROW_COUNT()=0`이 될 때까지 반복한다. 테이블별 삭제 건수를 log에 남긴다

- [ ] **Step 1: 테스트 작성** — `it_purge.sh`(`REPO_DB=mon_test PURGE_BATCH=2`): metrics에 15일 전 5행과 1일 전 1행, os_disk·lock_events·alert_log에 15일 전 각 3행을 넣고 실행 → 15일 전 행 0, 1일 전 1행 남음
- [ ] **Step 2: 실패 확인** / Expected: FAIL
- [ ] **Step 3: `mon_purge.sh` 구현** (`chmod +x`)
- [ ] **Step 4: 통과 확인** / Expected: `fail=0`
- [ ] **Step 5: cron 등록** (kinam 사용자 crontab에 추가. 기존 항목 유지)

```
* * * * * /storage/scripts/mon/mon_collect.sh >> /storage/scripts/mon/logs/cron.log 2>&1
0 3 * * * /storage/scripts/mon/mon_purge.sh >> /storage/scripts/mon/logs/cron.log 2>&1
```
Run: `crontab -l | grep mon_` / Expected: 두 줄. 2분 뒤 `SELECT COUNT(*) FROM mon.metrics` ≥ 2

- [ ] **Step 6: 사내 배포용 crypto policy** — 랩 rman(OEL7)에는 필요 없다. 사내 수집 호스트에서만 `sudo update-crypto-policies --set DEFAULT:SHA1`. 랩에서는 적용하지 않고, 최종 보고서의 "사내 배포 체크리스트"에 넣는다

---

### Task 9: 랩 시나리오 검증 (스펙 7절)

**Files:** 없음 (실행과 확인만. 결과를 최종 보고에 표로 정리)

cron이 도는 상태에서 orcl-19c-rman에 장애를 하나씩 재현하고 `logs/slack_outbox.log`와 `mon.alert_log`를 확인한다. 각 시나리오를 원복한 뒤 `[복구]` 메시지까지 확인한다.

- [ ] **Step 1: DB 다운** — `service mysql stop` → 2~3분 안에 `[CRITICAL] DB 인스턴스 다운` 1건 → `service mysql start` → `[복구]`
- [ ] **Step 2: 락 대기** — root 세션1 `LOCK TABLES montest.t1 WRITE; SELECT SLEEP(120);`, 세션2 `SELECT * FROM montest.t1` → `[WARNING]` 락 대기 1건. 메시지에 대기 세션 id와 Sleep 또는 running 후보 포함. `mon.lock_events`에 에피소드 1행
- [ ] **Step 3: 커넥션 포화** — `SET GLOBAL max_connections=10`, root 세션 8개 유지 → 80% WARNING. 10개를 다 채우면 monitor 접속이 1040 → `커넥션 포화(1040)` CRITICAL(DB 다운 알람 없음). 원복 `SET GLOBAL max_connections=151`
- [ ] **Step 4: 슬로우 쿼리** — `SET GLOBAL long_query_time=1`, 1분 안에 `SELECT SLEEP(2)` 12회 → WARNING. 원복 `long_query_time=10`
- [ ] **Step 5: CPU** — `nproc`만큼 `yes > /dev/null &`를 6분 유지 → 5회 연속 후 WARNING → kill → `[복구]`
- [ ] **Step 6: 메모리** — `MEM_PCT=1`(conf 임시 변경)로 5분 → WARNING → 원복 → `[복구]`
- [ ] **Step 7: 디스크** — `/`가 86%, 96%가 되도록 `fallocate` → WARNING 후 즉시 CRITICAL 격상 → 삭제 → `[복구]`
- [ ] **Step 8: ssh 오류** — conf `SSH_PASS=wrong` → 2회 후 `ssh 접속 오류` WARNING, 시스템 다운 알람 없음 → 원복
- [ ] **Step 9: 시스템 다운** — Manager에서 `sudo iptables -I OUTPUT -d 192.168.56.199 -j DROP` → 3회 후 `시스템 다운` CRITICAL 1건, DB 다운이나 ssh 알람 없음 → 규칙 삭제 → `[복구]`
- [ ] **Step 10: 결과 정리** — 시나리오별 기대값과 실제 결과, 소요 시간을 표로 보고. 사내 배포 체크리스트(crypto policy, monitor 계정 생성 SQL, 버전별 `--check`, `SLACK_WEBHOOK_URL` 입력) 포함
