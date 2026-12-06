#!/usr/bin/env bash
#
# MySQL 5.5 경량 모니터링 수집기 (cron 매 1분)
#   mon_collect.sh                         : mon.hosts(enabled=1) 전체 수집·알람·저장
#   mon_collect.sh --check IP [PORT] [OS]  : 배포 전 접속 점검 (저장·알람 없음)
#
LIB="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/lib"
for f in common remote os_parse db alert store; do source "$LIB/$f.sh"; done
mon_load_conf

ge() { [[ $1 != NULL && -n $1 ]] && awk -v a="$1" -v b="$2" 'BEGIN { exit !(a >= b) }'; }

STATUS_COLS=(uptime threads_connected threads_running max_connections max_used_connections aborted_connects
  questions slow_queries table_locks_waited table_locks_immediate key_reads key_read_requests created_tmp_disk_tables)
declare -A M  # 호스트별 수집 결과. bash 4.1(CentOS 6)은 함수 안에서 전역 선언을 못 해서 여기서 선언
DELTA_COLS=(questions slow_queries table_locks_waited key_reads key_read_requests)

collect_os() {
  local host=$1 ip=$2 osver=$3 raw cpu iow lv
  if raw=$(ssh_collect "$ip" "$osver" 2>/dev/null </dev/null) \
     && CPU_LINE=$(split_section STAT <<<"$raw" | grep -m1 '^cpu ') && [[ -n $CPU_LINE ]]; then
    M[ssh_ok]=1
    read -r cpu iow <<<"$(cpu_pct "$(prev_get "$host" cpu)" "$CPU_LINE")"
    M[cpu_used_pct]=$cpu; M[cpu_iowait_pct]=$iow
    read -r 'M[mem_total_mb]' 'M[mem_used_pct]' 'M[swap_used_mb]' <<<"$(split_section MEM <<<"$raw" | mem_stats)"
    read -r 'M[load1]' 'M[load5]' <<<"$(split_section LOAD <<<"$raw" | load_stats)"
    DISK=$(split_section DF <<<"$raw" | disk_rows)
    alert_eval "$host" "$ip" ssh_err OK "$SSH_ERR_CONSEC" "ssh 접속 오류" ""

    if [[ $cpu != NULL ]]; then
      ge "$cpu" "$CPU_PCT" && lv=WARNING || lv=OK
      alert_eval "$host" "$ip" cpu "$lv" "$CPU_CONSEC" "CPU 사용률" "CPU ${cpu}% (iowait ${iow}%), load ${M[load1]}"
    fi
    ge "${M[mem_used_pct]}" "$MEM_PCT" && lv=WARNING || lv=OK
    alert_eval "$host" "$ip" mem "$lv" "$MEM_CONSEC" "메모리 사용률" "메모리 ${M[mem_used_pct]}% (전체 ${M[mem_total_mb]} MB, swap 사용 ${M[swap_used_mb]} MB)"

    local mount size used pct
    while IFS=$'\t' read -r mount size used pct; do
      [[ -z $mount ]] && continue
      if ge "$pct" "$DISK_CRIT_PCT"; then lv=CRITICAL; elif ge "$pct" "$DISK_WARN_PCT"; then lv=WARNING; else lv=OK; fi
      alert_eval "$host" "$ip" "disk:$mount" "$lv" 1 "디스크 사용률 $mount" "$mount ${pct}% 사용 (${used} / ${size} MB)"
    done <<<"$DISK"
  else
    M[ssh_ok]=0
    alert_eval "$host" "$ip" ssh_err WARNING "$SSH_ERR_CONSEC" "ssh 접속 오류" \
      "OS는 응답하지만 ssh 수집 실패 (sshd/계정/알고리즘 확인, os_version=$osver)"
  fi
}

