#!/usr/bin/env bash
source "$(dirname "$0")/assert.sh"
fresh_dirs
source "$TESTS_DIR/../lib/common.sh"
mon_load_conf
source "$TESTS_DIR/../lib/remote.sh"

assert_eq open    "$(tcp_probe 192.168.56.199 22)"   "tcp open"
assert_eq refused "$(tcp_probe 192.168.56.199 3307)" "tcp refused"
a=$(tcp_probe 192.168.56.250 22); b=$(tcp_probe 192.168.56.250 3306)
os_alive "$a" "$b"; assert_eq 1 $? "absent host dead on 1st probe ($a $b)"
a=$(tcp_probe 192.168.56.250 22); b=$(tcp_probe 192.168.56.250 3306)
os_alive "$a" "$b"; assert_eq 1 $? "absent host dead on 2nd probe, neighbor cache FAILED ($a $b)"
first=$(ssh_collect 192.168.56.199 7 | split_section STAT | head -1)
assert_eq "cpu " "${first:0:4}" "ssh_collect STAT"
assert_contains "$(ssh_collect 192.168.56.199 7 | split_section DF)" " /" "ssh_collect DF root mount"
SSH_PASS=wrong ssh_collect 192.168.56.199 7 >/dev/null 2>&1
assert_eq 1 "$(( $? != 0 ))" "ssh_collect wrong password fails"
finish
