# CLAUDE.md — MySQL 5.5 경량 모니터링 (mon)

이 디렉터리에서 작업을 이어가는 Claude Code를 위한 인수인계 문서다. 사용자용 사용법은 `README.md`에 있다.

## 1. 무엇이고 왜 만들었나

- 사내 MySQL 5.5 서버는 OS(CentOS 4.5 / 5.x / 6.9, 대부분 6.9)와 버전이 낮아 Prometheus 익스포터를 쓸 수 없다. **버전 업그레이드 전까지만 쓸 임시 도구**다.
- **에이전트 없는 pull 방식**이다. 중앙 수집 호스트 1대가 cron으로 1분마다 대상에 TCP·ssh·MySQL로 접속해 메트릭을 가져오고, 수집 호스트의 MySQL `mon` 스키마에 14일 보관하며, Slack으로 알린다.
- 메트릭은 DBA가 SQL로 직접 조회한다. 그래프나 대시보드는 비목표다(사용자 결정).
- 랩(개인 VirtualBox)에서 개발하고 검증했다. 랩 구성은 다음과 같다.
  - 수집 호스트: Manager 192.168.56.51 (Rocky 9, MySQL 8.4)
  - 대상: orcl-19c-rman 192.168.56.199 (OEL 7.9, MySQL 5.5.44)
- 사내 배포: region 4곳(북미·대만·태국·한국), **대만부터**. 사내 수집 호스트는 **CentOS 6.9 + MySQL 5.5**로 가정한다. 대만 DB 문자셋은 Big5.

## 2. 확정된 설계 결정 (사용자와 합의됨 — 바꾸려면 사용자에게 먼저 확인)

| 주제 | 결정 | 이유 |
|---|---|---|
| 구현 언어 | bash + mysql 클라이언트 + curl | 수집 호스트·대상에 추가 설치 금지. Python은 MySQL 드라이버가 필요해서 제외 |
| 저장 | 수집 호스트 MySQL의 wide 테이블(`metrics` 호스트·분당 1행) | DBA가 SQL로 조회 |
| 알람 판정 | 저장소가 아닌 `state/` 파일 | 저장소가 죽어도 알람은 나가야 함 |
| OS 생존 판정 | **ping 금지(사내 ICMP 차단)**. TCP 22/3306에서 open 또는 refused(RST)면 생존, timeout 또는 unreach(No route/Network unreachable)면 무응답 | 전원 OFF는 unreach로 나타남(랩에서 실제 확인) |
| 대상 DB 계정 | 대상마다 `monitor` 계정(PROCESS 권한만)을 `SET SESSION old_passwords=0`으로 새 해시로 생성 | **사내 계정은 old_passwords(16자리 해시)라 8.x 클라이언트로 접속 불가(ERROR 2059)**. ssh 경유 조회나 구 클라이언트 설치는 기각 |
| 엔진 | 대상은 **MyISAM**. 락 감지는 PROCESSLIST State `Waiting for table level lock` / `Waiting for table metadata lock` | InnoDB용 INNODB_LOCK_WAITS는 MyISAM 테이블 락을 못 잡음 |
| 대상 부하 | `SHOW GLOBAL STATUS/VARIABLES`, `SHOW FULL PROCESSLIST`만 사용. 테이블 SELECT와 information_schema.TABLES 금지 | MyISAM 테이블 락 유발 방지 |
| OS 메트릭 | ssh 1회로 `cat /proc/stat /proc/meminfo /proc/loadavg; df -P -l -x tmpfs -x devtmpfs -x iso9660`만 실행하고 계산은 수집 호스트에서 | 구 OS의 bash·awk 차이를 피함 |
| CentOS 4/5 | `hosts.os_version`이 4나 5인 호스트에만 ssh 구 알고리즘 옵션 추가(`SSH_LEGACY_OPTS=1`일 때만). Rocky 9 수집 호스트는 `update-crypto-policies --set DEFAULT:SHA1` | 최신 호스트의 보안 수준은 낮추지 않음 |
| 수집 호스트 호환 (2026-12-07) | 사내 수집 호스트는 **CentOS 6.9 + MySQL 5.5**로 가정. 클라이언트 기능은 `mon_load_conf`에서 자동 감지: `MYSQL_SSL_OPT`(`--ssl-mode=DISABLED`를 실제로 받는지), `SSH_LEGACY_OPTS`(`ssh -G`로 OpenSSH 8.5+ 여부). 저장소 문자셋 utf8mb4, 대상 접속 문자셋 utf8 고정 | 사용자 지시. 랩(Rocky 9/8.4)과 사내 양쪽에서 같은 코드로 동작 |
| 접속 오류 분류 | 1040 → 커넥션 포화 CRITICAL, 1045/1044/1130/2059 → 모니터링 계정 오류 WARNING, 나머지 → DB 다운 | monitor 계정은 SUPER가 없어서 포화 시 접속 불가. 포화를 DB 다운으로 오탐하지 않기 위함 |
| 락 재알림 (A안) | 락 걸린 db나 보유 추정 세션(SIG)이 바뀌면 즉시. 같은 SIG에 새 대기 세션만 늘면 `LOCK_REALERT_SEC`(600초) 간격 | 커넥션 풀이 매 분 세션을 쌓아 알람이 매 분 반복되는 것 방지 |
| Slack | 웹훅 URL이 비어 있으면 `logs/slack_outbox.log`에 기록. 실패하면 `state/slack_retry.tsv`로 재전송 | 사용자가 테스트할 때 URL을 직접 넣음 |
| 범위 | 사용자가 "너무 복잡한가?"를 물었지만 **현재 기능을 유지하기로 함**(lock_events, alert_log, 재전송 큐, 수집 주기 초과 알람 포함) | |

