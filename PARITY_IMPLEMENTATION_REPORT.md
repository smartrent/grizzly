# Cross-repository parity implementation report

> Commit checkpoint: This is a historical planning/validation record. The
> implementation is now committed; see [PARITY_COMMIT_CHECKPOINT.md](PARITY_COMMIT_CHECKPOINT.md)
> for commit order, companion ABI dependencies and evidence limits. Base HEADs,
> dirty-tree manifests and "no commits" statements below describe their capture
> time, not the current checkout.

> **Current native mailbox/history checkpoint:** the real upstream
> `origin/SRDC-6988-EU_LR` commit chain now precedes all distinct local core
> commits. The Elixir mailbox is removed, and the wrapper/core use ABI 4.
> See `PARITY_NATIVE_MAILBOX_MIGRATION_REPORT.md`. Sections below are historical
> for their validation-time source, including the parked application slice.

## Status

This is a **partial implementation**, not completion of the entire plan.
The worktrees are suitable for continued development, not production rollout.
Unfinished software is listed below; it is not merely waiting for hardware.
ZIPGateway retirement has not been authorized or performed.

Plan: `PARITY_IMPLEMENTATION_PLAN.md`. The same plan and this report are copied
into all three worktrees. The Grizzly copies are canonical.

## Upstream mailbox/rebase — accepted host checkpoint

`PARITY_NATIVE_MAILBOX_MIGRATION_REPORT.md` records the accepted final full
host matrix, failed reduced-node inventory reproduction and repair, and exact
tested revisions. All 11 strict C sanitizer runs, normal/address-only-ASan
fake-NCP (55 discovered each, one reduced-build skip), two reduced-node
controller integrations, 37 Rust tests, 62 wrapper tests, 72 native Grizzly
tests and 1,192 legacy tests + 53 doctests passed as recorded there. Both
compiled production releases passed. The upstream native mailbox is the sole
scheduler; the Elixir-owned mailbox sections below remain historical. The core
branch retains actual `origin/SRDC-6988-EU_LR` ancestry. This closes the current
migration host-validation gate, not the rest of task parity or RF/target gates.

## Controller application capabilities — current working tree

See `PARITY_APPLICATION_SLICE_PLAN.md` and `PARITY_APPLICATION_SLICE_REPORT.md`.
The bounded C15/C17/P13 follow-on adds checked normal PAN NIF publication and
inspection, a fixed host Version v1 / explicit Manufacturer Specific v1 profile,
local/RF query consistency, and corrected association report/mutation semantics.
Z-Wave Plus, full association advertisement and asynchronous Supervision remain
open. No ABI-layout/store-format or backend-selection change. The preceding
reliability slice is now committed (Grizzly 84217a6, wrapper 70fc643, core
6f4a3ec); validation-time details below remain historical.

## SmartStart/S2 reliability follow-on — committed checkpoint

See `PARITY_RELIABILITY_SLICE_PLAN.md` and `PARITY_RELIABILITY_SLICE_REPORT.md`.
This slice fixes a captured LR timeout caused by simulator S2 sender-sequence
reuse, adds busy-before-reset admission, generation-scoped SmartStart timers,
peer-close handling and retained per-test evidence. Deterministic regressions
establish these causes; unavailable historical failure logs cannot all be
attributed or waived. No
ABI/store-format change or full lifecycle/SmartStart acceptance is implied.
Validation status and retained failures are recorded in the slice report.

## Provisioning identity follow-on — latest working tree

See `PARITY_PROVISIONING_SLICE_PLAN.md` and `PARITY_PROVISIONING_SLICE_REPORT.md`
for R10's shared codec/native report fixes, accepted host matrix and retained
standalone LR/S2 failure evidence. No native ABI
change or full SmartStart/provisioning task acceptance is implied. The independent
intermittent SmartStart reliability concern remains open.

## Mailbox policy follow-on — latest working tree

See `PARITY_MAILBOX_SLICE_PLAN.md` and `PARITY_MAILBOX_SLICE_REPORT.md` for R6/R9
implementation, accepted host matrix and unresolved intermittent SmartStart
failure. Earlier accepted manifests identify
their respective slices, not the latest changed source. Feature/task parity and
production/target/radio acceptance remain incomplete.

## Receive pipeline follow-on — latest working tree

See `PARITY_RECEIVE_SLICE_PLAN.md` and `PARITY_RECEIVE_SLICE_REPORT.md` for the
R3/R4/R8 implementation and its accepted host-validation results. This follow-on changes
the earlier tested bytes and requires ABI 3. Earlier accepted manifests remain
historical evidence for the R1/R2/R5/R7 baseline, not acceptance of this new slice.

## Review remediation slice — implemented and host-validated

