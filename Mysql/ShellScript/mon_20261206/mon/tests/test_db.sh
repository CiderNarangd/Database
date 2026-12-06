#!/usr/bin/env bash
source "$(dirname "$0")/assert.sh"
source "$TESTS_DIR/../lib/db.sh"

assert_eq down      "$(classify_mysql_error "ERROR 2003 (HY000): Can't connect to MySQL server on '1.2.3.4:3306' (111)")" "2003"
assert_eq down      "$(classify_mysql_error "ERROR 2013 (HY000): Lost connection to MySQL server")" "2013"
assert_eq down      "$(classify_mysql_error "timeout")" "timeout"
assert_eq down      "$(classify_mysql_error "")" "empty"
assert_eq saturated "$(classify_mysql_error "ERROR 1040 (08004): Too many connections")" "1040"
assert_eq auth      "$(classify_mysql_error "ERROR 1045 (28000): Access denied for user 'monitor'")" "1045"
assert_eq auth      "$(classify_mysql_error "ERROR 2059 (HY000): Authentication plugin 'mysql_old_password' cannot be loaded")" "2059"
assert_eq auth      "$(classify_mysql_error "ERROR 1130 (HY000): Host '1.2.3.4' is not allowed")" "1130"

assert_eq 50   "$(counter_delta 100 150 1000 1060)" "delta"
assert_eq NULL "$(counter_delta '' 150 '' 1060)" "delta no prev"
assert_eq NULL "$(counter_delta 100 20 1000 30)" "delta restart (uptime down)"
assert_eq NULL "$(counter_delta 100 90 1000 1060)" "delta counter down"

# ruling: case-insensitive (SHOW VARIABLES returns lowercase max_connections)
assert_eq 151  "$(status_get Max_connections < "$FX/status.tsv")" "status_get variable row case-insensitive"
assert_eq 1060 "$(status_get Uptime < "$FX/status.tsv")" "status_get Uptime"
assert_eq ""   "$(status_get Nope < "$FX/status.tsv")" "status_get missing"

assert_eq "3 45" "$(lock_wait_summary < "$FX/processlist.tsv")" "lock summary"
assert_eq "0 0"  "$(lock_wait_summary < /dev/null)" "lock summary empty"
assert_eq "10 17" "$(lock_waits 30 < "$FX/processlist.tsv" | cut -f1 | xargs)" "lock waits >=30"
assert_eq $'10\tapp\tshop\t45\tWaiting for table level lock\tupdate orders set x=1' \
  "$(lock_waits 30 < "$FX/processlist.tsv" | head -1)" "lock waits row format"
cand=$(MON_DB_USER=monitor lock_holder_candidates shop 40 < "$FX/processlist.tsv")
assert_eq $'running\t12\nsleep\t13' "$(cut -f1,2 <<<"$cand")" "holder candidates"
# I4: rate normalised to per-minute by elapsed seconds
assert_eq 10 "$(per_min 30 180)" "per_min 30 over 180s"
assert_eq 12 "$(per_min 12 60)" "per_min 12 over 60s"
assert_eq NULL "$(per_min NULL 60)" "per_min NULL"
assert_eq NULL "$(per_min 5 0)" "per_min zero elapsed"
# I1: multibyte info is cut by characters, not bytes
long=$(printf '가%.0s' $(seq 400))
row=$(printf '1\tapp\th:1\tshop\tQuery\t40\tWaiting for table level lock\t%s' "$long")
assert_eq 300 "$(LC_ALL=C lock_waits 30 <<<"$row" | cut -f6 | LC_ALL=en_US.UTF-8 awk '{print length($0)}')" "info truncated to 300 chars"

# 수집 호스트 클라이언트 호환: --ssl-mode는 MYSQL_SSL_OPT로만, 문자셋은 utf8 고정(5.5 클라이언트 기본값 latin1)
fake=$(mktemp -d)
printf '#!/bin/sh\nprintf "%%s\\n" "$@" > "%s/args"\n' "$fake" > "$fake/mysql"; chmod +x "$fake/mysql"
REMOTE_TIMEOUT=5 MYSQL_CONNECT_TIMEOUT=5 MYSQL_SSL_OPT= PATH="$fake:$PATH" db_collect 1.2.3.4 3306
assert_eq "" "$(grep -- --ssl-mode "$fake/args")" "no --ssl-mode for 5.5 client"
assert_eq 1 "$(grep -c -- '--default-character-set=utf8$' "$fake/args")" "target charset utf8"
REMOTE_TIMEOUT=5 MYSQL_CONNECT_TIMEOUT=5 MYSQL_SSL_OPT=--ssl-mode=DISABLED PATH="$fake:$PATH" db_collect 1.2.3.4 3306
assert_eq 1 "$(grep -c -- '--ssl-mode=DISABLED' "$fake/args")" "--ssl-mode for 8.x client"
rm -rf "$fake"
finish
