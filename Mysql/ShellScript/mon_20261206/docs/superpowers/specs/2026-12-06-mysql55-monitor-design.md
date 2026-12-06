# MySQL 5.5 경량 모니터링 설계

작성일: 2026-12-06

## 1. 의도 (왜 만드는가)

사내 MySQL 5.5 서버들은 버전과 OS가 낮아 Prometheus 익스포터 계열을 쓸 수 없다.
버전 업그레이드 전까지 임시로 쓸 **에이전트 없는(pull 방식) 경량 모니터링**을 만든다.
중앙 수집 호스트 한 대가 각 5.5 서버에서 메트릭을 가져와 저장하고, 이상이 생기면 사내 Slack으로 알린다.

## 2. 목표 / 비목표 / 반목표

**목표**
- 다음 상황을 Slack으로 알린다: ① 시스템(OS) 다운 ② DB 인스턴스 다운 ③ N초 이상 락 대기 ④ 커넥션 포화 ⑤ 슬로우 쿼리 급증 ⑥ CPU / 메모리 / 디스크 사용률 과다
- MySQL 메트릭과 OS 메트릭(CPU, 메모리, 디스크)을 2주 동안 보관하고, DBA가 SQL로 직접 조회할 수 있게 한다.
- 대상 서버에 아무것도 설치하지 않는다. OS 메트릭은 ssh로 접속해 읽는다.

**비목표**
- 그래프나 대시보드 UI (필요 없음, 사용자 결정)
- 네트워크 트래픽, 프로세스별 사용량 같은 상세 OS 메트릭
- 복제 모니터링 (이번 범위의 알람 항목에 없음)
- 5.5 이외 버전 지원

**반목표 (기술적으로 동작해도 실패로 보는 경우)**
- 같은 장애 알람이 매 분 반복되는 것
- 저장소 DB가 죽으면 알람도 같이 멈추는 것
- 모니터링 쿼리가 대상 서버에 부하를 주거나 락을 유발하는 것. 대상이 MyISAM(테이블 락)이므로 `information_schema.TABLES` 스캔이나 테이블 SELECT는 금지하고, `SHOW` 계열 명령만 사용한다.

## 3. 제약

- 대상: MySQL 5.5, **MyISAM 엔진 사용**
- 대상 OS: **CentOS 6.9가 대부분이고, CentOS 4.5와 5.x도 있다**(랩에서는 OEL 7.9). 자세한 내용은 6.8절.
- 대상 ssh: **사내 공통 계정**이 있다. `mon.conf`의 `SSH_USER`/`SSH_PASS`를 쓰고, `SSH_PASS`가 비어 있으면 키 인증을 쓴다. 랩은 root/`oracle`.
- 중앙 수집 호스트: **Manager (192.168.56.51)**, Rocky 9, mysql 8.4 클라이언트(`/usr/local/mysql/bin/mysql`)와 curl 사용 가능
- 저장소: **Manager 로컬 MySQL 8.4** (root / `oracle`), 신규 스키마 `mon`
- 추가 패키지 설치 없이 bash, mysql 클라이언트, curl만 사용한다.
- 랩 테스트 대상: orcl-19c-rman (192.168.56.199), MySQL 5.5.44, MyISAM 테스트 테이블과 `monitor` 계정은 구현할 때 생성한다(관리 작업에는 root / `oralce` 사용)

## 4. 검토한 방식

| 방식 | 장점 | 단점 | 결론 |
|---|---|---|---|
| **A. bash 수집 + MySQL 테이블 저장** | DBA가 SQL로 바로 조회 가능 | 저장소가 죽으면 그동안 기록 누락 | **선택** |
| B. bash 수집 + CSV 파일 저장 | 의존성이 없어 가장 튼튼함 | grep/awk로 조회해야 해서 불편 | 미선택 |
| C. Python | 코드 구조화가 쉬움 | MySQL 드라이버(pymysql)를 설치해야 함 | 제외 |

A를 고른 이유: 메트릭을 사람이 직접 들어가서 조회할 예정이고, 조회하는 사람이 DBA이므로 SQL이 가장 빠르다.
A의 약점(저장소 장애 시 알람 중단)은 알람 판정과 알람 상태를 저장소와 분리해 막는다(6.4절).

## 5. 구성

