#!/usr/bin/env bash
source "$(dirname "$0")/assert.sh"
source "$TESTS_DIR/../lib/common.sh"
mon_load_conf

expected_cols="id ts host_id os_up ssh_ok db_up uptime threads_connected threads_running max_connections conn_usage_pct max_used_connections aborted_connects questions slow_queries table_locks_waited table_locks_immediate key_reads key_read_requests created_tmp_disk_tables questions_delta slow_queries_delta table_locks_waited_delta key_reads_delta key_read_requests_delta key_hit_pct lock_wait_sessions lock_wait_max_sec cpu_used_pct cpu_iowait_pct load1 load5 mem_total_mb mem_used_pct swap_used_mb"

q() { MYSQL_PWD=$REPO_PASS mysql -h"$REPO_HOST" -P"$REPO_PORT" -u"$REPO_USER" -N -B -e "$1"; }

for db in mon mon_test; do
  tables=$(q "SELECT table_name FROM information_schema.tables WHERE table_schema='$db' ORDER BY table_name" | xargs)
  assert_eq "alert_log hosts lock_events metrics os_disk" "$tables" "$db tables"
  cols=$(q "SELECT column_name FROM information_schema.columns WHERE table_schema='$db' AND table_name='metrics' ORDER BY ordinal_position" | xargs)
  assert_eq "$expected_cols" "$cols" "$db metrics column order"
done
finish
