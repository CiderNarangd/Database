# MySQL 5.5 경량 모니터링 사용법

MySQL 5.5 서버(구버전 OS, MyISAM)를 대상으로 하는 **에이전트 없는 pull 방식 모니터링**이다.
중앙 수집 호스트가 1분마다 각 대상의 OS·DB 메트릭을 가져와 MySQL `mon` 스키마에 14일 보관하고, 장애가 나면 Slack으로 알린다.
설계 문서는 `../docs/superpowers/specs/2026-12-06-mysql55-monitor-design.md`에 있다.

## 1. 구성

| 파일 | 역할 |
|---|---|
| `mon_collect.sh` | 수집, 알람, 저장 (cron 매 1분). `--check`는 배포 전 접속 점검 |
| `mon_purge.sh` | 14일이 지난 데이터 삭제 (cron 매일 03:00) |
| `mon.conf` | 접속 정보, 임계치, Slack 웹훅 |
| `schema.sql` | `mon` 스키마 DDL |
| `lib/*.sh` | 기능별 함수 (remote, os_parse, db, alert, store, common) |
| `state/` | 알람 상태, 직전 수집값, 재전송 큐 (지우면 알람 상태가 초기화됨) |
| `logs/` | `mon_collect.log`, `alerts.log`, `slack_outbox.log`, `repo_errors.log`, `mon_purge.log`, `cron.log` |

대상 서버에는 아무것도 설치하지 않는다. 수집할 때 대상마다 TCP 22/3306 확인, ssh 1회(`cat /proc/*`, `df -P`), MySQL 접속 1회(`SHOW ...` 명령만)를 한다.

## 2. 설치 (새 수집 호스트)

수집 호스트에는 bash 4.1+, mysql 클라이언트(5.5 또는 8.x), curl, sshpass, flock이 필요하다.
수집 호스트가 **CentOS 6.9 + MySQL 5.5**여도 그대로 동작한다(bash 4.1, mysql 5.5.62 클라이언트·서버, C 로케일로 검증).
mysql 클라이언트 종류(`--ssl-mode` 지원 여부)와 ssh 버전은 실행할 때 자동으로 감지한다(5절 `MYSQL_SSL_OPT`, `SSH_LEGACY_OPTS`).

CentOS 6.9 수집 호스트에서 없는 패키지 설치 (CentOS 6은 EOL이라 yum 저장소를 vault.centos.org로 바꿔야 할 수 있음):
```bash
rpm -q curl util-linux-ng || yum install -y curl util-linux-ng   # flock은 util-linux-ng에 포함
rpm -q sshpass || { yum install -y epel-release && yum install -y sshpass; }   # sshpass는 EPEL
curl -sS -o /dev/null -w '%{http_code}\n' https://hooks.slack.com   # Slack은 TLS 1.2 필요. 응답 코드가 나오면 OK
```

```bash
# 1) 저장소 스키마
mysql -uroot -p -e "CREATE DATABASE IF NOT EXISTS mon"
mysql -uroot -p -D mon < schema.sql

# 2) mon.conf 수정: REPO_*, MON_DB_*, SSH_*, SLACK_WEBHOOK_URL

# 3) CentOS 4/5 대상이 있고 수집 호스트가 Rocky/RHEL 9일 때만: ssh 구 알고리즘 허용
#    (CentOS 6 수집 호스트는 구 알고리즘을 기본 지원하므로 불필요. 이 명령도 없음)
sudo update-crypto-policies --set DEFAULT:SHA1

# 4) cron 등록
crontab -e
* * * * * /storage/scripts/mon/mon_collect.sh >> /storage/scripts/mon/logs/cron.log 2>&1
0 3 * * * /storage/scripts/mon/mon_purge.sh  >> /storage/scripts/mon/logs/cron.log 2>&1
```

## 3. 대상 서버 추가

### 3-1. 대상 MySQL에 모니터링 계정 생성