This section records the current `zwrap-experimental` working-tree changes in
Grizzly (`a40edde` base), wrapper (`523de1a` base), and core (`d486eef` base).
No implementation commits were created by this execution. Exact tested bytes,
base revisions, branch names and dirty status are recorded in the validation
manifests; the older worktree/commit descriptions below remain historical.
Grizzly's plan/report are canonical. See `PARITY_NEXT_SLICE_PLAN.md` for scope
and Grizzly's `docs/zwrap-code-review.md` for finding definitions.

### Implemented corrections

- **R2 / S1:** both Serial API variants use one checked 0x49 cursor decoder.
  It validates negotiated node-ID width, complete variant headers, remaining
  input, destination capacity and non-narrowing SmartStart lengths before
  copying/publishing. Included-NIF parsing reads node then length correctly.
  Exact-size truncation tests cover ordinary, classic/LR SmartStart and
  included-NIF callbacks, capacity boundaries and BYTE-addition overflow.
  The new production-dispatch regression fails under ASan before the fix.
- **R7 / S2:** `Zwrap.get_node_info/2,3` wraps the existing core API, preserving
  acceptance versus completion and native NM serialization. Its event copies
  the borrowed CC stream while the callback is live, validates the 246-byte
  producer bound (256-byte NM report minus its statically checked 10-byte
  header), and preserves actual ID, status/code, age nibble, protocol bytes,
  wire key mask, device classes and extended/security markers. All **35 distinct
  core functions and 22 callback variants** pass the wrapper inventory guards.
  Negative RF/LR fixtures now explicitly disable capabilities instead of
  depending on simulator defaults. Tests exercise IDs 1/7, cached/unknown/
  not-responding/refresh reports, caller death, busy ownership and eventual
  maintenance availability after the remaining native work drains.
- **R1 / S3:** Grizzly validates the real inclusion byte-list contract with a
  bounded proper-list check, decodes existing scalar/CC fields directly, and
  no longer constructs/reparses an artificial binary node-info frame.
  Malformed terminal events produce a bounded typed diagnostic, keep unresolved
  native ownership reserved, and do not crash or fabricate success. Empty-list
  failures, security failures, late/duplicate and no-pending reports are tested.
  Actual Rust-helper/fake-NCP tests cover explicit classic completion and
  autonomous LR completion with controller ID 7; autonomous events remain
  observations, not full Grizzly SmartStart adoption.
- **R5 / S4:** the native sync/async calling edge stamps one monotonic deadline.
  Connection, mailbox, retries and backend admission preserve/check that value;
  timer messages carry the logical deadline to reject stale generations.
  Zero/expired admission reports timeout, not NACK/retry. Deterministic tests
  cover delayed initial dispatch/classification, wake-before-expiry ordering,
  retries, remaining budget, local-controller admission and stale messages.
  Previously accepted native work remains owned; expiry is not RF cancellation.

Validation also exposed fixture assumptions. S2 fake-device authenticated data
now uses the configured controller ID rather than node 1. Tests wait for actual
native idle rather than treating initialization/RD-finished observations as
quiescence. The JSON example's `idle` command calls the existing core operation
14; no new native operation or test-only production port API was introduced.
The new wrapper tests explicitly stop the helper while the fake NCP is still
owned by the test, rather than allowing fixture teardown to race native logs.
These changes do not complete production readiness, reset or helper lifecycle.

### Observed validation results

Final complete run:
`PARITY_FULL_ASAN=1 scripts/validate_parity.sh`, with an activated Python
`cryptography` environment and the actual adjacent source checkouts.

- Core: all six host ASan/UBSan harnesses passed with fatal assertions and
  nonrecovering sanitizers; node-add reports passed under the same strict host
  policy; the unused legacy Serial API translation unit compiles.
- Core full normal and address-only ASan fake-NCP suites: **29 tests each,
  zero failures, one reduced-node-build test skipped**. Classic/US-LR/EU-LR,
  empty-NIF removal/re-inclusion and node-info workflows all ran. The separate
  max-node build was not rerun by this slice.
- Rust: **34 unit tests passed**; formatting and strict Clippy passed.
- Wrapper: **57 tests passed**, including the actual helper/fake NCP.
- Grizzly native: **52 tests passed**, including real-helper inclusion and
  deadline regressions.
- Grizzly ZIPGateway: **53 doctests, 1,184 tests passed**, six exclusions retained.
- Both production warning-as-error builds and assembled host releases passed
  source/dependency/artifact isolation, stale-artifact repair, fixed backend
  selection and missing-cross-target rejection checks.
- Grizzly formatting, strict Credo and whitespace checks passed. Source-manifest
  unit tests passed; before/after source identity verification passed.

