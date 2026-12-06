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
  # 수집 호스트 클라이언트 호환. 환경변수나 mon.conf에 값이 있으면 그 값을 쓴다.
  : "${MYSQL_SSL_OPT=$(mysql_ssl_opt)}"
  : "${SSH_LEGACY_OPTS:=$(ssh_legacy_ok && echo 1 || echo 0)}"
}

# --ssl-mode=DISABLED는 mysql 5.7.11+ 클라이언트만 받는다. 5.5.49+는 옵션은 있지만 REQUIRED만 받고,
# 그보다 오래된 5.5는 옵션 자체를 모른다. 이름이 아니라 값을 실제로 받는지로 판정한다.
mysql_ssl_opt() { mysql --ssl-mode=DISABLED --version >/dev/null 2>&1 && echo --ssl-mode=DISABLED; }

# OpenSSH 8.5+만 +문법·PubkeyAcceptedAlgorithms를 안다. CentOS 6(OpenSSH 5.3)은 -G도 없고 구 알고리즘이 기본이다.
ssh_legacy_ok() { ssh -G -o PubkeyAcceptedAlgorithms=+ssh-rsa -o KexAlgorithms=+diffie-hellman-group1-sha1 localhost >/dev/null 2>&1 </dev/null; }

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
