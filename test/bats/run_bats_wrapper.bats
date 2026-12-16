#!/usr/bin/env bats
# test/bats/run_bats_wrapper.bats
# 単体テスト: scripts/run-bats.sh（BATSテストスイートの実行ラッパー）の並列数の決定と引数の組み立て
# RDC #244: BATSテストスイートを並列実行して実行時間を短縮する
# （本チケットは開発プロセスの変更で00-REQUIREMENTS-2.0.md未反映のため要件タグは付与しない）
#
# 本物の bats は実行せず、PATH の先頭に置いた偽の bats（受け取った引数を記録するだけ）を使う。
# 検証対象は run-bats.sh の分岐ロジック（並列数の決定・引数の組み立て）であり、bats 自体の
# 並列実行の挙動ではないため、外部コマンドの bats をモックするのは妥当。

REPO_ROOT="$(cd "$BATS_TEST_DIRNAME/../.." && pwd)"
WRAPPER="$REPO_ROOT/scripts/run-bats.sh"

setup() {
  WORK=$(mktemp -d)
  FAKE_BIN="$WORK/bin"
  ARGS_FILE="$WORK/bats_args.txt"
  mkdir -p "$FAKE_BIN"
  cat > "$FAKE_BIN/bats" <<'FAKE'
#!/usr/bin/env bash
printf '%s\n' "$@" > "$BATS_ARGS_FILE"
FAKE
  chmod +x "$FAKE_BIN/bats"
  # GNU parallel が存在する環境を模す（実体は使われない）
  printf '#!/usr/bin/env bash\nexit 0\n' > "$FAKE_BIN/parallel"
  chmod +x "$FAKE_BIN/parallel"
  export BATS_ARGS_FILE="$ARGS_FILE"
}

teardown() {
  rm -rf "$WORK"
}

run_wrapper() {
  (cd "$REPO_ROOT" && PATH="$FAKE_BIN:$PATH" bash "$WRAPPER" "$@")
}

# PATH から parallel を外して実行する（偽の bats・bash・nproc・dirname のみを置く）
run_wrapper_without_parallel() {
  local nobin="$WORK/nobin"
  mkdir -p "$nobin"
  cp "$FAKE_BIN/bats" "$nobin/bats"
  ln -sf "$(command -v bash)" "$nobin/bash"
  ln -sf "$(command -v nproc)" "$nobin/nproc"
  ln -sf "$(command -v dirname)" "$nobin/dirname"
  (cd "$REPO_ROOT" && PATH="$nobin" "$(command -v bash)" "$WRAPPER" "$@")
}

recorded_args() {
  cat "$ARGS_FILE"
}

@test "RDC_BATS_JOBS=3 のとき bats に --jobs 3 を渡す" {
  RDC_BATS_JOBS=3 run run_wrapper
  [ "$status" -eq 0 ]
  recorded_args | grep -qx -- "--jobs"
  recorded_args | grep -qx "3"
}

@test "RDC_BATS_JOBS=1 のとき --jobs を渡さず、従来どおりの引数で実行する" {
  RDC_BATS_JOBS=1 run run_wrapper
  [ "$status" -eq 0 ]
  ! recorded_args | grep -qx -- "--jobs"
  recorded_args | grep -qx "test/bats"
}

@test "RDC_BATS_JOBS 未指定のとき min(nproc, 4) を並列数にする（1以下なら --jobs を渡さない）" {
  expected=$(nproc)
  [ "$expected" -gt 4 ] && expected=4
  unset RDC_BATS_JOBS
  run run_wrapper
  [ "$status" -eq 0 ]
  if [ "$expected" -ge 2 ]; then
    recorded_args | grep -qx -- "--jobs"
    recorded_args | grep -qx "$expected"
  else
    ! recorded_args | grep -qx -- "--jobs"
  fi
}

@test "parallel が無い場合は逐次実行に切り替え、標準エラーに案内を表示して成功する" {
  RDC_BATS_JOBS=3 run run_wrapper_without_parallel
  [ "$status" -eq 0 ]
  ! recorded_args | grep -qx -- "--jobs"
  [[ "$output" == *"parallel"* ]]
}

@test "RDC_BATS_JOBS が正の整数でない場合はエラーで失敗終了し、bats を実行しない（abc）" {
  RDC_BATS_JOBS=abc run run_wrapper
  [ "$status" -ne 0 ]
  [[ "$output" == *"RDC_BATS_JOBS"* ]]
  [ ! -e "$ARGS_FILE" ]
}

@test "RDC_BATS_JOBS が正の整数でない場合はエラーで失敗終了し、bats を実行しない（0）" {
  RDC_BATS_JOBS=0 run run_wrapper
  [ "$status" -ne 0 ]
  [[ "$output" == *"RDC_BATS_JOBS"* ]]
  [ ! -e "$ARGS_FILE" ]
}

@test "RDC_BATS_JOBS が正の整数でない場合はエラーで失敗終了し、bats を実行しない（-1）" {
  RDC_BATS_JOBS=-1 run run_wrapper
  [ "$status" -ne 0 ]
  [[ "$output" == *"RDC_BATS_JOBS"* ]]
  [ ! -e "$ARGS_FILE" ]
}

@test "引数（ファイルパス）が従来どおり bats に渡る（並列指定時も）" {
  RDC_BATS_JOBS=2 run run_wrapper test/bats/rdw_info.bats test/bats/rdw_status.bats
  [ "$status" -eq 0 ]
  recorded_args | grep -qx "test/bats/rdw_info.bats"
  recorded_args | grep -qx "test/bats/rdw_status.bats"
  ! recorded_args | grep -qx "test/bats"
}

@test "既存の環境変数 RPDT_ALLOW_MOCK・RDC_ALLOW_MOCK の export は変わらない" {
  cat > "$FAKE_BIN/bats" <<'FAKE'
#!/usr/bin/env bash
printf '%s %s\n' "${RPDT_ALLOW_MOCK:-}" "${RDC_ALLOW_MOCK:-}" > "$BATS_ARGS_FILE"
FAKE
  RDC_BATS_JOBS=2 run run_wrapper
  [ "$status" -eq 0 ]
  [ "$(recorded_args)" = "1 1" ]
}