Logs, toolchain versions, exit status and exact tested manifests are retained at
`/tmp/zwrap-slice-validation/final-matrix`. The three base HEADs were unchanged
through that run; working-tree hashes identify the actual implementation.
Only documentation/checkpoint copies were updated after that accepted run.

Earlier attempts are retained, not silently retried as successes: the optional
ASan suite had an EU SmartStart timeout, and another normal run had an LR
SmartStart timeout. The isolated EU ASan rerun passed. After strengthening the
startup idle precondition, the final complete normal and ASan suites both
passed. A new wrapper test also initially assumed immediate global maintenance
availability after one report; it now waits boundedly for genuine native drain.
This is not a claim that every possible simulator/S2 timing issue is eliminated.

The validation script now uses current sibling defaults, checks Python crypto
prerequisites, includes all six strict harnesses and full native workflows,
retains manifests on failure, and rejects source/branch movement during a run.
Set `PARITY_FULL_ASAN=1` for full address-only integration. That is still **not**
whole-stack UBSan certification; the previously documented startup signed-shift
finding and broader native audits are not closed by this slice.

### Remaining gates

R1/R2/R5/R7 are resolved within the defined host slice. R3/R4/R6/R8/R9/R10 remain
open: RX security/addressing context, truthful Supervision execution,
wrapper-aware receive routing, physical awake windows/leases, classification
refresh and LR provisioning semantics. C09/P01/P06/P09/P11 and their packages
remain partial/open. No additional state-changing RF handler was enabled.
Production readiness still needs a stronger lifecycle model; initial helper
success alone does not prove new NM work can start safely. Secure learn, complete
SmartStart workflows, cancellation, OTA/OTW, writer/callback audits, recovery,
physical radio/certification and ARM/Nerves deployment remain unverified.


## Worktrees and preservation

Implementation is checkpointed as reviewable commits on `feature/task-parity`.
The worktrees retain these original baselines:

- `../zipato-zwave-core-parity`, based on `c84b752`.
- `../zipato-zwrap-parity`, based on `3bcc559`.
- `../grizzly-parity`, based on `2b25e33`, plus the previous prototype.

The original core, wrapper and Grizzly checkouts were not edited. The existing
`grizzly-zwrap` prototype was copied, not moved or modified by this execution.
No runtime fallback, deployed backend conversion or native mailbox was added.

## Implemented foundations

### Build contract — WP01 host acceptance complete

- `GRIZZLY_BACKEND=zipgateway|zwrap` selects source files and dependencies
  before
  compilation. Invalid selectors and conflicting application configuration fail.
- Shared sync/async calling facades select one process implementation. Backend
  supervision and inspection no longer reference inactive backend modules.
- Native builds exclude gateway/controller/socket processes, MuonTrap,
  ThousandIsland, BEAMNotify, ctr_drbg and legacy certificates/scripts. Legacy
  builds exclude Zwrap and its native process modules/toolchain.
- Shared Z-Wave command codecs remain intentionally available in both profiles;
  keeping a codec is not starting or packaging the other controller stack.
- The compiler prunes stale inactive BEAMs and application inventories, without
  deleting private files through source symlinks. The helper executable and its
  SHA-256/target/environment manifest belong to the dependency application
  build,
  not a shared source `priv` directory. Cargo caches are scoped by Mix
  target/env.
- Both production applications and actual host OTP releases were assembled and
  checked. Tests inject stale modules/assets before rebuilding. Changing the
  selector environment when running either release does not switch its backend.
- Native tests live under `test_native`; the legacy suite no longer compiles or
  skips native-only tests. All existing legacy test files are preserved.
- `scripts/check_backend_builds.sh` reproduces artifact/release checks. Missing
  `CARGO_BUILD_TARGET` for non-host Mix targets fails rather than shipping a
  host
  helper. Actual ARM/Nerves deployment remains unverified.

### Native safety, ABI and verified initialization

- Bounded unsolicited callback storage replaces the unsafe 64-byte copy.
  Lengths are 16-bit and checked in C and Rust before copying.
- Classic/LR NOP decoding accepts a one-byte frame only for NOP. Request lengths
  are widened at the internal BYTE boundary; application TX remains bounded at
  160 bytes. Transport reassembly/frame buffers were not blindly increased.
- ABI 2 exposes controller ID, Home ID, TX bound and implemented-operation mask.
  Grizzly rejects incompatible helpers. Public coverage is now 34 core functions
  and 21 callback variants, not a promise of complete task parity.
- Default native traffic/debug/key dumps are disabled. Optional port logs use
  mode 0600 and are not forwarded into normal BEAM logging by default.
- Typed pre-init settings cover RF region, signed TX/calibration values and host
  manufacturer/product/hardware identity. Unknown fields, invalid bounds and
  conflicting top-level/nested settings fail; explicit zero is preserved.