```
[Manager 192.168.56.51]
  cron 매 1분 ─► mon_collect.sh ──(mysql client, 3306)──► 각 5.5 대상
                     ├──(ssh 1회: /proc/stat, /proc/meminfo, df -P)──► 각 5.5 대상
                     │  TCP 22/3306 응답으로 OS 생존 판정 (사내 ping 차단)
                     ├─► 알람 판정 (로컬 state 파일) ──► Slack Webhook (curl)
                     └─► INSERT ──► 로컬 MySQL 8.4 `mon` 스키마
  cron 매일 03:00 ─► mon_purge.sh (14일 초과 데이터 삭제)
```

파일 배치: `/storage/scripts/mon/`
- `mon.conf`: 저장소 접속 정보, 대상 DB 계정, Slack Webhook URL, 임계치
- `mon_collect.sh`, `mon_purge.sh`
- `schema.sql`
- `state/`: 알람 상태 파일, 직전 카운터 값
- `logs/`

## 6. 상세

### 6.1 대상 관리

`mon.hosts` 테이블(hostname, host_ip, port, os_version, enabled)에서 관리한다. os_version(`4`/`5`/`6`/`7`)은 ssh 호환 옵션을 고르는 데 쓴다(6.8절). 신규 서버는 INSERT만 하면 다음 주기부터 수집 대상에 포함된다.
한 대상의 수집 실패나 지연이 다른 대상에 영향을 주지 않도록 모든 접속에 timeout을 둔다(MySQL `--connect-timeout=5`, ssh `ConnectTimeout=5`, TCP 포트 확인 3초).

**OS 생존 판정 (ping 미사용)**: 사내망은 ICMP(ping)가 막혀 있어서 TCP 포트 응답으로 판정한다. `timeout 3 bash -c '</dev/tcp/<ip>/<port>'`로 22번과 3306번을 확인한다.
- 포트가 열려 있거나 **연결 거부(RST)** 가 오면 → OS는 살아 있다. 커널이 응답했다는 뜻이기 때문이다.
- 22번과 3306번이 **모두 timeout**이면 → 그 회차는 OS 응답 없음.

### 6.2 수집 항목 (1분 주기)

조회 명령: `SHOW GLOBAL STATUS`, `SHOW GLOBAL VARIABLES`(필요한 것만), `SHOW FULL PROCESSLIST`. PROCESSLIST를 보려면 PROCESS 권한이 필요하다.

`mon.metrics`는 호스트·시각당 1행인 **넓은 테이블(wide)** 로 만든다. 직접 조회할 때 편하도록 컬럼으로 펼친다.

| 컬럼 | 출처 / 계산 |
|---|---|
| ts, host_id | 수집 시각 |
| os_up, ssh_ok, db_up | TCP 22/3306 응답 여부, ssh 수집 성공 여부, 3306 MySQL 접속 결과 (0/1) |
| uptime | Uptime |
| threads_connected, threads_running | 상태값 |
| max_connections, conn_usage_pct | 변수값, threads_connected / max_connections × 100 |
| max_used_connections, aborted_connects | 누적값 |
| questions, slow_queries, table_locks_waited, table_locks_immediate, key_reads, key_read_requests, created_tmp_disk_tables | **원본 누적 카운터** 저장 |
| *_delta (questions, slow_queries, table_locks_waited, key_reads, key_read_requests) | 직전 수집값과의 차이. Uptime이 줄었으면(재시작) NULL |
| key_hit_pct | 1 − key_reads_delta / key_read_requests_delta |
| lock_wait_sessions, lock_wait_max_sec | PROCESSLIST 기준 락 대기 세션 수와 최대 대기 시간 |

`db_up=0`이면 DB 관련 컬럼은 NULL로 두고 1행을 남긴다. 장애 시점이 조회 결과에 보여야 하기 때문이다.

**OS 메트릭** (같은 `mon.metrics` 행에 추가)

ssh 접속은 수집 주기당 대상마다 1회만 한다. 대상에서는 `cat /proc/stat; cat /proc/meminfo; cat /proc/loadavg; df -P`만 실행하고, 계산은 모두 Manager에서 한다.

| 컬럼 | 계산 |
|---|---|
| cpu_used_pct, cpu_iowait_pct | `/proc/stat` cpu 행을 직전 값(state 파일)과 비교한 증가량. 즉 직전 수집 이후 1분 평균 |
| load1, load5 | `/proc/loadavg` |
| mem_total_mb, mem_used_pct | `MemAvailable`이 있으면 사용하고, 없으면(CentOS 4/5/구 6) `MemFree + Buffers + Cached`로 계산 |
| swap_used_mb | `SwapTotal − SwapFree` |

**디스크**: 마운트가 여러 개라서 별도 테이블 `mon.os_disk`(ts, host_id, mount, size_mb, used_mb, used_pct)에 둔다. `df -P` 결과에서 tmpfs, devtmpfs, iso9660 같은 가상 파일시스템은 뺀다. 보관 기간은 같은 14일이다.

