#!/usr/bin/env bash
source "$(dirname "$0")/assert.sh"
fresh_dirs
source "$TESTS_DIR/../lib/common.sh"
mon_load_conf
source "$TESTS_DIR/../lib/db.sh"

rman_root() { sshpass -p oracle ssh -o StrictHostKeyChecking=no root@192.168.56.199 "mysql -uroot -poralce -e \"$1\""; }

db_collect 192.168.56.199 3306
assert_eq 0 $? "db_collect ok"
assert_contains "$DB_OUT" "@@PL" "marker present"
up=$(status_get Uptime <<<"$DB_OUT")
assert_eq 1 "$([[ $up =~ ^[0-9]+$ ]] && echo 1)" "Uptime numeric"
assert_eq 151 "$(status_get max_connections <<<"$DB_OUT")" "max_connections from variables"

MON_DB_PASS=bad db_collect 192.168.56.199 3306
assert_eq 1 "$(( $? != 0 ))" "bad password fails"
assert_eq auth "$(classify_mysql_error "$DB_ERR")" "bad password -> auth"

db_collect 192.168.56.199 3307
assert_eq down "$(classify_mysql_error "$DB_ERR")" "closed port -> down"

rman_root "SET SESSION old_passwords=1; GRANT USAGE ON *.* TO 'oldpw_t'@'192.168.56.51' IDENTIFIED BY 'test';"
MON_DB_USER=oldpw_t MON_DB_PASS=test db_collect 192.168.56.199 3306
assert_contains "$DB_ERR" "2059" "old hash -> 2059"
assert_eq auth "$(classify_mysql_error "$DB_ERR")" "2059 -> auth"
rman_root "DROP USER 'oldpw_t'@'192.168.56.51';"
finish
