#!/usr/bin/env bash
source "$(dirname "$0")/assert.sh"
source "$TESTS_DIR/../lib/os_parse.sh"

assert_eq "25.0 12.5" "$(cpu_pct 'cpu  100 0 100 700 100 0 0 0 0 0' 'cpu  200 0 200 1200 200 0 0 0 0 0')" "cpu el7"
assert_eq "25.0 12.5" "$(cpu_pct 'cpu  10 0 10 70 10 0 0' 'cpu  20 0 20 120 20 0 0')" "cpu 2.6.9 7 fields"
assert_eq "25.0 12.5" "$(cpu_pct 'cpu  100 0 100 700 100 0 0 0 50 0' 'cpu  200 0 200 1200 200 0 0 0 150 0')" "guest excluded"
assert_eq "NULL NULL" "$(cpu_pct '' 'cpu  200 0 200 1200 200 0 0')" "first run"
assert_eq "NULL NULL" "$(cpu_pct 'cpu  200 0 200 1200 200 0 0' 'cpu  200 0 200 1200 200 0 0')" "no delta"
assert_eq "7812 75.0 1000" "$(mem_stats < "$FX/meminfo_el7")" "mem MemAvailable"
assert_eq "7812 80.0 1000" "$(mem_stats < "$FX/meminfo_el5")" "mem fallback"
assert_eq "0.52 0.40" "$(load_stats <<<'0.52 0.40 0.31 1/234 5678')" "load"
assert_eq $'/\t92110\t34816\t38\n/boot\t1014\t195\t20' "$(disk_rows < "$FX/df_el7")" "disk rows"
finish