## 3. 코드 구조

```
mon_collect.sh   main: flock → slack_retry_flush → hosts 조회(실패 시 state/hosts.cache)
                 → 호스트별 collect_host → pending 알람 flush → repo/overrun 알람
                 collect_host: tcp_probe → (죽음) sys_down만 판정하고 return
                               → collect_os(ssh) → collect_db(mysql) → prev_save → 저장소 INSERT 1회
mon_purge.sh     4개 테이블에서 RETENTION_DAYS가 지난 행을 PURGE_BATCH 건씩 DELETE
lib/common.sh    mon_load_conf(+클라이언트 감지 mysql_ssl_opt/ssh_legacy_ok), now_epoch(MON_NOW 우선, 테스트용), fmt_ts, log, prev_save/prev_get
lib/remote.sh    tcp_probe/classify_tcp/os_alive, ssh_opts_for, ssh_collect, split_section
lib/os_parse.sh  cpu_pct, mem_stats, load_stats, disk_rows (순수 함수)
lib/db.sh        db_collect(전역 DB_OUT/DB_ERR), classify_mysql_error, status_get, counter_delta, per_min,
                 lock_wait_summary, lock_waits, lock_holder_candidates
lib/alert.sh     rule_key, json_escape, tsv_esc/unesc, slack_send/slack_retry_flush, notify,
                 alert_eval(일반 규칙 상태 머신), alert_lock(락 전용)
lib/store.sh     METRIC_COLS(32개, schema 순서와 같음), sql_val/sql_val_b, sql_metrics/sql_disk,
                 lock_episodes, sql_lock_events, sql_pending_alerts, repo_exec(rc 0/1/2), flush_pending_alerts
```

- `alert_eval HOST IP RULE LEVEL(OK|WARNING|CRITICAL) NEED TITLE DETAIL`: 상태 파일 `state/<host>.<rule_key>`에 `level consec last_notify`를 저장한다. 처음 발생 시 1회 알리고, `REMIND_SEC`마다 재알림, 복구 시 1회, 심각도가 바뀌면 즉시 알린다.
- `repo_exec` 반환값: 0 = 성공, 1 = 일부 문장 오류(나머지는 반영됨, `logs/repo_errors.log`), 2 = 접속 불가 또는 `REPO_TIMEOUT` 무응답 → `REPO_FAILED=1`.
- 스키마를 바꿀 때는 `schema.sql`(CREATE IF NOT EXISTS)과 기존 DB에 대한 ALTER를 **둘 다** 해야 한다. `metrics` 컬럼을 바꾸면 `METRIC_COLS`와 `tests/it_schema.sh`도 같이 고친다.

## 4. 작업 방식 (사용자가 수용한 방식)

