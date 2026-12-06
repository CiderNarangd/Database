#!/usr/bin/env bash
source "$(dirname "$0")/assert.sh"
fresh_dirs
source "$TESTS_DIR/../lib/common.sh"
mon_load_conf

MON_NOW=1000 prev_save h1 questions=100 cpu="cpu 1 2 3"
MON_NOW=1100
assert_eq 100 "$(prev_get h1 questions)" "prev fresh"
assert_eq "cpu 1 2 3" "$(prev_get h1 cpu)" "prev value with spaces"
MON_NOW=1181
assert_eq "" "$(prev_get h1 questions)" "prev stale >180s"
assert_eq "" "$(prev_get nohost questions)" "prev missing host"
unset MON_NOW
assert_eq "1970-01-01 09:16:40" "$(TZ=Asia/Seoul fmt_ts 1000)" "fmt_ts"
assert_eq "/usr/local/mysql/bin" "$(tr ':' '\n' <<<"$PATH" | grep -x /usr/local/mysql/bin | head -1)" "PATH has mysql"

# 수집 호스트 클라이언트 호환 자동 감지 (CentOS 6.9: mysql 5.5 클라이언트, OpenSSH 5.3)
fake=$(mktemp -d)
printf '#!/bin/sh\nexit 0\n' > "$fake/mysql"
printf '#!/bin/sh\nexit 0\n' > "$fake/ssh"
chmod +x "$fake/mysql" "$fake/ssh"
assert_eq "--ssl-mode=DISABLED" "$(PATH="$fake:$PATH" mysql_ssl_opt)" "mysql 5.7+ client -> --ssl-mode"
assert_eq 1 "$(unset SSH_LEGACY_OPTS; PATH="$fake:$PATH" mon_load_conf; echo "$SSH_LEGACY_OPTS")" "OpenSSH 8.5+ -> legacy opts on"
# 5.5.49+ 클라이언트는 --help에 --ssl-mode가 있지만 REQUIRED만 받는다(랩에서 5.5.62로 확인)
printf '#!/bin/sh\necho "  --ssl-mode=name     SSL connection mode."\n[ "$1" = --ssl-mode=DISABLED ] && { echo "Unknown value to --ssl-mode: DISABLED" >&2; exit 1; }\nexit 0\n' > "$fake/mysql"
printf '#!/bin/sh\necho "ssh: illegal option -- G" >&2; exit 255\n' > "$fake/ssh"
assert_eq "" "$(PATH="$fake:$PATH" mysql_ssl_opt)" "mysql 5.5 client -> no --ssl-mode"
assert_eq "" "$(unset MYSQL_SSL_OPT; PATH="$fake:$PATH" mon_load_conf; echo "$MYSQL_SSL_OPT")" "load_conf detects 5.5 client"
assert_eq 0 "$(unset SSH_LEGACY_OPTS; PATH="$fake:$PATH" mon_load_conf; echo "$SSH_LEGACY_OPTS")" "old OpenSSH -> legacy opts off"
assert_eq "--ssl-mode=DISABLED" "$(MYSQL_SSL_OPT=--ssl-mode=DISABLED PATH="$fake:$PATH" mon_load_conf; echo "$MYSQL_SSL_OPT")" "env override kept"
assert_eq 1 "$(SSH_LEGACY_OPTS=1 PATH="$fake:$PATH" mon_load_conf; echo "$SSH_LEGACY_OPTS")" "env override kept (ssh)"
rm -rf "$fake"
finish
