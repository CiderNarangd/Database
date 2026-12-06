#!/usr/bin/env bash
source "$(dirname "$0")/assert.sh"
fresh_dirs
source "$TESTS_DIR/../lib/common.sh"
mon_load_conf
source "$TESTS_DIR/../lib/remote.sh"

raw=$'@@STAT\ncpu  1 2 3\n@@MEM\nMemTotal: 10 kB\n@@LOAD\n0.1 0.2 0.3 1/2 3\n@@DF\nhdr\n/dev/x 10 5 5 50% /'
assert_eq "cpu  1 2 3" "$(split_section STAT <<<"$raw")" "split STAT"
assert_eq $'hdr\n/dev/x 10 5 5 50% /' "$(split_section DF <<<"$raw")" "split DF last section"
assert_contains "$(SSH_LEGACY_OPTS=1 ssh_opts_for 5)" "KexAlgorithms=+diffie-hellman-group1-sha1,diffie-hellman-group14-sha1" "legacy kex for 5"
assert_contains "$(SSH_LEGACY_OPTS=1 ssh_opts_for 4)" "Ciphers=+aes128-cbc,3des-cbc" "legacy cipher for 4"
# CentOS 6 수집 호스트(OpenSSH 5.3)는 + 문법을 모르고, 구 알고리즘을 기본으로 지원한다
assert_eq "" "$(SSH_LEGACY_OPTS=0 ssh_opts_for 5 | grep -iE 'kex|cipher|algorithms')" "no legacy opts when client is old"
assert_eq "" "$(SSH_LEGACY_OPTS=1 ssh_opts_for 6 | grep -i kex)" "no legacy for 6"
assert_contains "$(SSH_PASS='' ssh_opts_for 7)" "BatchMode=yes" "key auth uses BatchMode"
assert_eq "" "$(SSH_PASS=x ssh_opts_for 7 | grep BatchMode)" "password auth no BatchMode"
os_alive timeout refused; assert_eq 0 $? "refused means alive"
os_alive open timeout; assert_eq 0 $? "open means alive"
os_alive timeout timeout; assert_eq 1 $? "both timeout means dead"
# C1: No route to host / Network unreachable are NOT a kernel answer
assert_eq refused "$(classify_tcp 1 'bash: connect: Connection refused')" "classify refused"
assert_eq unreach "$(classify_tcp 1 'bash: connect: No route to host')" "classify no route"
assert_eq unreach "$(classify_tcp 1 'bash: connect: Network is unreachable')" "classify net unreachable"
assert_eq timeout "$(classify_tcp 124 '')" "classify timeout"
assert_eq open "$(classify_tcp 0 '')" "classify open"
os_alive unreach unreach; assert_eq 1 $? "unreach both means dead"
os_alive unreach timeout; assert_eq 1 $? "unreach+timeout means dead"
os_alive unreach refused; assert_eq 0 $? "refused on one port means alive"
finish