- Settings are copied before C startup and sealed afterwards. Every requested
  radio capability is preflighted before any radio setter. Unsupported
  500-series
  settings and missing LR support are rejected, not silently substituted.
- Radio settings use native initialization and readback before ordinary stack
  work. Power changes are reset even if RF-region commands are unavailable.
  Failed setters/readback stop startup. Unspecified RF region retains the module
  setting rather than forcing US.
- `Zwrap.initialization_settings/1` returns only requested, verified settings.
  Product values describe native host configuration, not the NCP factory
  identity
  or completion of local on-air application/NIF ownership.
- A failed initialization freezes native polling/actions and prohibits another
  C initialization in that helper; owned configuration lifetimes remain valid.
- Fake-controller tests cover supported settings, unsupported capabilities,
  mismatched readback, signed values and power that takes effect only on reset.
  A real helper/fake NCP also delivers a 100-byte application RX frame intact.

Readback does not prove regulatory compliance or physical antenna calibration.
A failed multi-setting update can leave earlier NCP writes persisted; automatic
radio-setting rollback is not promised. Physical hardware acceptance and the
remaining native input/writer audits are still outstanding.

### SQLite maintenance and direct repository

- Native acquisition checks NM, TX, report waits, S0/S2/fragment activity,
  registered protocol/RD timers, active probes, cached references and pending
  events. It drains a bounded number of pending polls first.
- A generation token pauses core polling/actions and closes the native SQLite
  connection. Untracked statements prevent declaring a successful quiet window.
- Release validates the token, reopens without startup's destructive mismatch
  clearing, checks network/schema identity and reloads directory records when
  requested. The previous probe-lock state is preserved.
- Wrapper leases are owner-monitored. Owner death does not automatically resume
  native work. Release from another owner or with another token is rejected.
- Elixir serializes transactions, validates schema 1.0, uses prepared
  statements,
  rolls back failures, and provides coherent snapshots and bounded node edits.
- Cached-node removal protects the actual controller ID and explicitly does not
  mean RF exclusion. SQL decoding is extracted into
  `Grizzly.Directory.Database`;
  the old module delegates for compatibility.
- A durable `.host-maintenance` journal survives interruption/reload failure.
  Native startup refuses a leftover journal; recovery is manual, not automatic.
- The real helper/fake NCP test commits a wake-up interval edit and verifies it
  through native interview export after cache reload.

This reload covers resource-directory records, **not arbitrary native state**.
Do not infer that SQL edits to S2 SPAN, keys, provisioning or other stores are
synchronized by it. Generic transaction callbacks are trusted internal code,
not a safe interface for untrusted SQL. Full writer/cache/timer audit, recovery
workflow, endpoint edits, backups and metadata repair remain unfinished.

### Protocol/timer maintenance audit and request ownership

- Empty TX queues no longer permit maintenance while native requests wait for
  reports, continue multipart delivery or execute callbacks. Report callback
  slots stay reserved until their multipart return value is known; terminal
  callbacks can safely reuse a freed slot while callback depth blocks reload.
- Request TX contexts use helper-local generations, not recycled pool pointers.
  Retired/duplicate callbacks cannot finish a new request in the same slot.
  The existing report-wait abort helper handles LR IDs and snapshots generations
  safely across callback-driven list mutation, without aborting fresh work.
- Request initialization stops old timers and retains generation continuity.
  Resetting underneath a callback fails closed. Other reset discard behavior
  remains legacy behavior, not a completed task cancellation/restart workflow.
- Callback timer readiness includes expired-but-undelivered and currently
  dispatching callbacks. A stopped/rearmed timer rejects an older queued expiry
  instead of firing the new callback early.
- S0 transport/inclusion, S2 and Transport Service now expose narrow internal
  idle predicates. Live S0 nonces block maintenance rather than having their
  tick-aged lifetime extended across a paused stack. Passive caches and empty
  nonce housekeeping are not counted as active protocol work.
- RD checks pointer-bearing retry/NIF/find timers, retained NIF endpoints and
  SUC callback waits, in addition to probe state/reference counts. Reload
  rechecks readiness before freeing records. The dead-node worker retains a
  numeric node ID and looks up the current cache after resume, not an old
  pointer.
- NM's ResetState path stops operation/cancellation timers. The public idle
  observation uses the stronger protocol/directory predicates.
- S2 wrapper bounds now protect short ordinary/Multi Channel commands, bounded
  Multi Command inspection and the separate 50-byte nonce-report buffer.
  Transport Service uses actual full-width identity/bridge declarations.
- A third C sanitizer harness exercises actual request, S0/S2 and fragmentation
  state, timer reuse, multipart/reentrant callbacks, LR abort and S2 bounds.
  Real-helper tests prove maintenance stays busy through a report wait and can
  succeed after the timeout or inclusion abort retires its operation timer.

