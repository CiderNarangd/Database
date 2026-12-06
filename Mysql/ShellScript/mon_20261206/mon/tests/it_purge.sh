#!/usr/bin/env bash
source "$(dirname "$0")/assert.sh"
fresh_dirs
export REPO_DB=mon_test PURGE_BATCH=2
source "$TESTS_DIR/../lib/common.sh"
mon_load_conf
source "$TESTS_DIR/../lib/store.sh"
q() { repo_exec <<<"$1"; }

q "DELETE FROM metrics; DELETE FROM os_disk; DELETE FROM lock_events; DELETE FROM alert_log;"
for i in 1 2 3 4 5; do q "INSERT INTO metrics (ts,host_id) VALUES (NOW() - INTERVAL 15 DAY, 1);"; done
q "INSERT INTO metrics (ts,host_id) VALUES (NOW() - INTERVAL 1 DAY, 1);"
for i in 1 2 3; do
  q "INSERT INTO os_disk (ts,host_id,mount) VALUES (NOW() - INTERVAL 15 DAY, 1, '/');
     INSERT INTO lock_events (host_id,pl_id,first_seen,last_seen,max_wait_sec) VALUES (1,$i,NOW() - INTERVAL 16 DAY,NOW() - INTERVAL 15 DAY,40);
     INSERT INTO alert_log (ts,hostname,rule,severity,kind,message) VALUES (NOW() - INTERVAL 15 DAY,'h','r','WARNING','fire','m');"
done

bash "$TESTS_DIR/../mon_purge.sh"; assert_eq 0 $? "purge exit 0"
assert_eq 1 "$(q "SELECT COUNT(*) FROM metrics")" "metrics: only recent row left"
assert_eq 0 "$(q "SELECT COUNT(*) FROM os_disk")" "os_disk purged"
assert_eq 0 "$(q "SELECT COUNT(*) FROM lock_events")" "lock_events purged"
assert_eq 0 "$(q "SELECT COUNT(*) FROM alert_log")" "alert_log purged"
assert_contains "$(cat "$MON_LOG_DIR/mon_purge.log")" "metrics deleted=5" "purge logged"
q "DELETE FROM metrics;"
finish
