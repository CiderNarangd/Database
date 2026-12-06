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
finish
