#!/usr/bin/env bash
set -euo pipefail

# Simple wrapper to run the repository BATS test suite with test helpers in PATH.
#
#   scripts/run-bats.sh [bats-args...]
#
# 並列実行:
#   既定で min(nproc, 4) 並列（bats --jobs N、GNU parallel が必要）で実行する。
#   RDC_BATS_JOBS=<正の整数> で並列数を指定できる。RDC_BATS_JOBS=1 で逐次実行になる。
#   GNU parallel が無い場合は、案内を標準エラーへ表示して逐次実行にする。
DIR="$(cd "$(dirname "${BASH_SOURCE[0]:-$0}")/.." && pwd)"
REPO_ROOT="$DIR"

# Ensure test helpers are available
export PATH="$REPO_ROOT/test/helpers:$PATH"
# Allow mocks for local test runs
export RPDT_ALLOW_MOCK=1
export RDC_ALLOW_MOCK=1

# 並列数を決める（未指定は min(nproc, 4)）
jobs="${RDC_BATS_JOBS:-}"
if [ -z "$jobs" ]; then
  jobs=$(nproc 2>/dev/null || echo 1)
  [ "$jobs" -gt 4 ] && jobs=4
elif ! [[ "$jobs" =~ ^[1-9][0-9]*$ ]]; then
  echo "ERROR: RDC_BATS_JOBS は正の整数で指定してください（指定値: ${jobs}）" >&2
  exit 1
fi

bats_opts=()
if [ "$jobs" -ge 2 ]; then
  if command -v parallel >/dev/null 2>&1; then
    bats_opts=(--jobs "$jobs")
  else
    echo "NOTE: GNU parallel が見つからないため、逐次実行します（並列実行には parallel のインストールが必要です）" >&2
  fi
fi

if [ $# -eq 0 ]; then
  exec bats ${bats_opts[@]+"${bats_opts[@]}"} test/bats
else
  exec bats ${bats_opts[@]+"${bats_opts[@]}"} "$@"
fi
