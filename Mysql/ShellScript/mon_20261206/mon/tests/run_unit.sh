#!/usr/bin/env bash
rc=0
for t in "$(dirname "$0")"/test_*.sh; do
  bash "$t" || rc=1
done
exit $rc