- **TDD**로 작업한다. 테스트를 먼저 쓰고, 실패하는 걸 확인한 뒤 구현한다. 순수 bash assert 하네스(`tests/assert.sh`)를 쓰고 bats는 쓰지 않는다.
  - `bash tests/run_unit.sh`: 단위 테스트, 네트워크 불필요
  - `bash tests/it_*.sh`: 통합 테스트. 실제 대상 1대와 저장소의 `mon_test` 스키마가 필요하다. **사내에서는 `it_*.sh` 안의 랩 IP(192.168.56.199, .250)와 랩 계정을 사내 테스트 서버에 맞게 바꿔야 한다.**
- 랩은 보안 신경 쓰지 말라는 지시가 있었다. **사내는 다르다.** 비밀번호와 권한은 사용자에게 확인한다.
- 사용자는 한국어로, 짧게 소통한다.

## 5. 함정 (작업 중 실제로 겪은 것)

- `REPO_HOST=localhost`면 mysql이 유닉스 소켓을 써서 `REPO_PORT`가 무시된다. 저장소 장애를 흉내 낼 때는 `REPO_HOST=127.0.0.1 REPO_PORT=3399`로 한다.
- `mysql --force`는 문장 오류가 있어도 종료 코드가 0이다. 오류는 stderr의 `^ERROR`로 판정한다.
- `mysql -B` 출력은 이미 `\t \n \\`로 이스케이프되어 있다. 이 값은 `sql_val_b`(작은따옴표만 처리)로 넣고, `sql_val`로 넣으면 이중 이스케이프된다.
- cron은 C 로케일일 수 있어서 awk `substr`가 UTF-8을 바이트 단위로 자른다. 그래서 `lock_waits` 등에서 `LC_ALL=en_US.UTF-8`을 고정했다(`C.UTF-8`은 CentOS 6 glibc 2.12에 없음).
- **CentOS 6 호환 함정 (bash 4.1·MySQL 5.5.62로 실제 재현)**: ① `declare -g`는 bash 4.2+ ② 큰따옴표 안 `"${s//\'/\\\'}"`는 bash 4.1에서 역슬래시가 하나 더 남는다 → 대입문으로 치환 후 출력 ③ mysql 5.5.49+ 클라이언트는 `--ssl-mode`가 있지만 `REQUIRED`만 받는다(옵션 이름으로 감지하면 안 됨) ④ 5.5 클라이언트는 로케일로 문자셋을 정해서 cron(C 로케일)에서는 latin1 → `--default-character-set` 고정. `tests/test_compat.sh`가 ①②와 C.UTF-8을 점검한다.
- CentOS 6 환경 재현: bash 4.1은 ftp.gnu.org 소스 빌드, MySQL 5.5는 `mysql-5.5.62-linux-glibc2.12-x86_64.tar.gz`(Rocky 9에서 `ncurses-compat-libs` 필요)를 로컬 3355 포트로 띄워 `PATH`와 `LC_ALL=C`로 실행했다.
- bash `local a=$1 b="...$a..."`처럼 한 줄에 쓰면 `$a`가 비어 있다(모든 값을 먼저 확장한 뒤 할당). 선언을 두 줄로 나눈다.
- 호스트 루프는 fd 3으로 읽는다. 그렇지 않으면 ssh와 mysql이 stdin의 호스트 목록을 먹는다.
- `$(...)` 안에서 함수를 부르면 전역 변수가 사라진다. 그래서 `db_collect`와 `lock_detail`은 직접 호출해서 전역에 결과를 담는다.
- **랩 VM에서 vCPU 전체 부하(`yes` × nproc)나 대용량 `fallocate`를 쓰면 VM이 멈췄다(2회).** 알람 검증은 임계치를 낮춰서 한다. 사내 서버에는 부하 테스트를 절대 하지 않는다.
- 랩 rman VM의 `/proc/stat` CPU 집계가 들쭉날쭉했다(TSC firmware bug). CPU 사용률 정확도는 단위 테스트로 검증했다.

## 6. 현재 상태 (2026-12-07 기준)

