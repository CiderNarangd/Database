#!/usr/bin/env bash
source "$(dirname "$0")/assert.sh"
fresh_dirs
source "$TESTS_DIR/../lib/common.sh"
mon_load_conf
source "$TESTS_DIR/../lib/alert.sh"
export SLACK_WEBHOOK_URL=""
outbox_count() { cat "$MON_LOG_DIR/slack_outbox.log" 2>/dev/null | grep -c '^----$'; }
outbox() { cat "$MON_LOG_DIR/slack_outbox.log"; }

for t in 0 60; do MON_NOW=$t alert_eval h 1.1.1.1 sys_down CRITICAL 3 "시스템 다운" "TCP 무응답"; done
assert_eq 0 "$(outbox_count)" "no alert before NEED"
MON_NOW=120 alert_eval h 1.1.1.1 sys_down CRITICAL 3 "시스템 다운" "TCP 무응답"
assert_eq 1 "$(outbox_count)" "fire at 3rd"
assert_contains "$(outbox)" ":red_circle: [CRITICAL] 시스템 다운 - h (1.1.1.1)" "fire format"
assert_contains "$(outbox)" "TCP 무응답 | " "detail line"
MON_NOW=180 alert_eval h 1.1.1.1 sys_down CRITICAL 3 "시스템 다운" "x"
assert_eq 1 "$(outbox_count)" "no repeat"
MON_NOW=3720 alert_eval h 1.1.1.1 sys_down CRITICAL 3 "시스템 다운" "x"
assert_eq 2 "$(outbox_count)" "remind after 3600"
assert_contains "$(tail -3 "$MON_LOG_DIR/slack_outbox.log")" "(지속) :red_circle:" "remind prefix"
MON_NOW=3780 alert_eval h 1.1.1.1 sys_down OK 3 "시스템 다운" ""
assert_eq 3 "$(outbox_count)" "recover"
assert_contains "$(tail -3 "$MON_LOG_DIR/slack_outbox.log")" ":large_green_circle: [복구] 시스템 다운 - h (1.1.1.1)" "recover format"
MON_NOW=3840 alert_eval h 1.1.1.1 sys_down OK 3 "시스템 다운" ""
assert_eq 3 "$(outbox_count)" "ok stays quiet"

# interrupted streak resets consec
fresh_dirs
MON_NOW=0 alert_eval h 1.1.1.1 cpu WARNING 2 "CPU" "95%"
MON_NOW=60 alert_eval h 1.1.1.1 cpu OK 2 "CPU" ""
MON_NOW=120 alert_eval h 1.1.1.1 cpu WARNING 2 "CPU" "95%"
assert_eq 0 "$(outbox_count)" "streak broken by OK"

fresh_dirs
MON_NOW=0  alert_eval h 1.1.1.1 "disk:/u01" WARNING 1 "디스크" "86%"
MON_NOW=60 alert_eval h 1.1.1.1 "disk:/u01" CRITICAL 1 "디스크" "96%"
assert_eq 2 "$(outbox_count)" "escalation notifies immediately"
assert_contains "$(tail -3 "$MON_LOG_DIR/slack_outbox.log")" "[CRITICAL] 디스크" "escalated severity"
# I2: rule_key must be injective
assert_eq "disk_3a_2fu01_2fapp" "$(rule_key 'disk:/u01/app')" "rule_key encodes"
assert_eq "disk_3a_2f" "$(rule_key 'disk:/')" "rule_key root"
[[ "$(rule_key 'disk:/data-1')" != "$(rule_key 'disk:/data_1')" ]]; assert_eq 0 $? "rule_key data-1 vs data_1 differ"
[[ "$(rule_key 'disk:/u01/app')" != "$(rule_key 'disk:/u01_app')" ]]; assert_eq 0 $? "rule_key u01/app vs u01_app differ"

# A안: holder/db(SIG)가 바뀌면 즉시, 같은 SIG에 새 대기 세션만 늘면 LOCK_REALERT_SEC(600) 간격
fresh_dirs
MON_NOW=0   alert_lock h 1.1.1.1 "10" "shop|12" "d"
MON_NOW=60  alert_lock h 1.1.1.1 "10" "shop|12" "d"
assert_eq 1 "$(outbox_count)" "lock same id once"
MON_NOW=120 alert_lock h 1.1.1.1 "10 17" "shop|12" "d"
assert_eq 1 "$(outbox_count)" "new waiter same holder within 600s: no realert"
MON_NOW=600 alert_lock h 1.1.1.1 "10 17 18" "shop|12" "d"
assert_eq 2 "$(outbox_count)" "new waiter same holder after 600s: realert"
MON_NOW=660 alert_lock h 1.1.1.1 "10 17 18" "shop|12" "d"
assert_eq 2 "$(outbox_count)" "no new waiter: quiet"
MON_NOW=720 alert_lock h 1.1.1.1 "10 17 18" "shop|99" "d"
assert_eq 3 "$(outbox_count)" "holder changed: immediate realert"
MON_NOW=780 alert_lock h 1.1.1.1 "" "" ""
assert_eq 4 "$(outbox_count)" "lock recover"
assert_eq 4 "$(wc -l < "$MON_STATE_DIR/pending_alerts.tsv")" "pending alerts one row per alert"
assert_eq 6 "$(awk -F'\t' '{print NF}' "$MON_STATE_DIR/pending_alerts.tsv" | sort -u)" "pending alerts 6 fields"

assert_eq '{\"a\\b\"}\n\tx' "$(json_escape $'{"a\\b"}\n\tx')" "json_escape"
# I3: other control chars must be \u00XX
assert_eq 'a\u0001b\u001bc' "$(json_escape $'a\x01b\x1bc')" "json_escape control chars"
# I3: failed webhook is queued and retried
fresh_dirs
SLACK_WEBHOOK_URL=http://127.0.0.1:9/hook slack_send $'msg1\nline2'
assert_eq 1 "$(wc -l < "$MON_STATE_DIR/slack_retry.tsv")" "failed send queued"
assert_eq 0 "$(outbox_count)" "nothing in outbox yet"
SLACK_WEBHOOK_URL=http://127.0.0.1:9/hook slack_retry_flush
assert_eq 1 "$(wc -l < "$MON_STATE_DIR/slack_retry.tsv")" "still queued while webhook down"
SLACK_WEBHOOK_URL="" slack_retry_flush
assert_eq 1 "$(outbox_count)" "retry delivered"
assert_contains "$(outbox)" $'msg1\nline2' "retry keeps newlines"
assert_eq 0 "$(stat -c %s "$MON_STATE_DIR/slack_retry.tsv")" "retry queue emptied"
finish