# LOCK_DETAIL(알람 본문), HOLDER(lock_events.holder_guess), LOCK_SIG(db:실행 중 보유 추정 id 목록)를 전역으로 채운다.
lock_detail() {
  local waits=$1 pl=$2 line id user db time state info dbs d out="" run_id
  while IFS=$'\t' read -r id user db time state info; do
    out+="대기 id=$id user=$user db=$db ${time}초 [$state] $info"$'\n'
  done <<<"$waits"
  dbs=$(cut -f3 <<<"$waits" | sort -u)
  HOLDER=""
  LOCK_SIG=""
  for d in $dbs; do
    local maxw
    run_id=-
    maxw=$(awk -F'\t' -v d="$d" '$3 == d && $4 > m { m = $4 } END { print m + 0 }' <<<"$waits")
    while IFS=$'\t' read -r kind id user time state info; do
      [[ -z $kind ]] && continue
      [[ $kind == running ]] && run_id=$id
      [[ $kind == running ]] && line="보유 추정(실행 중)" || line="보유 후보(Sleep, LOCK TABLES 가능성)"
      HOLDER+="$line id=$id user=$user db=$d ${time}초 $info"$'\n'
    done < <(lock_holder_candidates "$d" "$maxw" <<<"$pl")
    LOCK_SIG+="$d:$run_id,"
  done
  LOCK_DETAIL="$out${HOLDER:-보유 추정 세션 없음}"
}

collect_db() {
  local hid=$1 host=$2 ip=$3 port=$4 ts=$5 st pl c prev_up lv waits ids cls
  if db_collect "$ip" "$port"; then
    M[db_up]=1
    st=$(awk '/^@@PL$/ { exit } 1' <<<"$DB_OUT")
    pl=$(awk 'f; /^@@PL$/ { f = 1 }' <<<"$DB_OUT")
    for c in "${STATUS_COLS[@]}"; do M[$c]=$(status_get "$c" <<<"$st"); done
    prev_up=$(prev_get "$host" uptime)
    for c in "${DELTA_COLS[@]}"; do
      M[${c}_delta]=$(counter_delta "$(prev_get "$host" "$c")" "${M[$c]}" "$prev_up" "${M[uptime]}")
    done
    if [[ ${M[key_read_requests_delta]} != NULL ]] && (( M[key_read_requests_delta] > 0 )); then
      M[key_hit_pct]=$(awk -v r="${M[key_reads_delta]}" -v q="${M[key_read_requests_delta]}" 'BEGIN { printf "%.2f", (1 - r / q) * 100 }')
    fi
    M[conn_usage_pct]=$(awk -v t="${M[threads_connected]}" -v m="${M[max_connections]}" 'BEGIN { printf "%.1f", t * 100 / m }')
    read -r 'M[lock_wait_sessions]' 'M[lock_wait_max_sec]' <<<"$(lock_wait_summary <<<"$pl")"
    alert_eval "$host" "$ip" db_down OK "$DB_DOWN_CONSEC" "DB 인스턴스 다운" ""
    alert_eval "$host" "$ip" db_auth OK 1 "모니터링 계정 접속 오류" ""

    ge "${M[conn_usage_pct]}" "$CONN_PCT" && lv=WARNING || lv=OK
    alert_eval "$host" "$ip" conn "$lv" "$CONN_CONSEC" "커넥션 사용률" \
      "Threads_connected ${M[threads_connected]} / max_connections ${M[max_connections]} (${M[conn_usage_pct]}%)"
    local prev_ts rate
    prev_ts=$(prev_get "$host" ts)
    rate=$(per_min "${M[slow_queries_delta]}" "$(( ts - ${prev_ts:-ts} ))")
    if [[ $rate != NULL ]]; then
      ge "$rate" "$SLOW_PER_MIN" && lv=WARNING || lv=OK
      alert_eval "$host" "$ip" slow "$lv" 1 "슬로우 쿼리 급증" "분당 ${rate}건 (Slow_queries +${M[slow_queries_delta]}, $(( ts - prev_ts ))초)"
    fi

    waits=$(lock_waits "$LOCK_WAIT_SEC" <<<"$pl")
    ids=$(cut -f1 <<<"$waits" | xargs)
    HOLDER=""
    if [[ -n $ids ]]; then
      lock_detail "$waits" "$pl"
      alert_lock "$host" "$ip" "$ids" "$LOCK_SIG" "$LOCK_DETAIL"
    else
      alert_lock "$host" "$ip" "" "" ""
    fi
    SQL+=$(lock_episodes "$host" "$ts" <<<"$waits" | sql_lock_events "$hid" "$ts" "$HOLDER")$'\n'
  else
    M[db_up]=0
    cls=$(classify_mysql_error "$DB_ERR")
    case $cls in
      down)
        alert_eval "$host" "$ip" db_down CRITICAL "$DB_DOWN_CONSEC" "DB 인스턴스 다운" "$port 접속 실패: ${DB_ERR:-응답 없음}" ;;
      saturated)
        alert_eval "$host" "$ip" db_down OK "$DB_DOWN_CONSEC" "DB 인스턴스 다운" ""
        alert_eval "$host" "$ip" conn CRITICAL 1 "커넥션 포화(1040)" "모니터링 계정도 접속 불가: $DB_ERR" ;;
      auth)
        alert_eval "$host" "$ip" db_down OK "$DB_DOWN_CONSEC" "DB 인스턴스 다운" ""
        alert_eval "$host" "$ip" db_auth WARNING 1 "모니터링 계정 접속 오류" "$DB_ERR" ;;
    esac
  fi
}