### 6.3 락 감지 (MyISAM 기준)

- InnoDB용 `INNODB_LOCK_WAITS`는 사용하지 않는다. MyISAM 테이블 락은 거기에 나타나지 않는다.
- `SHOW FULL PROCESSLIST`에서 State가 `Waiting for table level lock` 또는 `Waiting for table metadata lock`이고 Time ≥ N초인 세션을 락 대기로 판정한다.
- 알람과 `mon.lock_events`에 남기는 내용:
  - 대기 세션: id, user, db, time, state, info(앞 300자)
  - **"락 보유 추정 세션"** (MyISAM에서는 정확한 보유자를 알 수 없어서 추정으로 표시) *(빌더 판단)*:
    - 같은 db에서 락 대기가 아닌 실행 중 쿼리 중 Time이 가장 긴 것 1개
    - 같은 db에서 Sleep 상태이면서 Time이 대기 시간 이상인 세션 최대 3개. `LOCK TABLES`를 건 채로 유휴 상태인 세션이 이렇게 보이기 때문이다. 커넥션 풀 세션이 섞일 수 있어서 "Sleep 후보"로 따로 표시한다.
- `mon.lock_events`는 **대기 1건(에피소드)당 1행**만 남긴다. 키는 (host, processlist id, 대기 시작 추정 시각)이고 first_seen, last_seen, max_wait_sec을 갱신한다. 매분 중복 INSERT하지 않는다. *(빌더 판단)*
- 알람 상태는 호스트 단위(`state/<host>.lock`)로 관리한다. **락이 걸린 db나 보유 추정(실행 중) 세션이 바뀌면 즉시 다시 알린다. 같은 락 뒤에 새 대기 세션만 늘어나는 경우는 최소 `LOCK_REALERT_SEC`(기본 600초) 간격으로만 다시 알린다.** 커넥션 풀이 매 분 새 세션을 쌓아 알람이 매 분 반복되는 것을 막기 위해서다. *(2026-12-06 사용자 결정: A안)*

### 6.4 알람 규칙

임계치는 모두 `mon.conf`에서 바꿀 수 있다. 아래는 기본값이다.

| 알람 | 조건 (기본값) | 심각도 |
|---|---|---|
| 시스템 다운 | TCP 22와 3306이 모두 timeout인 상태가 **연속 3회** | CRITICAL |
| DB 인스턴스 다운 | OS는 정상, 3306 접속이 **연속 2회** 실패 | CRITICAL |
| 락 대기 | 락 대기 Time ≥ **30초** | WARNING |
| 커넥션 포화 | conn_usage_pct ≥ **80%** (연속 2회) | WARNING |
| 슬로우 쿼리 급증 | slow_queries_delta ≥ **10건/분** | WARNING |
| CPU 과다 | cpu_used_pct ≥ **90%** 가 **5회 연속** | WARNING |
| 메모리 과다 | mem_used_pct ≥ **90%** 가 **5회 연속** | WARNING |
| 디스크 사용률 | 마운트별 used_pct ≥ **85%** WARNING / ≥ **95%** CRITICAL | 마운트 단위로 상태 관리 |
| ssh 접속 오류 | OS는 응답하는데 ssh 수집만 실패(sshd 중지, 인증·알고리즘 문제) | WARNING. 시스템 다운으로 보지 않는다 |

시스템 다운 상태에서는 DB 다운 알람을 따로 보내지 않는다.

**3306 접속 실패 분류** *(빌더 판단)*: mysql 클라이언트 오류 코드에 따라 나눈다.

| 오류 | 판정 |
|---|---|
| 2003 / 2013 / timeout (접속 거부·응답 없음) | DB 인스턴스 다운 |
| 1040 Too many connections | **커넥션 포화 CRITICAL** (DB 다운 아님) |
| 1045 등 인증·권한 오류 | "모니터링 계정 접속 오류" WARNING (DB 다운 아님) |

사내 `monitor` 계정은 SUPER가 없어서 포화 시 예비 커넥션을 쓰지 못한다. 그래서 1040을 포화로 분류하는 것이 운영에서 필수다.

**알람 상태 관리**
- 상태는 `state/<host>.<rule>` 파일에 기록한다. 저장소 DB와 분리되어 있으므로 저장소가 죽어도 알람은 동작한다.
- 처음 발생할 때 1회 보낸다. 장애가 계속되면 **60분마다 재알림**하고, 정상으로 돌아오면 **복구** 메시지를 1회 보낸다.
- 알람 이력은 `mon.alert_log`에도 남긴다. 저장소 장애 시에는 생략하고 로그 파일에만 남긴다.