Scope and exclusions: `docs/zwrap-maintenance-audit.md` in the Grizzly worktree.
This is not a completed whole-stack writer/serial callback audit. It adds no
native CRUD, automatic journal recovery or arbitrary security-store reload.

### Tracked serial sends and Transport Service continuation

- SendData (0x13), bridge/TS (0xA9) and NIF (0x12) retain one wire owner
  per command, including sends with no caller callback. Same-command overlap
  rejects before overwriting the shared callback or command buffer.
- Completion matches command and nonzero SDK callback ID; ownership retires
  before callback reentry, while dispatch depth still prevents maintenance.
  Queued RX, partial frames and pending serial ACK state also prevent quiet.
- Explicit FALSE admission releases an unaccepted send. Missing/malformed
  admission, truncated matching status, reset under tracked work or an
  unresolved 65-second safety deadline abort the isolated helper. Blocking
  SDK calls can delay deadline checks. No radio rollback, reset or application
  retry is inferred; UART framing retries remain unchanged.
- Raw SAPI cannot bypass these three tracked send commands. Partial/older TX
  extensions retain genuine status but omit unavailable metrics. Serial frame
  bounds reserve space for the length byte and outgoing framing overhead.
- NIF serial ACK now means accepted submission, not immediate failure or radio
  success. Its eventual completion preserves actual target/native status.
  Real-helper Grizzly tests exercise this path with controller IDs 1 and 7.
- TS wire ownership survives protocol reset/terminal completion. Datagram epochs
  suppress callbacks from retired datagrams; one parent completion clears
  ownership/timers before callback reentry. Rejected admission cannot busy-spin
  or inspect a synchronously retired low-level session. Optional reports remain
  optional rather than becoming fabricated zero measurements.
- A fourth C sanitizer harness tests actual serial send/dispatch, reentry,
  callback-free sends, explicit rejection, queued early callbacks, duplicates,
  wrong IDs/commands, ID wrap, malformed/missing replies and fail-closed reset.
  Existing harnesses add TS retirement, late callbacks and synchronous failure.
  Fake NCP tests add delayed/duplicate/mismatched/missing callback cases.
- Both new regression boundaries were checked against core `9ccabe2`: an old
  or mismatched callback prematurely completed newer work, and synchronous TS
  completion caused an ASan/UBSan null-session fault. Both pass after the fix.

This remains a bounded audit. Eight-bit SDK IDs wrap: arbitrary ancient
callbacks after ID reuse cannot be distinguished from new completions. There
is no lifetime-255 cap, but qualified NCP callback lifetime/reuse behavior is
still a production gate, not established by these tests. Route/neighbor/SUC,
learn/inclusion and higher security/fragment/reset/FD lifetimes remain open.
No public operation/cancellation identity or complete writer audit is claimed.

### SUC callback ownership and strict host-validation continuation

- SendSUCID (0x57) and AssignSUCReturnRoute (0x51) now retain SDK wire
  ownership, including callback-free sends. Command/ID matching, no active-ID
  reuse, explicit admission, reset guards and the existing 65-second
  fail-closed safety boundary cover these two additional callback families.
  Raw SAPI rejects attempts to bypass them. They are not added to application
  pipeline statistics or exposed as new public port operations.
- The RD SUC walk no longer advances on a one-second synthetic failure. Only
  genuine completion or definitive admission rejection advances its numeric
  cursor. Duplicate starts/resumes cannot skip a node or announce completion.
  Rejected slave assignment is handled without recursion; later genuine walks
  start afresh. Deleted/self nodes and ineligible LR targets are skipped.
- An active walk independently prevents maintenance, even with its timer
  stopped. RD teardown/reinitialization under that owner fails the helper.
  A missing callback faults instead of fabricating a completed radio task.
- Logical NM reset detaches only its matching SUC-return-route observer. It
  leaves the SDK wire slot pending and cannot detach another workflow's
  callback. Late SUC-route completion cannot overwrite a newer NM operation.
  Observer detachment is not radio cancellation or task-level terminal status.
- A fifth C harness drives the actual RD walk with mocked radio boundaries.
  The SDK harness also runs actual NM reset/dispatch and covers detachment,
  late callbacks, classic/wide encoding, rejection, callback-free ownership
  and active IDs surviving wrap. Actual helper tests check raw bypass refusal.
- The currently exposed helper initialization does not enter this legacy SUC
  propagation workflow. No gated NIF/learn/startup branch or test-only public
  operation was enabled to manufacture end-to-end coverage. Full SUC role/
  workflow exposure and physical acceptance remain open.

