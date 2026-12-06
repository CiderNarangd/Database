#!/usr/bin/env bash
# CentOS 6.9 수집 호스트(bash 4.1, glibc 2.12, MySQL 5.5) 호환 점검
source "$(dirname "$0")/assert.sh"
ROOT="$TESTS_DIR/.."
src=("$ROOT/mon_collect.sh" "$ROOT/mon_purge.sh" "$ROOT"/lib/*.sh)

assert_eq "" "$(grep -n 'C\.UTF-8' "${src[@]}")" "no C.UTF-8 locale (glibc 2.12 lacks it)"
assert_eq "" "$(grep -nE 'declare -g|(local|declare) -n|wait -n|\[\[ -v |%\(.*\)T' "${src[@]}")" "no bash 4.2+ features"
assert_eq "" "$(grep -n -- '--ssl-mode=DISABLED' "${src[@]}" | grep -v '/lib/common.sh:')" "--ssl-mode only via MYSQL_SSL_OPT"
# bash 4.1은 큰따옴표 안 ${v//패턴/\\x} 치환에서 역슬래시를 하나 더 남긴다(4.3에서 변경)
assert_eq "" "$(grep -nE '"[^"]*\$\{[A-Za-z_]+//' "${src[@]}")" "no \${v//} substitution inside double quotes"
tables=$(grep -c '^CREATE TABLE' "$ROOT/schema.sql")
assert_eq "$tables" "$(grep -c 'DEFAULT CHARSET=utf8mb4' "$ROOT/schema.sql")" "every table utf8mb4 (5.5 default latin1)"
finish