**Slack 연동**: `mon.conf`의 `SLACK_WEBHOOK_URL` 변수에 URL을 넣는다. 사용자가 테스트할 때 직접 넣을 예정이므로 처음에는 빈 값으로 둔다.
값이 비어 있으면 Slack을 호출하지 않고 같은 메시지를 `logs/slack_outbox.log`에 기록한다. URL이 없어도 랩 검증을 할 수 있게 하기 위해서다. Manager에서 `hooks.slack.com`으로 프록시 없이 접속되는 것은 확인했다.

**Slack 메시지 예**
```
:red_circle: [CRITICAL] DB 인스턴스 다운 - orcl-19c-rman (192.168.56.199)
3306 접속 실패 2회 연속 | 2026-12-06 15:42:01
```

**저장소 장애**: INSERT가 실패하면 로그를 남기고 Slack에 "모니터링 저장소 장애"를 보낸다(이것도 위 상태 관리 규칙을 따른다). 수집과 알람은 계속한다.

### 6.5 보관 기간

`mon_purge.sh`가 매일 03:00에 `metrics`, `lock_events`, `alert_log`에서 ts가 14일을 넘은 행을 **1만 건씩 나눠서** DELETE한다.
규모: 1분 주기 기준 호스트당 2주에 약 2만 행이다. 넓은 테이블이라 부담이 없다.

### 6.6 실행과 운영

- 수집이 1분 안에 끝나지 않아도 다음 실행과 겹치지 않도록 `flock`으로 중복 실행을 막는다.
- 대상은 순차로 수집한다. 대상이 많아져 1분을 넘기면 병렬화를 검토한다(현재 범위 밖).
- 실행 로그는 `logs/mon_collect.log`에 남긴다.

### 6.7 계정

- **대상 DB**: 사내와 랩 모두 전용 계정 `monitor`(PROCESS 권한만, 새 해시, 접속 호스트는 Manager IP로 제한)를 쓴다. 랩에서도 사내와 같은 조건으로 검증하기 위해 orcl-19c-rman에 똑같이 만든다. 비밀번호는 `mon.conf`의 `MON_DB_USER`/`MON_DB_PASS`로 지정한다.
- **저장소**: 랩에서는 root/`oracle`. 사내에서는 `mon` 스키마 쓰기 전용 계정을 권장한다.
- ssh: 사내 공통 OS 계정을 쓴다. 읽기만 하므로 root가 아니어도 된다.

### 6.8 구버전 OS 호환 (CentOS 4.5 / 5.x / 6.9)

수집 호스트는 Rocky 9(OpenSSH 9.9, OpenSSL 3, crypto policy `DEFAULT`)이고 대상은 매우 오래된 OS다. 그래서 다음을 지킨다.

- **ssh 알고리즘**
  - CentOS 4/5의 sshd(OpenSSH 3.9~4.3)는 `diffie-hellman-group1-sha1`, `group14-sha1`, `ssh-rsa`(SHA1), `aes128-cbc`/`3des-cbc`만 지원한다.
  - 수집 호스트의 crypto policy를 `DEFAULT:SHA1`로 완화한다(`update-crypto-policies --set DEFAULT:SHA1`).
  - `mon.hosts.os_version` 값이 `4` 또는 `5`인 호스트에만 예전 알고리즘 허용 옵션(`KexAlgorithms`, `HostKeyAlgorithms`, `PubkeyAcceptedAlgorithms`, `Ciphers`에 `+` 추가)을 붙인다. 최신 호스트의 보안 수준은 낮추지 않는다.
