#!/usr/bin/env bash

# /proc/stat cpu 행: user nice system idle iowait irq softirq [steal guest guest_nice]
# guest 계열은 user에 이미 포함되므로 steal(9번째 필드)까지만 합산한다.
cpu_pct() {
  [[ -z $1 ]] && { echo "NULL NULL"; return; }
  awk -v p="$1" -v c="$2" 'BEGIN {
    np = split(p, a); nc = split(c, b)
    n = (np < nc ? np : nc); if (n > 9) n = 9
    for (i = 2; i <= n; i++) total += b[i] - a[i]
    idle = b[5] - a[5]; iow = (n >= 6) ? b[6] - a[6] : 0
    if (total <= 0) { print "NULL NULL"; exit }
    printf "%.1f %.1f\n", (total - idle - iow) * 100 / total, iow * 100 / total
  }'
}

mem_stats() {
  awk '{ v[$1] = $2 }
    END {
      total = v["MemTotal:"]
      avail = ("MemAvailable:" in v) ? v["MemAvailable:"] : v["MemFree:"] + v["Buffers:"] + v["Cached:"]
      printf "%d %.1f %d\n", total / 1024, (total - avail) * 100 / total, (v["SwapTotal:"] - v["SwapFree:"]) / 1024
    }'
}

load_stats() { awk '{ print $1, $2 }'; }

disk_rows() {
  awk 'NR > 1 && $1 !~ /^(tmpfs|devtmpfs|none|udev|shm)$/ {
    pct = $5; sub(/%/, "", pct)
    printf "%s\t%d\t%d\t%s\n", $6, $2 / 1024, $3 / 1024, pct
  }'
}
