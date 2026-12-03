# M0/M1: native build lane and management lifecycle

Implementation follows `PARITY_HARDWARE_BRINGUP_PLAN.md`. The actual consuming
firmware project, target CPU/libc/toolchain, physical controller and RF region
were not supplied. The host build lane is implemented; cross-target and physical
acceptance remain open. Do not flash the host OTP release as a firmware image.

## M0

- `scripts/build_native_candidate.sh` builds a clean pinned native host release,
  verifies the compiled backend and installed helper, records source manifests,
  toolchain, ELF/loader/dependencies, offline ABI/target info and archive hash.
  It neither opens a serial port nor programs a controller.
- `scripts/verify_native_artifact.py` checks an extracted production helper and
  its Mix manifest against an explicit Rust target, Mix target, ABI and loader.
  Negative tests cover incompatible architecture, loader and manifest. The
  tool does not prove that every firmware library is installed.
- Non-host build paths are separated. Cargo requires a matching configured
  target/sysroot; bindgen and C receive matching target/sysroot settings.
  Wrapper `priv/zwrap_port.manifest` includes target, ABI and SHA-256. The
  compiler and linker must still be configured by the consuming firmware
  project. No cross-toolchain/hardware compatibility claim is made.
- Physical serial locking is nonblocking and exclusive; `--build-info` on
  the helper reports its compiled ABI/target without any radio initialization.

## M1

- **ABI 5:** native NM FSM assigns monotonic helper-scoped operation IDs before
  real submission, including autonomous inclusion. Additive control operations
  17/18/19 provide managed start, ID-specific cancel and active/last reservation
  observation. Result callbacks preserve operation ID, actual status and target
  where available; `management_event` distinguishes active/retired ownership.
  Existing mailbox ABI-4 behavior and scheduling are unchanged. Learn remains
  disabled; no incomplete security/role workflow was enabled by this slice.
- Track serial callbacks for add/remove, set-default, neighbor, network update,
  failed removal/replacement, and remaining return routes with actual echo
  IDs. Progress is not terminal, one-shot pointers clear before dispatch,
  wrong ID cannot release work, and missing callbacks remain busy until safety
  watchdog/definitive helper loss. Stops while seeking a device wait for real
  callback, preserving progress that wins the race. S2 cancellation uses the
  existing abort transition and genuine security outcome. S0 or committed
  radio/probe phases without a verified cancellation contract return busy.
  No claim that the SDK's eight-bit echo is unbounded generation provenance.
- Reset/neighbor timeouts no longer manufacture callbacks or reset the radio
  to clear unresolved ownership. Conflicting NM requests return busy. Raw
  SAPI mutation of owned NM/route/learn/reset callbacks is rejected. Security
  terminal callback observers are one-shot. Native query/NM watchdogs bound
  accepted waits; logical timeout is not native cancellation.
- Grizzly uses managed starts/cancel IDs. It holds a validated terminal result
  through the matching native retirement observation, maps both original and
  stop waiters to that outcome, and preserves raw status/operation facts.
  A stale ID, malformed terminal or missing retirement cannot create success.
  Prompt phases guard key/DSK replies; complete public challenge-option/ID
  contracts and autonomous adoption remain M3 work. The inclusion adapter
  retains original native timeout ownership through prompt acknowledgements.
- Durable `.host-transition` markers protect explicit reset, inclusion,
  exclusion, failed removal and planned shutdown. An uncertain destructive
  operation faults the backend without automatic replay/reopen. Do not delete
  the marker merely to resume; reconcile actual NCP/native/application state.
  Memory-only operation status is helper-scoped; no durable exactly-once claim.
- Successful reset is reconciled by the backend even if its original caller
  timed out: verify reported Home ID against current native identity, refresh
  local ID/capability/role facts, clear application storage/associations only
  on confirmed success, invalidate connection/receiver epochs, then retire.
  Busy/failed reset preserves storage. Directory pauses at reset/shutdown
  boundaries; maintenance is never bypassed. User-defined alternate association
  servers remain caller-owned. Role facts are observed at startup/reset/restart;
  learn/handover identity transition implementation remains M4 work.
- `Grizzly.Backends.Zwrap.stop_native/0`, `start_native/0`, `restart_native/0`
  provide the quiet planned lifecycle: refuse busy or leased work, close
  ingress/SQL, freeze native scheduling, stop helper and observe actual process
  exit before replacement; restart checks the same identity/role and resets
  the helper epoch. Pending requests are not silently purged to make stop ready.
  For unconfirmed shutdown/identity mismatch, fail closed. Normal supervisor
  termination is still an OS process boundary, not a general native shutdown
  API. OTW/programmer/recovery and backups are later milestones.

## Validation so far and limits

Focused strict C serial, node-add and maintenance harnesses passed. Existing
55-case fake-NCP suite passed (1 reduced-build skip) at an intermediate source
checkpoint. Focused actual-helper tests covered managed cancel/retirement,
wrong cancel ID, shutdown busy and actual exit; native Grizzly tests covered
failed reset storage preservation, late successful reset, stale terminal ID,
uncertain destructive-operation fault and planned restart with identity readback.
All intermediate failures are retained in `/tmp/zwrap-lifecycle-validation.M68PZt`.
The final unchanged-source full matrix and host artifact assembly are recorded
in the acceptance section once complete.

Remaining within M1: physical stop/cancellation callback behavior on target SDK,
complete callback audits of currently disabled learn/remote role paths, stronger
wire provenance where the protocol lacks an ID, durable reconciliation of
unknown autonomous results and complete recovery workflows. Current C code
still uses upstream serial protocol retry behavior and bounded echoes; these
are not physical timing/certification guarantees. No new mailbox policy or
runtime fallback. Per the plan, M2–M4 functionality is not implemented here.