사내 5.5 계정은 `old_passwords`(16자리 해시)를 쓰는데, 8.x 클라이언트로는 이런 계정에 접속할 수 없다(ERROR 2059).
모니터링 계정만 새 해시로 만든다(수집 호스트가 5.5 클라이언트면 2059는 없지만, PROCESS 권한만 주려고 계정은 똑같이 만든다). 세션 변수만 바꾸므로 서버 설정과 기존 계정에는 영향이 없다.

```sql
SET SESSION old_passwords=0;
GRANT PROCESS ON *.* TO 'monitor'@'<수집 호스트 IP>' IDENTIFIED BY '<mon.conf의 MON_DB_PASS>';
```

### 3-2. 접속 점검

```bash
./mon_collect.sh --check <IP> [PORT=3306] [OS_VERSION=6]
```
```
[OK] tcp 22 (open)
[OK] tcp 3306 (open)
[OK] ssh (root, os_version=7)
[OK] mysql (monitor)
[OK] PROCESS 권한
```
모두 `[OK]`면 exit 0이다. 저장하거나 알람을 보내지 않는다. 2059 오류가 나오면 3-1의 계정 생성 SQL을 안내한다.

### 3-3. 등록

```sql
INSERT INTO mon.hosts (hostname, host_ip, port, os_version) VALUES ('db-prod-01', '10.0.0.11', 3306, 6);
```
- `os_version`: `4`, `5`, `6`, `7`. 4와 5면 ssh 구 알고리즘 옵션을 자동으로 붙인다.
- 다음 수집 주기(1분 이내)부터 자동으로 포함된다.
- 수집 제외: `UPDATE mon.hosts SET enabled=0 WHERE hostname='...'`

## 4. 알람

| 알람 | 조건 (기본값) | 심각도 |
|---|---|---|
| 시스템 다운 | TCP 22와 3306이 모두 응답 없음 3회 연속 (ping은 쓰지 않음) | CRITICAL |
| DB 인스턴스 다운 | OS는 응답, 3306 접속 실패 2회 연속 | CRITICAL |
| 커넥션 포화(1040) | 모니터링 계정도 Too many connections | CRITICAL |
| 커넥션 사용률 | Threads_connected / max_connections ≥ 80%, 2회 연속 | WARNING |
| 락 대기 | table level / metadata lock 대기 ≥ 30초 | WARNING |
| 슬로우 쿼리 급증 | Slow_queries 증가량 ≥ 분당 10건 | WARNING |
| CPU / 메모리 사용률 | ≥ 90%, 5회 연속 | WARNING |
| 디스크 사용률 | 마운트별 ≥ 85% WARNING / ≥ 95% CRITICAL | |
| ssh 접속 오류 | OS는 응답하는데 ssh 수집만 2회 연속 실패 | WARNING |
| 모니터링 계정 접속 오류 | 1045 / 2059 / 1130 등 인증·권한 오류 | WARNING |
| 모니터링 저장소 장애 | 저장소 접속 불가 또는 15초 무응답 | CRITICAL |
| 수집 주기 초과 | 수집 1회 ≥ 55초 또는 이전 실행 때문에 건너뜀, 3회 연속 | WARNING |

알림 규칙:
- 처음 발생할 때 1회 알린다. 계속되면 60분마다 `(지속)` 재알림을 보내고, 정상이 되면 `[복구]`를 1회 보낸다.
- 심각도가 바뀌면(예: 디스크 WARNING → CRITICAL) 즉시 다시 알린다.
- 락 대기: 락 걸린 db나 보유 추정 세션이 바뀌면 즉시, 같은 락 뒤에 대기 세션만 늘면 최소 10분 간격으로 다시 알린다. 메시지에 대기 세션과 "보유 추정(실행 중)" / "보유 후보(Sleep)" 세션이 함께 나온다.
- 시스템 다운 중에는 DB 다운, ssh 오류 등 다른 알람을 보내지 않는다.
- 알람 판정은 `state/` 파일로 하므로 저장소가 죽어도 알람은 나간다.

