#!/usr/bin/env bash
#
# 보관기간(RETENTION_DAYS)이 지난 모니터링 데이터를 PURGE_BATCH 건씩 나눠 삭제한다. (cron 매일 03:00)
#
LIB="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/lib"
source "$LIB/common.sh"; source "$LIB/store.sh"
mon_load_conf

plog() { echo "[$(fmt_ts "$(now_epoch)")] $*" >> "$MON_LOG_DIR/mon_purge.log"; }

rc=0
for pair in metrics:ts os_disk:ts lock_events:last_seen alert_log:ts; do
  t=${pair%%:*} col=${pair#*:} total=0
  while :; do
    n=$(repo_exec <<<"DELETE FROM $t WHERE $col < NOW() - INTERVAL $RETENTION_DAYS DAY LIMIT $PURGE_BATCH; SELECT ROW_COUNT();" 2>>"$MON_LOG_DIR/mon_purge.log") \
      || { plog "$t delete failed"; rc=1; break; }
    total=$((total + n))
    (( n < PURGE_BATCH )) && break
  done
  plog "$t deleted=$total"
done
exit $rc