Validation correction: Contiki's assertion implementation only logs, and the
previous UBSan configuration could recover. Earlier zero-exit harness results
were therefore insufficient evidence of clean checks. Sanitizer builds now
link a host-only fatal assertion implementation and disable sanitizer recovery;
all five harnesses have been rerun under this policy. The SDK harness verifies
fatal assertion behavior with plain control flow, not another assertion.
Production assertion semantics are unchanged and still require an audit.

Strict validation exposed a TS array with 15 entries for 16 valid session IDs.
It now has 16 entries, and a deterministic session-15 test covers the boundary.
An exported core `57dd2eb` snapshot fails the pending-walk, missing-callback
and session-15 regressions with fatal assertions/nonrecovering UBSan; current
code passes. This supersedes the earlier weaker sanitizer-pass labels.

Other return-route families, neighbor progress/terminal handling, network
update, inclusion/security callbacks and reset/FD replacement remain open.
Eight-bit ID-reuse qualification is still required; no whole-stack audit or
production acceptance is claimed.

### Elixir transport policy

- Bounded, volatile sleeping-node queues; deadlines, cancellation, owner
  cleanup,
  wake-up drain and serialization of same-node/same-class requests.
- `more_info` is an Elixir grace lease, not a native mailbox setting. Async
  application sessions can hold longer, bounded leases.
- No More Information waits for host queues/leases and a native idle
  observation.
- Classification uses the direct directory. Unknown/unavailable classifications
  still attempt transmission; this is not a complete sleeping-device policy.
- Opted-in async sessions receive unmatched firmware requests. Incoming raw
  frames and typed native events have subscriptions.
- Application TX/RX statistics are aggregated in Elixir with explicitly limited
  coverage. Known route speeds are normalized without fabricating IMA values.
- OTA uses a conservative fragment cap of 128 bytes and session delivery. This
  is not proof of a complete OTA workflow or physical firmware transfer.

### Native TX observations and queue ownership

- Core emits queued, started, completed, unsent-queue cancellation and active
  abort-request facts for `ZW_SendDataAppl`, including autonomous interview and
  reply traffic. IDs are helper-scoped u32 values, wrap after UINT32_MAX, and
  are observations rather than protocol IDs or cancellation handles.
- Facts preserve full node IDs, endpoints, original requested security scheme,
  unencapsulated frame length and genuine completion status/report when present.
  Requested AUTO is not relabeled as verified on-air security. No payload,
  pointer, opaque caller context or key is exposed by this event.
- Rust copies callback data before returning to C. Grizzly forwards the event
  and aggregates `native_tx` in Elixir, separately from host application counts.
  These views overlap; they must never be summed. Neither counts every RF
  frame, raw SAPI command, NIF, security exchange or transport fragment.
- Queued abort/discard now free their frames; completion/abort/discard preserve
  callbacks before freeing reusable slots and stop discard timers. Immediate
  process-event queue rejection releases ownership instead of accepting work.
- Low-level TX failure now retires the frame before completing its parent.
  The old failure path retained the frame and could call a retired parent or
  replay a finished request. Hidden native serial-resubmission and soft-reset
  timers were removed; host retries/recovery remain Elixir policy. NCP routing
  retries requested through transmit options are unchanged.
- A missing serial callback cannot safely be correlated to later work, so its
  existing watchdog now aborts the isolated helper rather than fabricating a
  failed completion and advancing the queue. Grizzly sees helper failure, not
  RF rollback or successful cancellation. Planned restart/recovery remains
  unfinished.
- Targeted C sanitizers exercise pool saturation, 800 queued aborts, reentrant
  callback slot reuse, low-level discard/failure, one-byte NOP, event-queue
  rejection and watchdog process isolation. Fake NCP tests observe autonomous
  interview traffic and a failed attempt followed by successful fresh work.

This does not complete task cancellation: active abort is only intent, queued
removal is the narrow confirmed outcome, and the full Grizzly cancellation API,
security/transport timer audit, serial correlation and reset lifecycle remain
open. Statistics describe events actually observed across subscription/reset
boundaries; they do not infer in-flight counts or certify physical radio work.

### Native inspection facades

- Native `Grizzly.home_id/0` returns current uppercase hexadecimal identity, not
  a value scraped from gateway logs. Listening mode uses a coordinated directory
  read and handles virtual nodes without querying the physical directory.
- Assigned-key/Zniffer exports are caller-only. The wrapper captures keys and
  Home ID in one owner-thread turn without polling C between reads, preventing
  a reset from pairing one network's keys with another network's Home ID.
- Real helper tests exercise controller IDs 1 and 7, protected cache removal,
  local identity, FLIRS listening mode and explicit rejection of remote node-1
  administration when the controller is 7.
- Add/learn public DSK getters now have end-to-end Grizzly report-handler tests.
  No private ECDH key is exported merely to display a DSK.