Slack:
- `SLACK_WEBHOOK_URL`이 비어 있으면 `logs/slack_outbox.log`에 기록한다(테스트용).
- 전송에 실패하면 `state/slack_retry.tsv`에 쌓였다가 다음 실행에서 다시 보낸다.

## 5. 설정 (`mon.conf`)

모든 값은 같은 이름의 환경변수로 덮어쓸 수 있다. 예: `CPU_PCT=95 ./mon_collect.sh`

| 변수 | 기본값 | 설명 |
|---|---|---|
| `REPO_HOST/PORT/USER/PASS/DB` | localhost/3306/root/-/mon | 저장소. `localhost`는 유닉스 소켓을 쓰므로 PORT가 무시된다 |
| `MON_DB_USER/PASS` | monitor | 대상 MySQL 모니터링 계정 |
| `SSH_USER/SSH_PASS` | root/- | 대상 ssh 공통 계정. `SSH_PASS`가 비어 있으면 키 인증 |
| `SLACK_WEBHOOK_URL` | (빈 값) | Slack Incoming Webhook |
| `TCP_TIMEOUT` / `SSH_CONNECT_TIMEOUT` / `MYSQL_CONNECT_TIMEOUT` | 3 / 5 / 5 | 접속 타임아웃(초) |
| `REMOTE_TIMEOUT` / `REPO_TIMEOUT` | 20 / 15 | 대상 호출 / 저장소 호출 전체 제한(초) |
| `REMIND_SEC` | 3600 | 재알림 간격 |
| `PREV_MAX_AGE` | 180 | 직전 수집값 유효시간. 넘으면 증가량을 NULL로 둔다 |
| `SYS_DOWN_CONSEC` / `DB_DOWN_CONSEC` / `SSH_ERR_CONSEC` | 3 / 2 / 2 | 연속 횟수 |
| `LOCK_WAIT_SEC` / `LOCK_REALERT_SEC` | 30 / 600 | 락 대기 임계(초) / 새 대기 세션 재알림 최소 간격 |
| `CONN_PCT` / `CONN_CONSEC` | 80 / 2 | |
| `SLOW_PER_MIN` | 10 | |
| `CPU_PCT` / `CPU_CONSEC` / `MEM_PCT` / `MEM_CONSEC` | 90 / 5 / 90 / 5 | |
| `DISK_WARN_PCT` / `DISK_CRIT_PCT` | 85 / 95 | |
| `COLLECT_OVERRUN_SEC` / `COLLECT_OVERRUN_CONSEC` | 55 / 3 | |
| `RETENTION_DAYS` / `PURGE_BATCH` | 14 / 10000 | |
| `MYSQL_SSL_OPT` | 자동 감지 | mysql 클라이언트가 `--ssl-mode=DISABLED`를 받으면(5.7.11+) 그 값, 아니면(5.5) 빈 값 |
| `SSH_LEGACY_OPTS` | 자동 감지 | 1이면 CentOS 4/5 대상에 ssh 구 알고리즘 옵션을 붙임(OpenSSH 8.5+ 수집 호스트). CentOS 6 수집 호스트는 0 |

## 6. 메트릭 조회

