#!/usr/bin/env bash

LOCK_STATE_RE='^Waiting for table (level|metadata) lock$'

# 결과는 전역 DB_OUT(stdout), DB_ERR(stderr 원문 또는 "timeout")에 담는다.
# $(...) 안에서 부르면 전역이 사라지므로 직접 호출한다.
db_collect() {
  local ip=$1 port=$2 errf rc
  errf=$(mktemp)
  DB_OUT=$(MYSQL_PWD="$MON_DB_PASS" timeout "$REMOTE_TIMEOUT" mysql -h"$ip" -P"$port" -u"$MON_DB_USER" \
    $MYSQL_SSL_OPT --default-character-set=utf8 --connect-timeout="$MYSQL_CONNECT_TIMEOUT" -N -B \
    -e "SHOW GLOBAL STATUS; SHOW GLOBAL VARIABLES WHERE Variable_name='max_connections'; SELECT '@@PL'; SHOW FULL PROCESSLIST" 2>"$errf")
  rc=$?
  DB_ERR=$(grep -v 'Using a password' "$errf")
  rm -f "$errf"
  [[ $rc -eq 124 ]] && DB_ERR=timeout
  return $rc
}

classify_mysql_error() {
  case $1 in
    *"ERROR 1040"*) echo saturated ;;
    *"ERROR 1045"*|*"ERROR 1044"*|*"ERROR 1130"*|*"ERROR 2059"*) echo auth ;;
    *) echo down ;;
  esac
}

status_get() {
  awk -F'\t' -v k="$1" '$0 == "@@PL" { exit } tolower($1) == tolower(k) { print $2; exit }'
}

counter_delta() {
  local p=$1 c=$2 pu=$3 cu=$4
  if [[ -z $p || -z $c || -z $pu || -z $cu ]] || (( cu < pu || c < p )); then
    echo NULL
  else
    echo $(( c - p ))
  fi
}

lock_wait_summary() {
  awk -F'\t' -v re="$LOCK_STATE_RE" '$7 ~ re { n++; if ($6 > m) m = $6 } END { printf "%d %d\n", n, m }'
}

lock_waits() {
  LC_ALL=en_US.UTF-8 awk -F'\t' -v re="$LOCK_STATE_RE" -v min="$1" -v OFS='\t' \
    '$7 ~ re && $6 >= min { print $1, $2, $4, $6, $7, substr($8, 1, 300) }'
}

lock_holder_candidates() {
  local db=$1 wait=$2 pl
  pl=$(cat)
  LC_ALL=en_US.UTF-8 awk -F'\t' -v re="$LOCK_STATE_RE" -v db="$db" -v me="$MON_DB_USER" -v OFS='\t' \
    '$4 == db && $5 != "Sleep" && $7 !~ re && $2 != me && $6 > best { best = $6; row = "running" OFS $1 OFS $2 OFS $6 OFS $7 OFS substr($8, 1, 300) }
     END { if (row != "") print row }' <<<"$pl"
  awk -F'\t' -v db="$db" -v w="$wait" -v OFS='\t' \
    '$4 == db && $5 == "Sleep" && $6 >= w { print "sleep", $1, $2, $6, $7, $8 }' <<<"$pl" | sort -t$'\t' -k4,4nr | head -3
}

per_min() {
  if [[ -z $1 || $1 == NULL || -z $2 ]] || (( $2 <= 0 )); then echo NULL; return; fi
  echo $(( $1 * 60 / $2 ))
}