- 계획 9개 Task 완료. 최종 코드 리뷰의 Critical·Important 항목(C1, C2, I1~I5) 모두 수정 완료, 테스트 전체 통과.
- 랩에서 검증한 시나리오: DB 다운, 락 대기(A안 포함), 커넥션 80%와 1040, 슬로우 쿼리, 디스크 격상, 메모리, CPU, ssh 오류, iptables 차단, **실제 전원 OFF**. 모두 알람과 복구 정상.
- 랩 Manager에서 cron 운영 중.
- 2026-12-07: CentOS 6.9 + MySQL 5.5 수집 호스트 호환 수정(5절 "CentOS 6 호환 함정"). bash 4.1 + mysql 5.5.62(클라이언트·저장소·대상) + C 로케일로 단위 테스트(bash 4.1/5.1 모두 155개 통과), it_schema/it_store/it_purge, mon_collect 전체(락 한글 알람 포함)를 검증했다. **실제 CentOS 6의 OpenSSH 5.3, curl(Slack TLS), sshpass는 검증하지 못했다.**
- 배포 대상 region은 북미·대만·태국·한국 4곳이고 **대만부터 적용**한다. 대만 DB는 Big5다. 2026-12-07에 Big5 서버(5.5.62)로 확인한 결과, 앱이 big5로 접속하면 PROCESSLIST Info가 utf8로 정상 변환되어 코드 수정이 필요 없었다. 앱이 latin1로 접속하면서 Big5 바이트를 보내면 쿼리 텍스트가 깨진다(UTF-8로는 유효해서 저장·Slack은 정상). 이 경우 utf8→latin1→big5로 복원할 수 있음을 확인했고, 필요하면 호스트별 옵션을 추가한다(미구현, 대만 서버 확인 후 결정).

### 사내 배포 체크리스트 (아직 안 함. 명령과 확인 기준은 README 9절)
1. 수집 호스트(CentOS 6.9 가정)에 bash, mysql 클라이언트(5.5 가능), curl, sshpass(EPEL) 설치 확인(README 2절). `mon` 스키마 생성(`schema.sql`)
2. `mon.conf` 수정: REPO_*, MON_DB_*, SSH_USER/SSH_PASS(사내 공통 계정, root 불필요), SLACK_WEBHOOK_URL
3. `sudo update-crypto-policies --set DEFAULT:SHA1` (CentOS 4/5 대상이 있고 수집 호스트가 Rocky 9일 때만. CentOS 6은 불필요)
4. 대상마다 monitor 계정 생성(README 3-1)
5. **OS 버전별(4.5, 5.x, 6.9)로 한 대씩 `./mon_collect.sh --check IP 3306 <OS>`**. CentOS 4/5 호환성은 랩에서 검증하지 못했다. 특히 RHEL9가 1024비트 RSA 호스트키를 거부할 수 있다
6. `mon.hosts` INSERT, cron 등록(README 2절)

### 미뤄둔 작은 문제 (사용자가 원하면 처리)
- 빈 상태 파일이나 손상된 상태 파일 → 심각도가 빈 복구 메시지. 상태 파일을 원자적으로 쓰지 않음(디스크 full 시 문제)
- 해제된 마운트나 비활성화한 호스트의 state가 그대로 남음. consec에 시간 기준 없음
- `Waiting for global read lock` / `Waiting for table flush` 미감지 (MyISAM 백업 시 흔함)
- ssh `StrictHostKeyChecking=no`, `sshpass -p`로 비밀번호가 ps에 노출(→ `sshpass -e`), `SSH_USER` 기본값 root
- ssh stderr를 버려서 ssh 오류 원인이 로그에 없음. 로그 로테이션 없음
- `lock_events.first_seen`이 대기 시작 추정 시각(ts − Time)이 아니라 감지 시각
- `cpu_pct` 0~100 클램프 없음(구 커널 iowait 역행)
- `hosts.hostname`/`host_ip` 형식 검증 없음
- 대상이 많아지면 순차 수집이 1분을 넘을 수 있음(병렬화는 범위 밖. "수집 주기 초과" 알람으로 감지만 함)

## 7. 관련 문서 (랩 원본 위치, 사내로 함께 복사 권장)

- 설계: `/storage/scripts/docs/superpowers/specs/2026-12-06-mysql55-monitor-design.md`
- 구현 계획: `/storage/scripts/docs/superpowers/plans/2026-12-06-mysql55-monitor.md`
- 진행 기록과 모든 판단(Ruling): `/storage/scripts/docs/superpowers/plans/2026-12-06-mysql55-monitor.progress.md`