```sql
USE mon;

-- 최근 상태 한눈에
SELECT h.hostname, m.ts, m.os_up, m.ssh_ok, m.db_up, m.cpu_used_pct, m.mem_used_pct,
       m.conn_usage_pct, m.threads_running, m.slow_queries_delta, m.lock_wait_sessions
FROM metrics m JOIN hosts h ON h.id = m.host_id
WHERE m.ts >= NOW() - INTERVAL 10 MINUTE ORDER BY h.hostname, m.ts;

-- 장애 시각 전후 10분
SELECT ts, threads_connected, threads_running, questions_delta, slow_queries_delta,
       table_locks_waited_delta, key_hit_pct, cpu_used_pct, load1
FROM metrics WHERE host_id = 1
  AND ts BETWEEN '2026-12-06 14:50' AND '2026-12-06 15:10' ORDER BY ts;

-- 디스크 최신값
SELECT h.hostname, d.mount, d.used_pct, d.used_mb, d.size_mb
FROM os_disk d JOIN hosts h ON h.id = d.host_id
WHERE d.ts = (SELECT MAX(ts) FROM os_disk WHERE host_id = d.host_id) ORDER BY d.used_pct DESC;

-- 락 대기 이력 (대기 1건 = 1행)
SELECT first_seen, last_seen, max_wait_sec, db, state, info, holder_guess
FROM lock_events WHERE host_id = 1 ORDER BY first_seen DESC LIMIT 20;

-- 알람 이력
SELECT ts, hostname, rule, severity, kind, message FROM alert_log ORDER BY ts DESC LIMIT 50;
```

- `metrics`의 `*_delta`는 직전 수집 이후 증가량이다. 첫 수집, MySQL 재시작, 수집 공백(180초 초과) 직후에는 NULL이다.
- DB가 다운된 회차에는 DB 컬럼이 NULL이고 `db_up=0`인 행이 남는다.

## 7. 운영 / 문제 해결

| 상황 | 확인할 곳 / 조치 |
|---|---|
| 수집이 도는지 | `tail logs/mon_collect.log` → 매 분 `run done hosts=N repo_failed=0 elapsed=Ns` |
| 알람 발송 내역 | `logs/alerts.log`, `mon.alert_log` |
| Slack이 안 옴 | `logs/mon_collect.log`의 `SLACK SEND FAILED`, `state/slack_retry.tsv` |
| 저장소 오류 | `logs/repo_errors.log` (rc=1은 문장 오류, rc=2는 접속 불가·무응답) |
| 특정 알람 상태 초기화 | `state/<host>.<rule_key>` 삭제. 예: `state/db-prod-01.disk_3a_2fu01` |
| 수집이 겹침 / 느림 | "수집 주기 초과" 알람, `run done ... elapsed` 확인. 대상은 순차로 수집한다 |
| ssh 접속 오류 | `./mon_collect.sh --check <IP> <PORT> <OS>`로 원인 확인 |

`state/` 파일 이름의 rule 부분은 `rule_key`로 인코딩된다. 영숫자는 그대로 두고 나머지 문자는 `_`+16진수로 바꾼다(`:` → `_3a`, `/` → `_2f`, `_` → `_5f`).

## 8. 테스트

```bash
bash tests/run_unit.sh          # 단위 테스트 (네트워크 불필요)
bash tests/it_collect.sh        # 통합 테스트 (랩 192.168.56.199 + 저장소 mon_test 스키마 필요)
```
통합 테스트(`tests/it_*.sh`)는 운영 `mon` 스키마 대신 `mon_test`를 쓴다.
`tests/test_compat.sh`는 CentOS 6(bash 4.1, glibc 2.12, MySQL 5.5)에서 깨지는 문법이 없는지 점검한다.
`tests/it_*.sh`에는 랩 IP(192.168.56.199, .250)와 랩 계정이 들어 있다. 사내에서 돌리려면 사내 테스트 서버로 바꿔야 한다.
특히 `it_db.sh`는 대상에 root로 접속해 MySQL 사용자를 만들고 지우므로 **운영 대상에서는 실행하지 않는다**. `run_unit.sh`는 `it_*.sh`를 실행하지 않는다.

## 9. 사내 첫 적용 절차 (대만 region부터)

대상 region은 북미·대만·태국·한국이고 대만부터 적용한다. 수집 호스트는 CentOS 6.9 + MySQL 5.5로 가정한다.
조회만 하는 단계부터 진행하고, 각 단계에서 이상이 있으면 멈춘다.

