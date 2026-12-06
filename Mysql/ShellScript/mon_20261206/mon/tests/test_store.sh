#!/usr/bin/env bash
source "$(dirname "$0")/assert.sh"
fresh_dirs
source "$TESTS_DIR/../lib/common.sh"
mon_load_conf
source "$TESTS_DIR/../lib/store.sh"

assert_eq NULL "$(sql_val '')" "sql_val empty"
assert_eq NULL "$(sql_val NULL)" "sql_val NULL"
assert_eq "'it\\'s a\\\\b'" "$(sql_val "it's a\\b")" "sql_val escape"

assert_eq "'a\\\\'" "$(sql_val_b 'a\\')" "sql_val_b keeps escaped backslash"
assert_eq "'a'" "$(sql_val_b 'a\')" "sql_val_b drops dangling backslash"
assert_eq "'it\\'s \\t'" "$(sql_val_b "it's \\t")" "sql_val_b keeps -B escapes"

declare -A M=([os_up]=1 [cpu_used_pct]=25.0 [db_up]=0)
s=$(sql_metrics 7 1000)
assert_contains "$s" "INSERT INTO metrics (ts,host_id,os_up,ssh_ok,db_up,uptime," "metrics col order"
assert_contains "$s" "VALUES (FROM_UNIXTIME(1000),7,'1',NULL,'0',NULL," "metrics values"
assert_eq 32 "${#METRIC_COLS[@]}" "METRIC_COLS count"

d=$(printf '/\t92110\t34816\t38\n/boot\t1014\t195\t20\n' | sql_disk 7 1000)
assert_eq 2 "$(grep -c 'INSERT INTO os_disk' <<<"$d")" "disk inserts"
assert_contains "$d" "(FROM_UNIXTIME(1000),7,'/boot','1014','195','20')" "disk values"

w1=$'10\tapp\tshop\t45\tWaiting for table level lock\tq1'
w2=$'17\tapp\tshop\t40\tWaiting for table metadata lock\tq2'
assert_eq "1000" "$(MON_NOW=1000 lock_episodes h 1000 <<<"$w1" | cut -f1)" "episode start"
assert_eq "1000" "$(MON_NOW=1060 lock_episodes h 1060 <<<"$w1" | cut -f1)" "episode continues"
assert_eq "1120" "$(MON_NOW=1120 lock_episodes h 1120 <<<"$w2" | cut -f1)" "new episode id17"
assert_eq "1180" "$(MON_NOW=1180 lock_episodes h 1180 <<<"$w1" | cut -f1)" "id10 returns = new episode"
assert_eq "" "$(lock_episodes h 1240 </dev/null)" "no waits closes all"

printf '%s\t%s\t%s\t%s\t%s\t%s\n' 1000 h1 sys_down CRITICAL fire 'line1\nit'"'"'s' > "$MON_STATE_DIR/pending_alerts.tsv"
p=$(sql_pending_alerts)
assert_contains "$p" "INSERT INTO alert_log (ts,hostname,rule,severity,kind,message) VALUES (FROM_UNIXTIME(1000),'h1','sys_down','CRITICAL','fire','line1\\nit\\'s');" "pending -> alert_log SQL"

# 저장소 문자셋 utf8mb4 고정 (5.5 클라이언트·서버 기본값 latin1이면 한글 알람이 깨짐)
fake=$(mktemp -d)
printf '#!/bin/sh\nprintf "%%s\\n" "$@" > "%s/args"\n' "$fake" > "$fake/mysql"; chmod +x "$fake/mysql"
PATH="$fake:$PATH" repo_exec <<<"SELECT 1"
assert_eq 1 "$(grep -c -- '--default-character-set=utf8mb4$' "$fake/args")" "repo charset utf8mb4"
rm -rf "$fake"
finish
