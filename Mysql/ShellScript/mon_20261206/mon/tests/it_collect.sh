#!/usr/bin/env bash
source "$(dirname "$0")/assert.sh"
fresh_dirs
export REPO_DB=mon_test SLACK_WEBHOOK_URL=""
source "$TESTS_DIR/../lib/common.sh"
mon_load_conf
source "$TESTS_DIR/../lib/store.sh"
COLLECT="$TESTS_DIR/../mon_collect.sh"
outbox() { cat "$MON_LOG_DIR/slack_outbox.log" 2>/dev/null; }
outbox_count() { outbox | grep -c '^----$'; }
q() { repo_exec <<<"$1"; }

q "DELETE FROM metrics; DELETE FROM os_disk; DELETE FROM lock_events; DELETE FROM alert_log; DELETE FROM hosts;
   INSERT INTO hosts (hostname,host_ip,port,os_version) VALUES ('orcl-19c-rman','192.168.56.199',3306,7);"
HID=$(q "SELECT id FROM hosts WHERE hostname='orcl-19c-rman'")

# 1) 첫 실행
bash "$COLLECT"; assert_eq 0 $? "run1 exit 0"
assert_eq "1 1 1 1" "$(q "SELECT COUNT(*), MAX(os_up), MAX(ssh_ok), MAX(db_up) FROM metrics WHERE host_id=$HID" | tr '\t' ' ')" "run1 one row all up"
assert_eq NULL "$(q "SELECT IFNULL(cpu_used_pct,'NULL') FROM metrics WHERE host_id=$HID")" "run1 cpu NULL (no prev)"
assert_eq 1 "$(q "SELECT COUNT(*) FROM os_disk WHERE host_id=$HID AND mount='/'")" "run1 os_disk root"
assert_eq 0 "$(outbox_count)" "run1 no alerts"

# 2) 두 번째 실행: 델타와 CPU
sleep 5
bash "$COLLECT"
assert_eq "1 1" "$(q "SELECT cpu_used_pct IS NOT NULL, questions_delta IS NOT NULL FROM metrics WHERE host_id=$HID ORDER BY id DESC LIMIT 1" | tr '\t' ' ')" "run2 cpu & delta present"

# 3) 모니터 계정 인증 오류 → db_auth WARNING, db_down 없음
MON_DB_PASS=bad bash "$COLLECT"
assert_contains "$(outbox)" "[WARNING] 모니터링 계정 접속 오류 - orcl-19c-rman" "auth error alert"
assert_eq "" "$(outbox | grep 'DB 인스턴스 다운')" "no db_down on auth error"
bash "$COLLECT"
assert_contains "$(outbox | tail -3)" "[복구] 모니터링 계정 접속 오류" "auth recovered"

# 4) 저장소 장애 → 1회 알람, 반복 없음, 복구 후 alert_log flush
before=$(outbox_count)
REPO_HOST=127.0.0.1 REPO_PORT=3399 bash "$COLLECT"
assert_eq $((before + 1)) "$(outbox_count)" "repo down alerts once"
assert_contains "$(outbox | tail -3)" "모니터링 저장소 장애" "repo down title"
REPO_HOST=127.0.0.1 REPO_PORT=3399 bash "$COLLECT"
assert_eq $((before + 1)) "$(outbox_count)" "repo down no repeat"
assert_eq 1 "$(test -s "$MON_STATE_DIR/hosts.cache" && echo 1)" "hosts cache used"
bash "$COLLECT"
assert_contains "$(outbox | tail -3)" "[복구] 모니터링 저장소 장애" "repo recovered"
assert_eq 1 "$(q "SELECT COUNT(*)>=4 FROM alert_log")" "alert_log flushed after recovery"
assert_eq 0 "$(stat -c %s "$MON_STATE_DIR/pending_alerts.tsv")" "pending empty"

# 5) 중복 실행 방지
flock "$MON_STATE_DIR/collect.lock" sleep 4 &
sleep 1
timeout 3 bash "$COLLECT"; assert_eq 0 $? "concurrent run exits 0 immediately"
assert_contains "$(tail -1 "$MON_LOG_DIR/mon_collect.log")" "still running" "concurrent run logged"
wait

# C2/I4: repeated skips (overrun or stuck run) raise a collector alert
flock "$MON_STATE_DIR/collect.lock" sleep 8 &
sleep 1
for i in 1 2 3; do COLLECT_OVERRUN_CONSEC=3 timeout 3 bash "$COLLECT"; done
wait
assert_contains "$(outbox)" "[WARNING] 수집 주기 초과 - manager" "overrun alert after 3 skips"
bash "$COLLECT"
assert_contains "$(outbox | tail -3)" "[복구] 수집 주기 초과" "overrun recovered"

# 6) --check
out=$(bash "$COLLECT" --check 192.168.56.199 3306 7); rc=$?
assert_eq 0 $rc "--check ok exit 0"
assert_contains "$out" "[OK] mysql" "--check mysql ok"
assert_contains "$out" "[OK] PROCESS" "--check process ok"
bash "$COLLECT" --check 192.168.56.199 3307 7 >/dev/null; assert_eq 1 $? "--check closed port exit 1"
out=$(MON_DB_PASS=bad bash "$COLLECT" --check 192.168.56.199 3306 7)
assert_contains "$out" "[NG] mysql" "--check auth NG"

q "DELETE FROM metrics; DELETE FROM os_disk; DELETE FROM lock_events; DELETE FROM alert_log; DELETE FROM hosts;"
finish
