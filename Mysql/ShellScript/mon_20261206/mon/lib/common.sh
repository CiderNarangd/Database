#!/usr/bin/env bash
MON_HOME="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"

mon_load_conf() {
  # shellcheck source=/dev/null
  source "${1:-$MON_HOME/mon.conf}"
  : "${MON_STATE_DIR:=$MON_HOME/state}"
  : "${MON_LOG_DIR:=$MON_HOME/logs}"
  mkdir -p "$MON_STATE_DIR" "$MON_LOG_DIR"
  case ":$PATH:" in *:/usr/local/mysql/bin:*) ;; *) PATH="/usr/local/mysql/bin:$PATH" ;; esac
  export PATH
}

now_epoch() { echo "${MON_NOW:-$(date +%s)}"; }

fmt_ts() { date -d "@$1" '+%Y-%m-%d %H:%M:%S'; }

log() { echo "[$(fmt_ts "$(now_epoch)")] $*" >> "$MON_LOG_DIR/mon_collect.log"; }

prev_save() {
  local host=$1; shift
  local f="$MON_STATE_DIR/$host.prev"
  { echo "ts=$(now_epoch)"; printf '%s\n' "$@"; } > "$f.tmp" && mv "$f.tmp" "$f"
}

prev_get() {
  local f="$MON_STATE_DIR/$1.prev" key=$2 ts
  [[ -f $f ]] || return 0
  ts=$(sed -n 's/^ts=//p' "$f")
  (( $(now_epoch) - ts > PREV_MAX_AGE )) && return 0
  sed -n "s/^$key=//p" "$f" | head -1
}
