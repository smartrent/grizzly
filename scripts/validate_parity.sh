#!/usr/bin/env bash
# Host validation only. Does not claim physical-radio or Nerves acceptance.
set -euo pipefail
ROOT=$(cd "$(dirname "$0")/.." && pwd)
export ZWAVE_CORE_ROOT=${ZWAVE_CORE_ROOT:-"$ROOT/../zipato-zwave-core"}
export GRIZZLY_ZWRAP_PATH=${GRIZZLY_ZWRAP_PATH:-"$ROOT/../zwrap-rust"}
ZWAVE_CORE_ROOT=$(realpath "$ZWAVE_CORE_ROOT")
GRIZZLY_ZWRAP_PATH=$(realpath "$GRIZZLY_ZWRAP_PATH")
export ZWAVE_CORE_ROOT GRIZZLY_ZWRAP_PATH
OUT=${ARTIFACT_DIR:-/tmp/zwrap-parity-validation}
mkdir -p "$OUT"
OUT=$(realpath "$OUT")
for root in "$ROOT" "$GRIZZLY_ZWRAP_PATH" "$ZWAVE_CORE_ROOT"; do
  if [[ "$OUT" == "$root" || "$OUT" == "$root/"* ]]; then
    echo 'ARTIFACT_DIR must be outside the source checkouts' >&2
    exit 1
  fi
done
rm -f "$OUT/source-manifest.json" "$OUT/exit-status"
printf 'preflight\n' > "$OUT/current-check"
MANIFEST="$ROOT/scripts/parity_source_manifest.py"
python3 "$MANIFEST" write "$OUT/source-manifest-before.json" "$ROOT" "$GRIZZLY_ZWRAP_PATH" "$ZWAVE_CORE_ROOT"
finish() {
  status=$?
  trap - EXIT
  set +e
  python3 "$MANIFEST" write "$OUT/source-manifest-after.json" "$ROOT" "$GRIZZLY_ZWRAP_PATH" "$ZWAVE_CORE_ROOT"
  snapshot_status=$?
  python3 "$MANIFEST" verify "$OUT/source-manifest-before.json" "$OUT/source-manifest-after.json"
  verify_status=$?
  if (( snapshot_status != 0 || verify_status != 0 )); then status=1; fi
  printf '%s\n' "$status" > "$OUT/exit-status"
  if (( status == 0 )); then
    cp "$OUT/source-manifest-after.json" "$OUT/source-manifest.json"
    printf 'Host validation passed. Logs and manifests: %s\n' "$OUT"
  else
    printf 'Validation failed; logs and before/after manifests retained: %s\n' "$OUT" >&2
  fi
  exit "$status"
}
trap finish EXIT
for tool in gcc make cargo rustc mix; do command -v "$tool" >/dev/null; done
python3 -c 'import cryptography' || { echo 'Activate a Python environment with cryptography installed' >&2; exit 1; }
run() {
  local name=$1; shift
  printf 'Running %s\n' "$name"
  printf '%s\n' "$name" > "$OUT/current-check"
  if ! "$@" >"$OUT/$name.log" 2>&1; then
    tail -80 "$OUT/$name.log"
    return 1
  fi
}
run toolchain bash -c 'python3 -c "import sys, cryptography; print(sys.version); print(cryptography.__version__)"; mix --version; rustc -vV; cargo --version; gcc -dumpfullversion'
run source-manifest-tests python3 "$ROOT/scripts/test_parity_source_manifest.py"
run native-artifact-tests python3 "$ROOT/scripts/test_verify_native_artifact.py"
cd "$ZWAVE_CORE_ROOT"
run c-sanitizers make test-host-bounds
run c-tx-sanitizers make test-host-tx
run c-maintenance-sanitizers make test-host-maintenance
run c-serial-sanitizers make test-host-serial
run c-directory-persistence-sanitizers make test-host-directory-persistence
run c-suc-sanitizers make test-host-suc
run c-init-settings-sanitizers make test-host-init-settings
run c-node-list-sanitizers make test-node-list-reports CC=gcc
run c-node-list-reduced-sanitizers make test-node-list-reports CC=gcc BUILD_DIR=build/node-list-reduced EXTRA_CFLAGS="-DZW_MAX_NODES=310 -DSPAN_TABLE_SIZE=50 -DMPAN_TABLE_SIZE=50"
run c-mailbox-sanitizers make test-mailbox CC=gcc
run c-mailbox-reduced-sanitizers make test-mailbox CC=gcc BUILD_DIR=build/mailbox-reduced EXTRA_CFLAGS="-DZW_MAX_NODES=310 -DSPAN_TABLE_SIZE=50 -DMPAN_TABLE_SIZE=50"
run c-node-add-sanitizers make test-node-add-reports CC=gcc
run c-legacy-compile make CC=gcc BUILD_DIR=build/legacy-check build/legacy-check/src/serialapi/Serialapi.c.o
run core-integration env FAKE_NCP_ARTIFACT_DIR="$OUT/core-integration-artifacts" make test-fake-ncp CC=gcc
run core-max-nodes env FAKE_NCP_ARTIFACT_DIR="$OUT/core-max-nodes-artifacts" make test-max-nodes CC=gcc
if [[ "${PARITY_FULL_ASAN:-0}" == 1 ]]; then
  run core-integration-asan env FAKE_NCP_ARTIFACT_DIR="$OUT/core-integration-asan-artifacts" make test-fake-ncp-asan CC=gcc
fi
run core-diff git -c core.whitespace=blank-at-eol,blank-at-eof,space-before-tab,cr-at-eol diff --check
cd "$GRIZZLY_ZWRAP_PATH"
run rust-format cargo fmt --manifest-path native/zwrap_port/Cargo.toml -- --check
run rust-tests cargo test --locked --manifest-path native/zwrap_port/Cargo.toml
run clippy cargo clippy --locked --manifest-path native/zwrap_port/Cargo.toml --all-targets -- -D warnings
run wrapper-format mix format --check-formatted
run wrapper-tests mix test --include integration
run wrapper-diff git diff --check
cd "$ROOT"
run zipgateway-deps env GRIZZLY_BACKEND=zipgateway mix deps.get
run zipgateway-tests env GRIZZLY_BACKEND=zipgateway mix test
run grizzly-format mix format --check-formatted
run credo env GRIZZLY_BACKEND=zipgateway mix credo --strict
run zwrap-deps env GRIZZLY_BACKEND=zwrap mix deps.get
run zwrap-tests env GRIZZLY_BACKEND=zwrap mix test --include zwrap_integration
run production-builds scripts/check_backend_builds.sh
run consumer-builds bash scripts/check_consumer_builds.sh
run grizzly-diff git diff --check
