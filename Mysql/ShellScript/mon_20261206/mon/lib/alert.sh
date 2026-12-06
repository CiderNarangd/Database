#!/usr/bin/env bash

# 영숫자 외의 모든 바이트를 _xx(16진수 2자리)로 바꾼다. 서로 다른 rule이 같은 파일명이 되지 않는다.
rule_key() {
  local LC_ALL=C s=$1 out="" c i
  for ((i = 0; i < ${#s}; i++)); do
    c=${s:i:1}
    if [[ $c == [A-Za-z0-9] ]]; then out+=$c; else out+=$(printf '_%02x' "'$c"); fi
  done
  echo "$out"
}

json_escape() {
  local s=$1
  s=${s//\\/\\\\}; s=${s//\"/\\\"}
  s=${s//$'\n'/\\n}; s=${s//$'\t'/\\t}; s=${s//$'\r'/\\r}
  local i ch
  for i in {1..31}; do
    (( i == 9 || i == 10 || i == 13 )) && continue
    printf -v ch "\\$(printf '%03o' "$i")"
    s=${s//"$ch"/$(printf '\\u%04x' "$i")}
  done
  printf '%s' "$s"
}

# pending_alerts.tsv / alerts.log는 한 알람 = 한 줄이므로 개행·탭을 이스케이프한다.
tsv_esc() {
  local s=$1
  s=${s//\\/\\\\}; s=${s//$'\n'/\\n}; s=${s//$'\t'/\\t}
  printf '%s' "$s"
}

tsv_unesc() {
  printf '%s' "$1" | awk 'BEGIN { RS = "\0" } {
    n = length($0)
    for (i = 1; i <= n; i++) {
      c = substr($0, i, 1)
      if (c == "\\" && i < n) { d = substr($0, ++i, 1); out = out (d == "n" ? "\n" : d == "t" ? "\t" : d) }
      else out = out c
    }
    printf "%s", out }'
}

# 실패(HTTP 4xx/5xx 포함)하면 slack_retry.tsv에 넣고 다음 실행의 slack_retry_flush가 다시 보낸다.
slack_send() {
  if [[ -z $SLACK_WEBHOOK_URL ]]; then
    printf '%s\n----\n' "$1" >> "$MON_LOG_DIR/slack_outbox.log"
    return 0
  fi
  if ! curl -fsS -m 10 -o /dev/null -X POST -H 'Content-type: application/json' \
       --data "{\"text\":\"$(json_escape "$1")\"}" "$SLACK_WEBHOOK_URL" 2>>"$MON_LOG_DIR/mon_collect.log"; then
    log "SLACK SEND FAILED (queued for retry): $(tsv_esc "$1")"
    printf '%s\n' "$(tsv_esc "$1")" >> "$MON_STATE_DIR/slack_retry.tsv"
    return 1
  fi
}

slack_retry_flush() {
  local f="$MON_STATE_DIR/slack_retry.tsv" line
  [[ -s $f ]] || return 0
  mv "$f" "$f.work"
  : >> "$f"
  while IFS= read -r line; do
    slack_send "$(tsv_unesc "$line")"
  done < "$f.work"
  rm -f "$f.work"
}

# notify KIND(fire|remind|recover) SEVERITY HOST IP RULE TITLE DETAIL
notify() {
  local kind=$1 sev=$2 host=$3 ip=$4 rule=$5 title=$6 detail=$7 now head icon msg
  now=$(now_epoch)
  if [[ $kind == recover ]]; then
    head=":large_green_circle: [복구] $title - $host ($ip)"
    [[ -z $detail ]] && detail="정상"
  else
    [[ $sev == CRITICAL ]] && icon=":red_circle:" || icon=":warning:"
    head="$icon [$sev] $title - $host ($ip)"
    [[ $kind == remind ]] && head="(지속) $head"
  fi
  msg="$head"$'\n'"$detail | $(fmt_ts "$now")"
  slack_send "$msg"
  echo "[$(fmt_ts "$now")] $kind $sev $host $rule $(tsv_esc "$msg")" >> "$MON_LOG_DIR/alerts.log"
  printf '%s\t%s\t%s\t%s\t%s\t%s\n' "$now" "$host" "$rule" "$sev" "$kind" "$(tsv_esc "$msg")" \
    >> "$MON_STATE_DIR/pending_alerts.tsv"
}

# alert_eval HOST IP RULE LEVEL(OK|WARNING|CRITICAL) NEED TITLE DETAIL
alert_eval() {
  local host=$1 ip=$2 rule=$3 level=$4 need=$5 title=$6 detail=$7
  local f="$MON_STATE_DIR/$host.$(rule_key "$rule")" st=OK consec=0 last=0 now
  now=$(now_epoch)
  [[ -f $f ]] && read -r st consec last < "$f"
  if [[ $level != OK ]]; then
    consec=$((consec + 1))
    if [[ $st == OK ]]; then
      if (( consec >= need )); then
        notify fire "$level" "$host" "$ip" "$rule" "$title" "$detail"; st=$level; last=$now
      fi
    elif [[ $st != "$level" ]]; then
      notify fire "$level" "$host" "$ip" "$rule" "$title" "$detail"; st=$level; last=$now
    elif (( now - last >= REMIND_SEC )); then
      notify remind "$level" "$host" "$ip" "$rule" "$title" "$detail"; last=$now
    fi
  else
    [[ $st != OK ]] && notify recover "$st" "$host" "$ip" "$rule" "$title" "$detail"
    st=OK; consec=0
  fi
  echo "$st $consec $last" > "$f"
}

# alert_lock HOST IP "ID ID ..." SIG DETAIL
#   SIG(락 걸린 db + 보유 추정 세션)가 바뀌면 즉시 다시 알린다.
#   같은 SIG에 알리지 않은 대기 세션만 늘면 LOCK_REALERT_SEC 간격으로만 다시 알린다(커넥션 풀 반복 방지).
alert_lock() {
  local host=$1 ip=$2 ids=$3 sig=$4 detail=$5
  local f="$MON_STATE_DIR/$host.lock" last=0 old_sig="" known="" now id new=0 kind=""
  now=$(now_epoch)
  if [[ -f $f ]]; then
    { read -r last old_sig; read -r known; } < "$f"
  fi
  if [[ -n $ids ]]; then
    for id in $ids; do [[ " $known " == *" $id "* ]] || new=1; done
    if [[ ! -f $f || $sig != "$old_sig" ]]; then kind=fire
    elif (( new && now - last >= LOCK_REALERT_SEC )); then kind=fire
    elif (( now - last >= REMIND_SEC )); then kind=remind
    fi
    if [[ -n $kind ]]; then
      notify "$kind" WARNING "$host" "$ip" lock "락 대기" "$detail"
      last=$now
      for id in $ids; do [[ " $known " == *" $id "* ]] || known="$known $id"; done
    fi
    printf '%s %s\n%s\n' "$last" "$sig" "$known" > "$f"
  else
    [[ -f $f ]] && notify recover WARNING "$host" "$ip" lock "락 대기" "$detail"
    rm -f "$f"
  fi
}
