# Receive pipeline implementation report

> Commit checkpoint: This is a historical planning/validation record. The
> implementation is now committed; see [PARITY_COMMIT_CHECKPOINT.md](PARITY_COMMIT_CHECKPOINT.md)
> for commit order, companion ABI dependencies and evidence limits. Base HEADs,
> dirty-tree manifests and "no commits" statements below describe their capture
> time, not the current checkout.

Scope: `PARITY_RECEIVE_SLICE_PLAN.md`, findings R3/R4/R8. This is a follow-on to
the previously accepted R1/R2/R5/R7 repair, not completion of feature parity.
All changes remain uncommitted; the three original base HEADs are unchanged.
Earlier manifests identify the earlier slice, not these new source bytes.

## Implemented

- ABI 3 copies actual RF `ts_param_t` IDs/endpoints/scheme/flags plus native
  source/controller security flags to bounded Rust-owned events. The RF bridge
  no longer round-trips identities through IP addresses: the controller's LAN
  alias has a zero suffix, which is not its node ID. Callback storage remains
  2,048 bytes. Short common/CRC16 wrappers are checked before parsing.
- Added `SendDataApplWithOptions` and `Zwrap.send_data_appl_with_options/5` for
  explicit endpoint/security/low-power replies, retaining automatic sends.
  One Rust owner thread still owns all C calls and copied deferred inputs.
  There are now 36 public functions and 22 callback variants.
- One supervised Elixir receive worker replaces native unsolicited action tasks
  and the state-inequality routing heuristic. Backend admission is bounded at
  128 frames and never synchronously waits for the worker. Multi Command framing
  is completely validated before its children can cause effects; limits are
  2,048 bytes, 64 leaves and four levels. Children reach request correlation,
  sessions, wake policy and local handlers in order.
- Native request correlation is explicit through optional `matches_command?/2`
  callbacks. Empty aggregate fragments are consumed even with unchanged state.
  Custom native handlers missing the callback fail before transmission. Legacy
  ZIPGateway handler semantics and legacy Supervision defaults are unchanged.
- Authorization applies before decoding/dispatch, including wrapped management
  classes and duplicate Supervision replies. Protected application commands
  require the highest common native security scheme. Always-nonsecure discovery
  has an explicit exception. Missing/invalid/foreign/non-root context fails closed.
- Native synchronous Supervision returns No Support for unimplemented actuators
  or supervised GETs, Fail on failed execution, and Success after actual handling.
  Latest-session history is keyed by full source ID/endpoint/security context.
  Duplicates do not repeat mutations; singlecast multicast-follow-up reports the
  recorded outcome. Group traffic receives no local reply. At 1,024 tracked peers,
  new peers fail closed instead of evicting execution history. History is volatile,
  not durable exactly-once processing across restarts.
- Default native NIF claims for unimplemented Z-Wave Plus/Application Status
  handlers were removed. Version answers use conservative implemented transport
  versions, not the codec inventory. Full application NIF/Version negotiation and
  complete local association command-class conformance remain open.

## Evidence and validation

Initial targeted tests passed: 47 deterministic native tests, 58 wrapper tests,
and four real-helper Grizzly integration tests. The latter cover controllers 1
and 7, endpoint-3 Multi Command request/notification routing and a genuine native
endpoint/security-preserving reply observation, plus an S2-authenticated LR frame
from node 310 to controller 7. Rust tests cover owned metadata and scalar option
validation. The strict host-bounds sanitizer harness covers exact callback capacity
and malformed header/options input.

Preserved failed attempts under `/tmp/zwrap-receive-validation`: initial fake
fixture events lacked the newly required context; first native handoff derived
controller destination 0 from its LAN alias (fixed by direct RF handoff); one
wrapper run lacked the Python crypto virtualenv. The first full matrix then
found a missing Rust `unsafe` block in the new union-mutation test; that test was
corrected before rerunning the complete matrix. These are not accepted results.

The complete unchanged-source matrix **passed**, exit status `0`, under
`/tmp/zwrap-receive-validation/final-matrix`. It records toolchains, branch/base
revisions, dirty source hashes, before/after manifests and individual logs:

| Validation | Result |
| --- | --- |
| Six strict C ASan/UBSan harnesses, node-add regression, legacy Serial API compile | Passed |
| Normal fake-NCP integration | 29 tests, zero failures, one reduced-node-build skip |
| Address-only ASan fake-NCP integration | 29 tests, zero failures, same skip |
| Rust tests / strict Clippy / formatting | 36 tests, passed |
| Wrapper, including native integration | 58 tests, zero failures |
| Native Grizzly, including real-helper workflows | 64 tests, zero failures |
| Legacy Grizzly | 1,184 tests + 53 doctests, zero failures, six exclusions |
| Both warning-as-error production builds and host releases | Passed |
| Backend/dependency/artifact isolation and stale-artifact repair | Passed |
| Formatting, strict Credo and whitespace guards | Passed |

Reproduce from Grizzly with the sibling roots exported and a Python environment
containing `cryptography` on PATH:

```sh
ARTIFACT_DIR=/tmp/another-receive-validation PARITY_FULL_ASAN=1 scripts/validate_parity.sh
```

After acceptance, only documentation was updated. The documentation checkpoint
`/tmp/zwrap-receive-validation/checkpoint-after-docs.json` is compared against the
accepted manifest to ensure every non-document source byte remains unchanged.
User-owned `mise.toml`/`mise.lock` are preserved; no commits were created.

## Remaining gates

R6/R9 awake/lease/classification/fairness policy, R10 LR SmartStart metadata,
remaining management/directory/provisioning/lifecycle/role workflows, full
application NIF contracts, intermediate Supervision Working/timing behavior,
OTA/OTW, recovery and remaining native audits are not closed by this slice.
Physical-radio, certification, ARM/Nerves and firmware-recovery acceptance remain
unperformed. The independently documented full-stack UBSan startup signed-shift
issue remains outside this work. Host-green does not authorize production or
ZIPGateway retirement.
