# SDD ledger — plan: /storage/scripts/docs/superpowers/plans/2026-12-06-mysql55-monitor.md

Setup: Ruling: no git repo → no worktree/BASE/commits; ledger kept here, task-start/task-done scripts not usable — test commands run manually and recorded per task — cost if wrong: no rollback point (lab only)

Pre-flight:
- T2/T4/T5/T6/T8 ← T1 (conf vars, common.sh, schema): consistent
- T6 ← T1 METRIC_COLS: same list, OK
- T6 ← T5 pending_alerts.tsv: CONFLICT — notify message has 2 lines (newline) but TSV is line-based. Ruling: escape `\`→`\\`, newline→`\n`, tab→`\t` in message field when writing pending_alerts.tsv/alerts.log; sql_pending_alerts unescapes — keeps one row per alert — cost if wrong: messages stored with literal \n
- T7 ← T4 status_get: CONFLICT — SHOW VARIABLES returns `max_connections` (lowercase) while fixture/plan use `Max_connections`. Ruling: status_get matches name case-insensitively — cost if wrong: none (MySQL names are case-insensitive)
- T7 ← T2/T3/T5/T6: consistent
Task 1: complete (tests: run_unit.sh + it_schema.sh → test_common.sh: pass=6 fail=0 it_schema.sh: pass=4 fail=0; lab monitor account/montest.t1/hosts row created)
Task 2: complete (tests: test_remote.sh pass=10 fail=0, it_remote.sh pass=6 fail=0)
Task 3: complete (tests: run_unit.sh → common 6/0, os_parse 9/0, remote 10/0)
Task 4: Ruling: db_collect sets globals DB_OUT/DB_ERR instead of printing to stdout — DB_ERR set inside $(...) would be lost — cost if wrong: none (T7 calls it directly)
Task 4: complete (tests: test_db.sh pass=20 fail=0, it_db.sh pass=9 fail=0)
Task 5: Ruling: notify signature gains RULE arg → notify KIND SEVERITY HOST IP RULE TITLE DETAIL — pending_alerts needs the rule name and plan's signature lacked it — cost if wrong: none (internal)
Task 5: Ruling: alert_lock state keeps the union of notified ids until recovery — a re-used processlist id during the same episode won't re-alert — cost if wrong: one missed re-alert in a rare case
Task 5: complete (tests: run_unit.sh → alert 22/0, common 6/0, db 20/0, os_parse 9/0, remote 10/0)
Task 6: Ruling: added sql_val_b for already MySQL-escaped text (-B processlist output, pending_alerts message) — sql_val would double-escape and store literal \t/\n; also drops a dangling backslash left by 300-char truncation — cost if wrong: odd chars in stored info
Task 6: Ruling: plan test expected METRIC_COLS=35 but the list has 32 (35 included id/ts/host_id) — fixed test to 32 — cost if wrong: none
Task 6: note: REPO_HOST=localhost uses the unix socket and ignores REPO_PORT; repo-down tests use REPO_HOST=127.0.0.1 REPO_PORT=3399
Task 6: complete (tests: test_store.sh pass=17 fail=0, it_store.sh pass=8 fail=0)
Task 7: Ruling: --check verifies PROCESS via SHOW GRANTS instead of "other sessions visible in processlist" — an idle server with no other sessions would false-NG — cost if wrong: role-based grants not detected (5.5 has no roles)
Task 7: Ruling: host loop reads fd 3 and ssh gets </dev/null — ssh would otherwise swallow the host list on stdin — cost if wrong: none
Task 7: Ruling: lock path (alert_lock/lock_events) is exercised in Task 9 scenario, not it_collect — reproducing a 30s MyISAM lock inside it_collect would make it slow — cost if wrong: lock bugs found one task later
Task 7: complete (tests: it_collect.sh pass=23 fail=0; run_unit.sh all fail=0)
Task 8: complete (tests: it_purge.sh pass=6 fail=0; cron installed (backup of previous crontab in scratchpad crontab.bak); mon.metrics rows 2 after 2 min, run2 cpu/delta non-NULL). Step 6 crypto policy: deferred to company checklist (lab rman OEL7 doesn't need it)
Task 9: in progress — PASS: DB down (95s, recover 61s), lock wait (45s, holder=running SELECT SLEEP correctly guessed, 1 episode row max_wait 47→107, recover), conn usage 90% WARNING → 1040 CRITICAL escalation (no db_down), recover, slow queries +11 WARNING + recover
Task 9: BLOCKED at CPU/MEM/disk step — started 8x `yes` (nproc=8) + fallocate 44G (/ at 88%) on rman; since 22:20 rman sshd stops sending banner (MySQL still answers in 17ms). Monitor behaved as designed: os_up=1, ssh_ok=0 → "ssh 접속 오류" WARNING, no 시스템 다운. Need console on rman: `pkill -x yes; rm -f /root/mon_fill1`. MEM_PCT reverted to 90.
Task 9: retry after reboot (22:35) with `nice -n 19 yes` x8 + fallocate 87% → rman unresponsive again within 1 min (ssh banner timeout AND mysql handshake 2013/110). Monitor: ssh_err WARNING, db_down CRITICAL (expected given handshake timeouts), no false 시스템 다운 since TCP still answers. Root cause likely VM vCPU starvation on host (nice doesn't help across VM). Ruling for retry: do not saturate all vCPUs — run disk scenario alone first, then CPU with 2x yes and temporarily lowered CPU_PCT — cost if wrong: CPU path verified with lowered threshold, not true 90%
Task 9: Ruling: disk scenario verified by lowering DISK_WARN/CRIT to 30/40 then 35 instead of fallocate — fallocate+CPU load hung rman twice — cost if wrong: df at real 85%+ not exercised (parser unit-tested)
Task 9: Ruling: CPU alert path verified with CPU_PCT=0 — rman guest /proc/stat tick accounting is erratic (total ticks/10s varied 5.8k–14.3k on 8 vCPU, "[Firmware Bug]: TSC doesn't count with P0 frequency") so real load reads low; cpu_pct math verified by hand (29.6%) and unit tests — cost if wrong: real-host CPU% accuracy relies on unit tests
Task 9: complete — all 9 scenarios PASS: DB down(95s)/recover, lock(45s, holder guessed, 1 episode)/recover, conn 90% WARN→1040 CRIT (no db_down)/recover, slow +11/recover, disk WARN→CRIT escalation/recover (/boot untouched), mem WARN(5 consec)/recover, CPU WARN(5 consec)/recover, ssh_err (observed during hang, no false sys_down)/recover, system down via iptables 172s (no db_down/ssh_err)/recover. Config restored to defaults.
Final review: opus reviewer → With fixes (C2, I5 + minors)
Final: fixed C1 (No route to host/Network unreachable treated as alive → power-off host never "시스템 다운") — test_remote classify_tcp/os_alive unreach RED→GREEN, it_remote absent-host 2nd probe; suite all green
Final: fixed C2 (hung repo blocks collector forever, flock held, all alerts stop) — repo_exec wrapped in timeout REPO_TIMEOUT=15 → rc 2; it_store "hung repo rc=2 within timeout" RED→GREEN; plus collect_overrun alert (skip or run ≥55s, 3 consecutive) it_collect RED→GREEN
Final: fixed I1 (one bad SQL drops rest of batch + false 저장소 장애 + alert_log duplicates) — repo_exec --force, rc 1 statement error vs rc 2 unreachable, flush empties file unless rc 2, alert_log.rule widened to VARCHAR(255) (ALTER applied to mon, mon_test), lock info cut by chars under C locale; it_store + test_db (LC_ALL=C) RED→GREEN
Final: fixed I2 (rule_key collisions /data-1 vs /data_1) — byte-hex injective encoding; test_alert RED→GREEN; old-format state files (all OK) removed from state/
Final: fixed I3 (curl without --fail, control chars break JSON, failed sends lost) — curl -fsS, \u00XX escaping, slack_retry.tsv queue flushed at each run start; test_alert RED→GREEN
Final: fixed I4 (slow-query delta not per-minute after skipped runs) — per_min(delta, elapsed since prev ts); test_db RED→GREEN; overrun visibility via collect_overrun (see C2)
Final: Ruling: I5 (lock alert repeats every minute when a pool keeps queueing new sessions behind one long MyISAM lock — spec 6.3 "new id → immediate" conflicts with anti-goal "no per-minute repeats") — left as spec says, asking user — cost if wrong: alert spam during long table locks
Final: Ruling: system-down re-verification by real VM power-off not done (needs user); C1 covered by absent-IP probe test — cost if wrong: untested real power-off path
Final: minor (deferred): empty/corrupt state file → recovery msg with empty severity; non-atomic state writes on full disk
Final: minor (deferred): stale state for removed mounts/disabled hosts; consec not time-bounded
Final: minor (deferred): 'Waiting for global read lock' / 'Waiting for table flush' not detected
Final: minor (deferred): ssh StrictHostKeyChecking=no + sshpass -p visible in ps; SSH_USER default root
Final: minor (deferred): ssh stderr discarded (ssh_err cause not logged); no log rotation
Final: minor (deferred): lock_events.first_seen = detection time, not ts−Time
Final: minor (deferred): cpu_pct not clamped to 0–100 (iowait counter regressions on old kernels)
Final: minor (deferred): hosts.hostname/host_ip not format-validated
Final: minor (deferred): RHEL9 crypto policy may reject 1024-bit RSA host keys of CentOS 4/5 — verify with --check
Final: I5 resolved by user (A안) — alert_lock HOST IP IDS SIG DETAIL: SIG(db:running-holder-id) change → immediate; new waiters with same SIG → at most every LOCK_REALERT_SEC=600; test_alert RED→GREEN (33/33), it_collect 25/25; lab: 3 waiters over ~3 min behind one 200s lock → exactly 1 fire + 1 recover. Spec 6.3 updated.
2026-12-07: Ruling (user): company collector host = CentOS 6.9 + MySQL 5.5 (not Rocky 9 / 8.4); missing packages (sshpass, curl) are installed by user
2026-12-07: fixed for CentOS 6 collector, reproduced with real bash 4.1 (source build) + mysql 5.5.62 client/server + LC_ALL=C — (1) `declare -gA` bash 4.2+ → global `declare -A M` (2) "${s//\'/\\\'}" inside double quotes leaves extra backslash on bash 4.1 → SQL error in lock_events/alert_log; substitute in assignment (3) --ssl-mode=DISABLED → MYSQL_SSL_OPT auto-detected by probing the value (5.5.49+ client has --ssl-mode but only REQUIRED; name-based detection was wrong, found in e2e) (4) 5.5 client picks charset from locale → latin1 under cron → repo --default-character-set=utf8mb4, target utf8, schema DEFAULT CHARSET=utf8mb4 (lab tables already utf8mb4, no ALTER) (5) C.UTF-8 absent on glibc 2.12 → en_US.UTF-8 (6) ssh +algorithm opts unknown to OpenSSH 5.3 → SSH_LEGACY_OPTS auto-detected via `ssh -G`
2026-12-07: tests — new test_compat.sh (lint: C.UTF-8, bash 4.2+ features, quoted ${v//}, --ssl-mode hardcode, schema charset); test_common/test_db/test_remote/test_store RED→GREEN; it_store Korean HEX round-trip RED (original code, LC_ALL=C) → GREEN; unit 155/155 on bash 5.1 and 4.1; it_schema/it_store/it_purge pass on 5.5 and 8.4 repos; mon_collect e2e on bash 4.1 + 5.5 (check OK, metrics, lock alert with Korean, recover)
2026-12-07: Ruling: OpenSSH 5.3, CentOS 6 curl TLS 1.2 to Slack, sshpass not verified (no CentOS 6 VM) — cost if wrong: ssh_err or Slack failures on first company run; covered by README 9 steps 2/4/5
2026-12-07: Big5 (Taiwan) verified on 5.5.62 with character-set-server=big5 — app declaring big5: PROCESSLIST Info converted to utf8 correctly, e2e lock alert shows 台灣測試; app on latin1 sending Big5 bytes: mojibake but valid UTF-8 (store/Slack OK), recoverable via utf8→latin1→big5. Ruling: no code change; per-host recode option deferred until Taiwan servers are checked — cost if wrong: unreadable query text in lock alerts