### Radio operations and provisioning

- Owner-thread bounded operations for network update, NIF, failed replacement,
  neighbor update, priority routes, RSSI, LR channel and public-only DSK.
- NIF completion has an explicit callback; immediate failure is not accepted as
  a successful send. Some operations are wrapper-only, not Grizzly facades.
- Learn start/stop explicitly return unsupported. The disabled secure/reset FSM
  has not been bypassed with raw serial commands.
- General callbacks preserve native status; NIF adds operation identity.
- Local controller routing and inclusion/lifeline defaults use the actual ID,
  not a silently substituted node 1. Remote administration is still unsupported.
- Provisioning set input is bounded at 1,024 TLV bytes. Builders, callback
  copies,
  report buffers and short headers are checked, including the separate 512-byte
  SmartStart report buffer. Unknown non-critical TLVs are retained.
- Provisioning get/iteration carry full TLVs and handle empty DSKs correctly.
  A fake-NCP test round-trips an unknown TLV larger than the old 44-byte limit.

## Validation performed

Host results for these worktrees:

- ZIPGateway profile: 53 doctests, 1,184 tests, zero failures (six excluded).
  The earlier count included native-only tests, now in a separate test tree.
- Zwrap profile, including actual Rust helper/fake NCP: 42 tests, zero failures.
  This is not a substitute for the separately executed legacy suite.
- Wrapper including native/fake-NCP integration: 54 tests, zero failures.
- Rust: 32 unit tests passed; strict Clippy passed.
- Strict Grizzly Credo covers source, both test trees and build support.
  Elixir/Rust formatting and whitespace checks passed.
- Five C host bounds, TX ownership, maintenance, serial and SUC harnesses passed
  ASan, UBSan and leak detection: RX/TX bounds, provisioning, initialization,
  transport queues, request generations, security/fragment state, timer reuse,
  reentrant callbacks, LR report-wait abort, TS retirement, SDK callback IDs,
  missing/malformed replies, SUC walk/observer ownership and session ID 15.
  Assertions are fatal and sanitizer recovery is disabled in these host builds.
  Earlier zero-exit results under weaker assertion/UBSan are superseded.
- Both production profiles compile with warnings-as-errors. Actual host OTP
  releases pass dependency/artifact checks and retain their compiled backend
  despite the opposite runtime selector environment. Stale-artifact repair and
  rejection of unspecified cross-target builds are tested.

Reproduce with `scripts/validate_parity.sh` in the Grizzly worktree. Logs and a
source manifest are written to `/tmp/zwrap-parity-validation` by default.
The C harness is targeted coverage, not sanitizer certification of the entire
native stack. Existing C warnings remain. No physical radio or ARM/Nerves
release validation was performed.

## Task-ID accounting

"Partial" means code exists but some contract, facade or acceptance evidence
is missing. No package or group is complete merely because a unit test passed.

### Controller tasks

- C01 open: secure learn FSM/security/reset integration.
- C02 partial: native update and Grizzly mapping; end-to-end task acceptance.
- C03 partial: actual-helper NIF acceptance/completion through Grizzly for IDs
  1/7; full radio/role coverage remains open.
- C04 implemented on host: add/learn public DSK and Grizzly report contracts.
- C05 partial: native replacement initiation; stop/security/workflow parity.
- C06 partial: native neighbor operation; complete controller-task tests.
- C07 implemented on host: public NCP classic/LR inventory, actual local ID,
  freshness, virtual merge, exclusion/reset/restart and incomplete RD coverage.
- C08 partial: public persisted failure inventory with authoritative membership
  filtering, separate operational/probe/unclassified facts and no sleeper
  failure inference. Qualifying TX failure/recovery and sleeping health policy
  remain open.
- C09 partial: public native cached and forced-refresh reports, absolute logical
  deadline and terminal ownership, completed-storage mirroring, DSK preservation
  in the simulated refresh. Physical secure/sleeping refresh and broader
  writer/recovery audit remain open.
- C10 partial: public coordinated endpoint counts, capabilities and aggregate
  membership, raw CC facts and incomplete-cache semantics. Richer validated
  metadata-edit workflows and physical refresh remain open.
  See `PARITY_INVENTORY_SLICE_REPORT.md` for the current implementation.
- C11 partial: wrapper route primitives; Grizzly tasks and route validation.
- C12 partial: host and native application-pipeline observations/counters;
  complete diagnostic facade, coverage and physical acceptance remain open.
- C13 partial: RSSI wrapper operation; hardware validation/task facade.
- C14 partial: LR primitives/region checks; full eligibility and task tests.
- C15 partial: ABI/identity/bounds handshake, not complete controller
  capabilities.
