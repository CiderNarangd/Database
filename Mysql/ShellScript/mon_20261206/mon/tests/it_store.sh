#!/usr/bin/env bash
source "$(dirname "$0")/assert.sh"
fresh_dirs
source "$TESTS_DIR/../lib/common.sh"
export REPO_DB=mon_test
mon_load_conf
source "$TESTS_DIR/../lib/store.sh"

HID=9901
q_cnt() { repo_exec <<<"$1"; }
cleanup() { repo_exec <<<"DELETE FROM lock_events WHERE host_id=$HID; DELETE FROM metrics WHERE host_id=$HID; DELETE FROM alert_log WHERE hostname='it_store';"; }
cleanup

# -B 출력 형태: 탭은 \t로 이스케이프됨
w=$'55\tapp\tshop\t31\tWaiting for table level lock\tit\'s "x"\\ty'
MON_NOW=2000000000 lock_episodes ith 2000000000 <<<"$w" | sql_lock_events $HID 2000000000 "holder1" | repo_exec
w=$'55\tapp\tshop\t91\tWaiting for table level lock\tit\'s "x"\\ty'
MON_NOW=2000000060 lock_episodes ith 2000000060 <<<"$w" | sql_lock_events $HID 2000000060 "holder2" | repo_exec
assert_eq 1 "$(repo_exec <<<"SELECT COUNT(*) FROM lock_events WHERE host_id=$HID")" "one episode row"
assert_eq "91 holder2" "$(repo_exec <<<"SELECT max_wait_sec, holder_guess FROM lock_events WHERE host_id=$HID" | tr '\t' ' ')" "episode updated"
assert_eq "it's \"x\""$'\t'"y" "$(MYSQL_PWD=$REPO_PASS mysql -h"$REPO_HOST" -P"$REPO_PORT" -u"$REPO_USER" -D"$REPO_DB" -N -B -r -e "SELECT info FROM lock_events WHERE host_id=$HID")" "info round-trip"

declare -A M=([os_up]=1 [cpu_used_pct]=25.0)
sql_metrics $HID 2000000000 | repo_exec
assert_eq "25.0" "$(repo_exec <<<"SELECT cpu_used_pct FROM metrics WHERE host_id=$HID")" "metrics insert"

printf '%s\t%s\t%s\t%s\t%s\t%s\n' 2000000000 it_store sys_down CRITICAL fire 'l1\nl2' > "$MON_STATE_DIR/pending_alerts.tsv"
flush_pending_alerts
assert_eq 0 "$(stat -c %s "$MON_STATE_DIR/pending_alerts.tsv")" "pending flushed"
assert_eq 2 "$(MYSQL_PWD=$REPO_PASS mysql -h"$REPO_HOST" -P"$REPO_PORT" -u"$REPO_USER" -D"$REPO_DB" -N -B -r -e "SELECT message FROM alert_log WHERE hostname='it_store'" | wc -l)" "alert message keeps newline"
# 한글 메시지가 utf8mb4로 저장되는지 (MySQL 5.5 서버·클라이언트 기본 문자셋은 latin1)
printf '%s\t%s\t%s\t%s\t%s\t%s\n' 2000000000 it_store mem WARNING fire '메모리 사용률' > "$MON_STATE_DIR/pending_alerts.tsv"
flush_pending_alerts
assert_eq "$(printf '메모리 사용률' | od -An -tx1 | tr -d ' \n' | tr a-f A-F)" \
  "$(repo_exec <<<"SELECT HEX(message) FROM alert_log WHERE hostname='it_store' AND rule='mem'")" "korean message stored as utf8"
assert_eq "메모리 사용률" "$(repo_exec <<<"SELECT message FROM alert_log WHERE hostname='it_store' AND rule='mem'")" "korean message read back"

REPO_HOST=127.0.0.1 REPO_PORT=3399 repo_exec <<<"SELECT 1" 2>/dev/null
assert_eq 1 "$(( $? != 0 ))" "repo down returns error"
printf '%s\t%s\t%s\t%s\t%s\t%s\n' 2000000000 it_store x WARNING fire m > "$MON_STATE_DIR/pending_alerts.tsv"
REPO_HOST=127.0.0.1 REPO_PORT=3399 flush_pending_alerts 2>/dev/null
assert_eq 1 "$(wc -l < "$MON_STATE_DIR/pending_alerts.tsv")" "pending kept when repo down"
# I1: one bad statement must not drop the rest; rc=1 means statement error, not repository failure
printf "INSERT INTO metrics (ts,host_id) VALUES (NOW(),$HID);\nINSERT INTO nosuch VALUES (1);\nINSERT INTO metrics (ts,host_id) VALUES (NOW(),$HID);\n" | repo_exec 2>/dev/null
assert_eq 1 $? "statement error rc=1"
assert_eq 3 "$(q_cnt "SELECT COUNT(*) FROM metrics WHERE host_id=$HID")" "good statements after the bad one applied"
REPO_HOST=127.0.0.1 REPO_PORT=3399 repo_exec <<<"SELECT 1" 2>/dev/null
assert_eq 2 $? "unreachable repo rc=2"

# C2: a hung repository (table lock) must time out instead of blocking forever
MYSQL_PWD=$REPO_PASS mysql -h"$REPO_HOST" -P"$REPO_PORT" -u"$REPO_USER" -D"$REPO_DB" -e "LOCK TABLES alert_log WRITE; SELECT SLEEP(8);" >/dev/null &
sleep 1
t0=$(date +%s)
REPO_TIMEOUT=2 repo_exec <<<"INSERT INTO alert_log (ts,hostname,rule,severity,kind,message) VALUES (NOW(),'it_store','x','WARNING','fire','m');" 2>/dev/null
rc=$?
assert_eq 2 $rc "hung repo rc=2"
assert_eq 1 "$(( $(date +%s) - t0 <= 4 ))" "hung repo returns within timeout"
wait

# I1: pending flush with one bad row stores the good row and empties the file
printf '%s\t%s\t%s\t%s\t%s\t%s\n' 2000000000 it_store good WARNING fire ok 2000000000 it_store bad TOOLONGSEVERITY fire bad > "$MON_STATE_DIR/pending_alerts.tsv"
flush_pending_alerts 2>/dev/null
assert_eq 1 "$(q_cnt "SELECT COUNT(*) FROM alert_log WHERE hostname='it_store' AND rule='good'")" "good pending row stored"
assert_eq 0 "$(stat -c %s "$MON_STATE_DIR/pending_alerts.tsv")" "pending emptied despite bad row"
cleanup
finish