```bash
# 0) 랩에서 묶어 옮긴 뒤 원하는 위치에 푼다 (state/, logs/는 비어 있음)
tar xzf mon_*.tgz && cd mon

# 1) 단위 테스트 (서버 접속 없음) — 7개 파일 모두 fail=0
bash --version | head -1
bash tests/run_unit.sh

# 2) 패키지 — 없으면 2절의 yum 명령으로 설치. curl은 숫자 코드가 나오면 OK(TLS 1.2)
mysql --version; rpm -q curl sshpass util-linux-ng
curl -sS -o /dev/null -w '%{http_code}\n' https://hooks.slack.com

# 3) mon.conf 수정: REPO_*, MON_DB_PASS, SSH_USER/SSH_PASS. SLACK_WEBHOOK_URL은 아직 비워 둔다
#    저장소 스키마 생성 후 5개 테이블이 utf8mb4인지 확인
mysql -uroot -p -e "CREATE DATABASE IF NOT EXISTS mon"
mysql -uroot -p -D mon < schema.sql
mysql -uroot -p -e "SELECT table_name, table_collation FROM information_schema.tables WHERE table_schema='mon'"

# 4) 대상 1대: monitor 계정 생성(3-1) 후 점검 — [OK] 5줄, 2~3초 이내
time ./mon_collect.sh --check <대상IP> 3306 6

# 5) OS 버전별 1대씩 (CentOS 4/5 + OpenSSH 5.3 조합은 미검증 — 가장 불확실)
./mon_collect.sh --check <CentOS5 IP> 3306 5
./mon_collect.sh --check <CentOS4 IP> 3306 4
#    [NG] ssh면 원인 확인용:  ssh -v <계정>@<IP> exit 2>&1 | tail -20
```

```sql
-- 6) 1~2대만 등록
INSERT INTO mon.hosts (hostname, host_ip, port, os_version) VALUES ('<이름>', '<IP>', 3306, 6);
```

```bash
# 6) 수동 실행 2회 → run done ... repo_failed=0, repo_errors.log 없음
./mon_collect.sh; sleep 60; ./mon_collect.sh
tail logs/mon_collect.log; cat logs/repo_errors.log 2>/dev/null
#    mon.metrics: os_up/ssh_ok/db_up=1, 두 번째 행부터 cpu_used_pct·questions_delta 값 있음

# 7) 알람 확인 (부하 금지, 임계치만 낮춤) → outbox에 WARNING, 다음 실행에 [복구]. 한글이 깨지지 않는지 확인
CONN_PCT=0 CONN_CONSEC=1 ./mon_collect.sh; cat logs/slack_outbox.log
./mon_collect.sh

# 8) SLACK_WEBHOOK_URL 입력 후 7) 재실행해 Slack 수신 확인 → cron 등록(2절) → 나머지 대상은 4)와 hosts INSERT 반복
```

### 9-1. 대만 Big5 확인

숫자 메트릭은 문자셋과 무관하다. 락 알람의 쿼리 텍스트만 영향을 받는다. 대상 서버에서 확인한다.

```sql
SHOW VARIABLES LIKE 'character_set%';
SHOW FULL PROCESSLIST;   -- 평소 쓰는 툴에서 쿼리 안의 중국어가 정상으로 보이는지
```

| 앱 접속 방식 | 결과 |
|---|---|
| Big5로 접속 선언(`SET NAMES big5`, JDBC `characterEncoding=Big5` 등) | MySQL이 UTF-8로 변환해 줘서 Slack·`lock_events`에 중국어가 정상 표시된다. 할 일 없음 |
| latin1(기본값)로 접속하면서 Big5 바이트를 보냄 | 쿼리 텍스트가 `¥xÆW´ú¸Õ`처럼 깨진다. 수집·저장·Slack 전송은 정상. 복원 옵션이 필요하면 요청(미구현) |

태국(TIS-620)과 한국(EUC-KR)도 같은 방식이다.