- C16 implemented on host: native command path starts no ZIP/DTLS listener.
- C17 open: local controller application ownership and truthful advertised NIF.
- C18 partial: IDs 1/7 and remote-target rejection tested; remote/role/handover
  contracts and identity-change lifecycle remain outstanding.

### Device transport

- D01 partial: NOP boundaries and native path; physical classic/LR acceptance.
- D02 partial: raw receive subscription; complete Grizzly raw-send/cancel API.
- D03 partial: conservative payload/OTA limits; complete negotiated OTA
  workflow.
- D04 partial: existing endpoint path; full source/security/endpoint contracts.
- D05 partial: raw unknown RX visible; unknown-CC send/session interface.

### Policy and workflows

- P01 partial: volatile bounded queues; full sleeping-node/fairness/admission
  policy.
- P02 partial: awake leases; renewal, maximum-awake and complete policy tests.
- P03 partial: separate overlapping host/native-pipeline counters in Elixir;
  persistence, complete diagnostics and all-radio coverage remain open.
- P04 open: full inclusion options, including detailed security/role choices.
- P05 partial: baseline DSK/key interaction; all challenge sizes and LR grants.
- P06 open: complete durable/transient inclusion metadata consumption.
- P07 partial: unsent-queue removal and full-width native report-wait abort;
  active abort remains intent, not task-level cancellation. Stop paths still use
  synthetic failed status reports; exclusion stop no longer fabricates success.
- P08 partial: bounded TLV preservation; iteration mutation/restart acceptance.
- P09 partial: request generations, tracked SDK IDs and TS datagram epochs;
  complete public operation identity/cancellation remains unfinished.
- P10 partial: class serialization/session routing; protocol-ID/multipart
  coverage.
- P11 open: autonomous classic/LR SmartStart application workflows.
- P12 partial: native event subscriptions and TX statistics consumer; remaining
  typed consumers and complete health/recovery policy are unfinished.
- P13 open: complete Multi Command/Supervision outcome and authorization
  semantics.

### Lifecycle and deployment

- L01 open: planned stop/restart and maintenance ownership across helper
  replacement.
- L02 partial: initialization/readiness and journal faults; full health state
  model.
- L03 implemented on host: public direct listening-mode inspection. Full
  sleeping
  policy remains tracked under P01/P02.
- L04 implemented on host: public Home ID inspection without gateway log state.
- L05 partial: caller-only key/Zniffer inspection with coherent identity. Safe
  SPAN clearing/capture workflow is still open; RD reload is not security
  reload.
- L06 partial: direct diagnostics/limited edits; complete repair/audit
  workflows.
- L07 open: OTW drain/stop/FD release/program/recovery/restart workflow.
- L08 partial: schema checks/journals; backups and same-backend upgrade
  recovery.
- L09 partial: Cargo target artifact lookup; isolated target packaging and
  deployment.

## Next implementation order

The bounded R1/R2/R5/R7 remediation slice is implemented and host-validated as
recorded above. Next focus: context-preserving receive/Supervision behavior
(R3/R4/R8), then awake/classification policy (R6/R9) and provisioning semantics
(R10). The broader roadmap below remains unfinished.

1. Audit remaining serial callbacks (other routes, neighbor, NM/security),
   establish NCP callback lifetime/reuse contracts, and finish writer/reference/
   timer and production-assertion coverage. Implement recovery, endpoint edits
   and directory tasks.
2. Replace synthetic cancellation with task-level cancellation and native state
   confirmation; complete correlation and raw/session APIs.
3. Implement secure learn, full inclusion/replacement options and autonomous
   SmartStart; validate roles and local application/NIF ownership.
4. Complete OTA workflow tests and OTW/lifecycle maintenance, including identity
   refresh and serial ownership across reset/restart.
5. Extend observations beyond the native application pipeline, finish health
   consumers, security-cache workflows and configuration/capability contracts.
6. Validate physical classic/LR/S2 hardware, interrupted updates and actual
   ARM/Nerves releases. Only then revisit ZIPGateway retirement gates.

## M0/M1 hardware-candidate lifecycle follow-on

See `PARITY_M0_M1_REPORT.md` for the managed ABI-5 operation contract, confirmed
cancellation, reset reconciliation, quiet helper stop/restart, serial ownership
and host build lane. The exact M0/M1 source passed the full host matrix. The
first target is Macaw (`../smartrent_hub/smartrent_hub_fw`); the AArch64 helper
cross-build and static verification passed, and an opt-in firmware integration
is committed locally. Private Hex authentication blocks full firmware assembly;
target library/runtime and physical hardware acceptance remain open.
The upstream native mailbox remains the sole scheduler. Learn,
complete controller application, inclusion metadata and secondary-controller
work continue under M2–M4 of `PARITY_HARDWARE_BRINGUP_PLAN.md`.
