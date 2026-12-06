#!/usr/bin/env bash

METRIC_COLS=(os_up ssh_ok db_up uptime threads_connected threads_running max_connections conn_usage_pct
  max_used_connections aborted_connects questions slow_queries table_locks_waited table_locks_immediate
  key_reads key_read_requests created_tmp_disk_tables questions_delta slow_queries_delta
  table_locks_waited_delta key_reads_delta key_read_requests_delta key_hit_pct lock_wait_sessions
  lock_wait_max_sec cpu_used_pct cpu_iowait_pct load1 load5 mem_total_mb mem_used_pct swap_used_mb)

sql_val() {
  [[ -z $1 || $1 == NULL ]] && { echo NULL; return; }
  local s=${1//\\/\\\\}
  s=${s//\'/\\\'}
  echo "'$s'"
}

# mysql -B 출력과 pending_alerts.tsv는 이미 MySQL 이스케이프(\\ \n \t) 상태다. 작은따옴표만 처리하고,
# 잘린 끝에 홀수 개로 남은 백슬래시는 닫는 따옴표를 먹으므로 제거한다.
sql_val_b() {
  [[ -z $1 || $1 == NULL ]] && { echo NULL; return; }
  local s=$1 tail
  tail=${s##*[!\\]}; [[ $s =~ ^\\+$ ]] && tail=$s
  (( ${#tail} % 2 )) && s=${s%\\}
  s=${s//\'/\\\'}
  echo "'$s'"
}

sql_metrics() {
  local hid=$1 ts=$2 c
  local cols="ts,host_id" vals="FROM_UNIXTIME($ts),$hid"
  for c in "${METRIC_COLS[@]}"; do
    cols+=",$c"; vals+=",$(sql_val "${M[$c]}")"
  done
  echo "INSERT INTO metrics ($cols) VALUES ($vals);"
}

sql_disk() {
  local hid=$1 ts=$2 mount size used pct
  while IFS=$'\t' read -r mount size used pct; do
    [[ -z $mount ]] && continue
    echo "INSERT INTO os_disk (ts,host_id,mount,size_mb,used_mb,used_pct) VALUES (FROM_UNIXTIME($ts),$hid,$(sql_val "$mount"),$(sql_val "$size"),$(sql_val "$used"),$(sql_val "$pct"));"
  done
}

lock_episodes() {
  local host=$1 ts=$2 f="$MON_STATE_DIR/$1.lockep" line id first next=""
  declare -A open=()
  [[ -f $f ]] && while read -r id first; do open[$id]=$first; done < "$f"
  while IFS= read -r line; do
    [[ -z $line ]] && continue
    id=${line%%$'\t'*}
    first=${open[$id]:-$ts}
    next+="$id $first"$'\n'
    printf '%s\t%s\n' "$first" "$line"
  done
  printf '%s' "$next" > "$f"
}

sql_lock_events() {
  local hid=$1 ts=$2 holder=$3 first id user db time state info
  while IFS=$'\t' read -r first id user db time state info; do
    [[ -z $id ]] && continue
    echo "INSERT INTO lock_events (host_id,pl_id,first_seen,last_seen,max_wait_sec,user,db,state,info,holder_guess) VALUES ($hid,$id,FROM_UNIXTIME($first),FROM_UNIXTIME($ts),$time,$(sql_val_b "$user"),$(sql_val_b "$db"),$(sql_val_b "$state"),$(sql_val_b "$info"),$(sql_val_b "$holder")) ON DUPLICATE KEY UPDATE last_seen=VALUES(last_seen), max_wait_sec=GREATEST(max_wait_sec,VALUES(max_wait_sec)), holder_guess=VALUES(holder_guess);"
  done
}

sql_pending_alerts() {
  local f="$MON_STATE_DIR/pending_alerts.tsv" ts host rule sev kind msg
  [[ -f $f ]] || return 0
  while IFS=$'\t' read -r ts host rule sev kind msg; do
    echo "INSERT INTO alert_log (ts,hostname,rule,severity,kind,message) VALUES (FROM_UNIXTIME($ts),$(sql_val "$host"),$(sql_val "$rule"),$(sql_val "$sev"),$(sql_val "$kind"),$(sql_val_b "$msg"));"
  done < "$f"
}

# rc 0: 성공 / 1: 일부 문장 오류(나머지는 반영, 오류는 로그) / 2: 저장소 접속 불가 또는 응답 없음(REPO_TIMEOUT)
repo_exec() {
  local errf rc
  errf=$(mktemp)
  MYSQL_PWD="$REPO_PASS" timeout "$REPO_TIMEOUT" mysql -h"$REPO_HOST" -P"$REPO_PORT" -u"$REPO_USER" -D"$REPO_DB" \
    --default-character-set=utf8mb4 --connect-timeout="$MYSQL_CONNECT_TIMEOUT" --force -N -B 2>"$errf"
  rc=$?
  # --force는 문장 오류가 있어도 0으로 끝나므로 stderr로 판정한다.
  if (( rc != 0 )) || grep -q '^ERROR' "$errf"; then
    if (( rc == 124 )) || grep -qE 'ERROR (2002|2003|2005|2006|2013)' "$errf"; then rc=2; else rc=1; fi
    { echo "[$(fmt_ts "$(now_epoch)")] repo_exec rc=$rc"; cat "$errf"; } >> "$MON_LOG_DIR/repo_errors.log"
  fi
  rm -f "$errf"
  return $rc
}

# 문장 오류가 있어도(rc 1) 나머지는 반영됐으므로 파일을 비운다. 저장소 장애(rc 2)일 때만 남긴다.
flush_pending_alerts() {
  local f="$MON_STATE_DIR/pending_alerts.tsv" rc
  [[ -s $f ]] || return 0
  sql_pending_alerts | repo_exec
  rc=$?
  (( rc != 2 )) && : > "$f"
  return $rc
}
