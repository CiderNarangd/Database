#!/usr/bin/env bash

tcp_probe() {
  local err rc
  err=$(timeout "$TCP_TIMEOUT" bash -c "</dev/tcp/$1/$2" 2>&1)
  rc=$?
  classify_tcp "$rc" "$err"
}

# refused(RST)만 커널이 응답한 것으로 본다. No route to host / Network unreachable은
# ARP 실패나 ICMP unreachable이라 대상이 없다는 뜻이다(전원 OFF가 이렇게 보인다).
classify_tcp() {
  case $1 in
    0) echo open ;;
    124) echo timeout ;;
    *) [[ $2 == *"Connection refused"* ]] && echo refused || echo unreach ;;
  esac
}

os_alive() { [[ $1 == open || $1 == refused || $2 == open || $2 == refused ]]; }

ssh_opts_for() {
  printf '%s\n' -o "ConnectTimeout=$SSH_CONNECT_TIMEOUT" -o StrictHostKeyChecking=no \
    -o UserKnownHostsFile=/dev/null -o LogLevel=ERROR
  [[ -z $SSH_PASS ]] && printf '%s\n' -o BatchMode=yes
  [[ $SSH_LEGACY_OPTS == 1 ]] || return 0
  case $1 in
    4|5) printf '%s\n' \
      -o KexAlgorithms=+diffie-hellman-group1-sha1,diffie-hellman-group14-sha1 \
      -o HostKeyAlgorithms=+ssh-rsa -o PubkeyAcceptedAlgorithms=+ssh-rsa \
      -o Ciphers=+aes128-cbc,3des-cbc ;;
  esac
}

ssh_collect() {
  local ip=$1 osver=$2 opts
  mapfile -t opts < <(ssh_opts_for "$osver")
  local cmd='echo @@STAT; cat /proc/stat; echo @@MEM; cat /proc/meminfo; echo @@LOAD; cat /proc/loadavg; echo @@DF; df -P -l -x tmpfs -x devtmpfs -x iso9660'
  if [[ -n $SSH_PASS ]]; then
    timeout "$REMOTE_TIMEOUT" sshpass -p "$SSH_PASS" ssh "${opts[@]}" "$SSH_USER@$ip" "$cmd"
  else
    timeout "$REMOTE_TIMEOUT" ssh "${opts[@]}" "$SSH_USER@$ip" "$cmd"
  fi
}

split_section() {
  awk -v want="@@$1" '/^@@/ { on = ($0 == want); next } on'
}