- **원격 명령**: 대상에서는 `cat`과 `df -P`만 실행한다. bash 문법이나 awk 버전 차이에 의존하지 않기 위해서다.
- **`/proc` 형식 차이**: `/proc/stat`의 cpu 행 컬럼 수가 커널마다 다르다(2.6.9는 steal/guest가 없다). 있는 컬럼만 합산한다. `MemAvailable`이 없으면 대체 계산을 쓴다(6.2절).
- **MySQL 접속**
  - 8.4 클라이언트로 5.5.44에 접속되는 것은 확인했다.
  - 구 빌드와는 SSL 협상 문제가 생길 수 있으니 `--ssl-mode=DISABLED`로 고정한다.
  - **사내 계정은 `old_passwords`(16자리 해시)를 쓴다.** 8.4 클라이언트로는 이런 계정에 접속할 수 없다. 랩에서 재현했다: `ERROR 2059 ... 'mysql_old_password' cannot be loaded`.
  - **결정**: 대상마다 모니터링 전용 계정 하나만 **새 해시(41자리)** 로 만든다. 세션 변수만 바꾸므로 서버 설정과 기존 애플리케이션 계정에는 영향이 없다. 랩에서 이 방식으로 만든 계정은 접속되는 것을 확인했다.
    ```sql
    SET SESSION old_passwords=0;
    GRANT PROCESS ON *.* TO 'monitor'@'<Manager IP>' IDENTIFIED BY '<pw>';
    ```
  - 검토 후 제외한 방식:
    - ssh로 들어가 대상의 5.5 클라이언트로 조회 → DB 감시가 ssh에 묶이고, 비밀번호가 대상 서버 프로세스 목록에 노출된다.
    - Manager에 5.6 클라이언트 설치 → Rocky 9에 예전 라이브러리를 넣어야 하고, 5.6도 지원 종료 버전이다.
  - `--check` 모드에서 오류 2059가 나오면 "old_passwords 계정입니다. monitor 계정을 새 해시로 생성하세요"라고 안내한다.
- **사전 점검 모드**: `mon_collect.sh --check <host>`는 TCP 22/3306, ssh, MySQL 접속, 권한을 단계별로 확인하고 결과만 출력한다. 저장하거나 알람을 보내지 않는다.
- **검증 한계**: 랩에는 OEL 7.9만 있어서 CentOS 4/5 호환성은 랩에서 검증할 수 없다. 사내에 배포하기 전에 OS 버전별로 한 대씩 `--check`로 확인한다.

### 6.x 수집 호스트 호환 (2026-12-07 추가)

- 사내 수집 호스트는 CentOS 6.9 + MySQL 5.5다(사용자 확인). 같은 코드가 랩(Rocky 9, 8.4)과 사내에서 모두 동작해야 한다.
- 클라이언트 차이는 설정 로드 시 자동 감지한다: `MYSQL_SSL_OPT`(`--ssl-mode=DISABLED`를 받는 클라이언트인지), `SSH_LEGACY_OPTS`(OpenSSH 8.5+인지). 둘 다 `mon.conf`·환경변수로 덮어쓸 수 있다.
- 문자셋: 저장소 접속 utf8mb4, 대상 접속 utf8로 고정한다(5.5 클라이언트는 로케일을 따르므로 cron에서 latin1이 됨). 스키마는 `DEFAULT CHARSET=utf8mb4`.
- 5.5 클라이언트는 old_passwords 계정에도 접속되지만, PROCESS 권한만 가진 `monitor` 계정은 그대로 쓴다.
- 대만(Big5) 대상: 앱이 big5로 접속하면 PROCESSLIST Info가 utf8로 변환되어 문제없다. latin1로 접속해 Big5 바이트를 보내는 앱은 쿼리 텍스트가 깨진다(수집에는 영향 없음, 복원 옵션은 보류).

## 7. 랩 검증 시나리오

| 알람 | 재현 방법 (orcl-19c-rman) |
|---|---|
| DB 다운 | `service mysql stop` |
| 시스템 다운 | VM 정지, 또는 Manager에서 해당 IP를 iptables로 차단 |
| 락 대기 | MyISAM 테스트 테이블에서 세션1 `LOCK TABLES t WRITE`, 세션2 `SELECT * FROM t` → 30초 대기 |
| 커넥션 포화 | `SET GLOBAL max_connections=10` 후 세션 9개 유지 |
| 슬로우 쿼리 | `SET GLOBAL long_query_time=1` 후 `SELECT SLEEP(2)` 10회 이상 (slow_query_log가 OFF여도 Slow_queries 카운터는 증가한다) |
| CPU 과다 | `yes > /dev/null`을 CPU 코어 수만큼 띄우고 5분 이상 유지 |
| 메모리 과다 | 임계치를 일시적으로 낮추거나(`mon.conf`) 큰 메모리를 점유하는 프로세스를 실행 |
| 디스크 | `fallocate`로 대용량 파일을 만들어 85%와 95%를 넘긴 뒤 삭제해서 복구 알람 확인 |
| ssh 오류 | `mon.conf`의 `SSH_PASS`를 틀린 값으로 바꿈 → 시스템 다운이 아니라 ssh 접속 오류가 떠야 함 |

## 8. 빌더에게 맡기는 것

- 스크립트 내부 구조, 함수 분리, 로그 형식
- `mon` 스키마의 인덱스 설계 (조회 패턴은 host + ts 범위)
- Slack 메시지의 세부 문구