collect_host() {
  local hid=$1 host=$2 ip=$3 port=$4 osver=$5 ts p22 pdb c
  local -a prev=()
  ts=$(now_epoch)
  M=(); SQL=""; DISK=""; CPU_LINE=""
  p22=$(tcp_probe "$ip" 22); pdb=$(tcp_probe "$ip" "$port")
  if ! os_alive "$p22" "$pdb"; then
    M[os_up]=0
    alert_eval "$host" "$ip" sys_down CRITICAL "$SYS_DOWN_CONSEC" "시스템 다운" "TCP 22/$port 모두 응답 없음 (${SYS_DOWN_CONSEC}회 연속)"
  else
    M[os_up]=1
    alert_eval "$host" "$ip" sys_down OK "$SYS_DOWN_CONSEC" "시스템 다운" ""
    collect_os "$host" "$ip" "$osver"
    collect_db "$hid" "$host" "$ip" "$port" "$ts"
    [[ -n $CPU_LINE ]] && prev+=("cpu=$CPU_LINE")
    if [[ ${M[db_up]} == 1 ]]; then
      for c in uptime "${DELTA_COLS[@]}"; do prev+=("$c=${M[$c]}"); done
    fi
    prev_save "$host" "${prev[@]}"
  fi
  SQL+=$(sql_metrics "$hid" "$ts")$'\n'
  [[ -n $DISK ]] && SQL+=$(sql_disk "$hid" "$ts" <<<"$DISK")$'\n'
  printf '%s' "$SQL" | repo_exec
  (( $? == 2 )) && REPO_FAILED=1
}

