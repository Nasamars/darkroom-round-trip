#!/bin/zsh
# Baseline gate: run every existing test suite. Exit non-zero on the first failure.
set -euo pipefail
root="${0:A:h:h}"
cd "$root"

ran=0
if [[ -f Package.swift ]]; then
  echo "[baseline] swift test -Xswiftc -warnings-as-errors"
  swift test -Xswiftc -warnings-as-errors
  ran=1
fi

python_tests=(Tests/**/test_*.py(N))
if (( ${#python_tests} > 0 )); then
  echo "[baseline] python3 -m unittest discover -s Tests -p 'test_*.py'"
  python3 -m unittest discover -s Tests -p 'test_*.py'
  ran=1
fi

if (( ran == 0 )); then
  echo "[baseline] no test suites yet (no Package.swift, no Python tests): baseline is trivially green"
fi
echo "[baseline] green"
