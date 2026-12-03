#!/usr/bin/env bash
# Build an inspectable Linux host candidate; never open a serial port or flash hardware.
set -euo pipefail
ROOT=$(cd "$(dirname "$0")/.." && pwd)
export GRIZZLY_BACKEND=zwrap MIX_ENV=prod
export GRIZZLY_ZWRAP_PATH=$(realpath "${GRIZZLY_ZWRAP_PATH:-$ROOT/../zwrap-rust}")
export ZWAVE_CORE_ROOT=$(realpath "${ZWAVE_CORE_ROOT:-$ROOT/../zipato-zwave-core}")
: "${ARTIFACT_DIR:?Set ARTIFACT_DIR to a new directory outside the source trees}"
OUT=$(realpath -m "$ARTIFACT_DIR")
for repo in "$ROOT" "$GRIZZLY_ZWRAP_PATH" "$ZWAVE_CORE_ROOT"; do
  if [[ "$OUT" == "$repo" || "$OUT" == "$repo/"* ]]; then
    echo 'Artifact path must be outside source trees' >&2; exit 1
  fi
  if [[ -n $(git -C "$repo" status --porcelain) ]]; then
    echo "Commit candidate sources first: $repo" >&2; exit 1
  fi
done
HOST=$(rustc -vV | sed -n 's/^host: //p')
if [[ ${MIX_TARGET:-host} != host || ${CARGO_BUILD_TARGET:-$HOST} != "$HOST" ]]; then
  echo 'Host recipe only. Build the selected target in its firmware project and verify its extracted artifact.' >&2; exit 1
fi
export CARGO_BUILD_TARGET=$HOST
mkdir "$OUT"
MANIFEST="$ROOT/scripts/parity_source_manifest.py"
roots=("$ROOT" "$GRIZZLY_ZWRAP_PATH" "$ZWAVE_CORE_ROOT")
python3 "$MANIFEST" write "$OUT/source-before.json" "${roots[@]}"
finish() {
  result=$?
  trap - EXIT
  set +e
  python3 "$MANIFEST" write "$OUT/source-after.json" "${roots[@]}" || result=1
  python3 "$MANIFEST" verify "$OUT/source-before.json" "$OUT/source-after.json" || result=1
  echo "$result" > "$OUT/exit-status"
  exit "$result"
}
trap finish EXIT
cd "$ROOT"
{ mix --version; rustc -vV; cargo -V; gcc -dumpfullversion; uname -m; } > "$OUT/toolchain.log"
{ mix deps.get; mix compile --warnings-as-errors; mix grizzly.check_build; mix release --overwrite; } > "$OUT/build.log" 2>&1
release="$ROOT/_build/zwrap/prod/rel/grizzly"
helper="$release/lib/zwrap-0.1.0/priv/zwrap_port"
# Check the actual assembled tree, not a dependency's source priv link.
for inactive in muontrap thousand_island beam_notify ctr_drbg; do
  if compgen -G "$release/lib/$inactive-*" >/dev/null; then echo "Inactive dependency $inactive" >&2; exit 1; fi
done
GRIZZLY_BACKEND=zipgateway "$release/bin/grizzly" eval 'unless Grizzly.Backend.name() == :zwrap, do: System.halt(1)' > "$OUT/backend.log" 2>&1
"$helper" --build-info > "$OUT/helper-info.txt"
grep -Fx "abi=5 target=$HOST" "$OUT/helper-info.txt"
# On a native host the local dynamic loader is available. The target verifier
# requires an explicit expected interpreter for firmware artifacts instead.
loader=$(readelf -lW "$helper" | sed -n 's/.*Requesting program interpreter: \([^]]*\)\].*/\1/p')
if [[ -n "$loader" ]]; then test -e "$loader"; else loader=static; fi
python3 "$ROOT/scripts/verify_native_artifact.py" "$helper" --target "$HOST" --loader "$loader" > "$OUT/helper.json"
# Run ldd only on this locally built executable, never an untrusted artifact.
if [[ "$loader" != static ]]; then
  ldd "$helper" > "$OUT/loader.log"
  if grep -q 'not found' "$OUT/loader.log"; then exit 1; fi
fi
tar -C "$(dirname "$release")" -czf "$OUT/grizzly-host.tar.gz" "$(basename "$release")"
(cd "$OUT" && sha256sum grizzly-host.tar.gz > SHA256SUMS)
printf 'Host candidate assembled at %s (physical/target validation still required)\n' "$OUT"