check_mode() {
  local ip=$1 port=$2 osver=$3 fail=0 p raw src grants
  p=$(tcp_probe "$ip" 22);      [[ $p == open ]] && echo "[OK] tcp 22 ($p)" || { echo "[NG] tcp 22 ($p)"; fail=1; }
  p=$(tcp_probe "$ip" "$port"); [[ $p == open ]] && echo "[OK] tcp $port ($p)" || { echo "[NG] tcp $port ($p)"; fail=1; }
  raw=$(ssh_collect "$ip" "$osver" 2>&1 </dev/null)
  if [[ -n $(split_section STAT <<<"$raw") ]]; then echo "[OK] ssh ($SSH_USER, os_version=$osver)"
  else echo "[NG] ssh ($SSH_USER, os_version=$osver): $(tail -1 <<<"$raw")"; fail=1; fi
  if db_collect "$ip" "$port"; then
    echo "[OK] mysql ($MON_DB_USER)"
    grants=$(MYSQL_PWD="$MON_DB_PASS" mysql -h"$ip" -P"$port" -u"$MON_DB_USER" $MYSQL_SSL_OPT \
      --connect-timeout="$MYSQL_CONNECT_TIMEOUT" -N -B -e "SHOW GRANTS" 2>/dev/null)
    if grep -qE 'PROCESS|ALL PRIVILEGES' <<<"$grants"; then echo "[OK] PROCESS 권한"
    else echo "[NG] PROCESS 권한 없음 (SHOW FULL PROCESSLIST에 다른 세션이 보이지 않음)"; fail=1; fi
  else
    echo "[NG] mysql ($MON_DB_USER): $(classify_mysql_error "$DB_ERR") - $DB_ERR"; fail=1
    if [[ $DB_ERR == *2059* ]]; then
      src=$(ip route get "$ip" 2>/dev/null | sed -n 's/.* src \([0-9.]*\).*/\1/p')
      echo "     old_passwords 계정입니다. monitor 계정을 새 해시로 생성하세요:"
      echo "     SET SESSION old_passwords=0; GRANT PROCESS ON *.* TO '$MON_DB_USER'@'${src:-<Manager IP>}' IDENTIFIED BY '...';"
    fi
  fi
  return $fail
}

main() {
  if [[ ${1:-} == --check ]]; then
    check_mode "${2:?usage: --check IP [PORT] [OS_VERSION]}" "${3:-3306}" "${4:-6}"
    exit $?
  fi
  exec 9>"$MON_STATE_DIR/collect.lock"
  if ! flock -n 9; then
    log "previous run still running, skip"
    alert_eval manager "$(hostname)" collect_overrun WARNING "$COLLECT_OVERRUN_CONSEC" "수집 주기 초과" \
      "이전 수집이 아직 실행 중이라 이번 회차를 건너뜀 (대상 응답 지연 또는 저장소 행 확인)"
    exit 0
  fi
  slack_retry_flush

  local start hosts n=0 id host ip port osver lv
  start=$(date +%s)
  REPO_FAILED=0
  if hosts=$(repo_exec <<<"SELECT id,hostname,host_ip,port,os_version FROM hosts WHERE enabled=1"); then
    printf '%s\n' "$hosts" > "$MON_STATE_DIR/hosts.cache"
  else
    REPO_FAILED=1
    hosts=$(cat "$MON_STATE_DIR/hosts.cache" 2>/dev/null)
    log "repository unreachable, using hosts.cache"
  fi

  while IFS=$'\t' read -r -u 3 id host ip port osver; do
    [[ -z $id ]] && continue
    collect_host "$id" "$host" "$ip" "$port" "$osver"
    n=$((n + 1))
  done 3<<<"$hosts"

  (( REPO_FAILED )) || { flush_pending_alerts; (( $? == 2 )) && REPO_FAILED=1; }
  if (( REPO_FAILED )); then
    alert_eval manager "$REPO_HOST" repo CRITICAL 1 "모니터링 저장소 장애" "저장소 접속 실패 또는 ${REPO_TIMEOUT}초 무응답 ($REPO_HOST:$REPO_PORT/$REPO_DB). 수집·알람은 계속됨"
  else
    alert_eval manager "$REPO_HOST" repo OK 1 "모니터링 저장소 장애" ""
  fi

  local elapsed=$(( $(date +%s) - start ))
  if (( elapsed >= COLLECT_OVERRUN_SEC )); then lv=WARNING; else lv=OK; fi
  alert_eval manager "$(hostname)" collect_overrun "$lv" "$COLLECT_OVERRUN_CONSEC" "수집 주기 초과" \
    "수집 1회에 ${elapsed}초 소요 (기준 ${COLLECT_OVERRUN_SEC}초, 대상 ${n}대)"
  (( REPO_FAILED )) || flush_pending_alerts
  log "run done hosts=$n repo_failed=$REPO_FAILED elapsed=${elapsed}s"
}

main "$@"
