# Next implementation slice: boundary correctness and a reproducible baseline

> Commit checkpoint: This is a historical planning/validation record. The
> implementation is now committed; see [PARITY_COMMIT_CHECKPOINT.md](PARITY_COMMIT_CHECKPOINT.md)
> for commit order, companion ABI dependencies and evidence limits. Base HEADs,
> dirty-tree manifests and "no commits" statements below describe their capture
> time, not the current checkout.

## Status and objective

**Implemented and host-validated for S1–S4.** The requirements below were
written before implementation and remain the scope/acceptance record. Current
outcomes are in `PARITY_IMPLEMENTATION_REPORT.md`; this does not complete the
broader parity packages.

- [x] S1: checked 0x49 parsing and strict sanitizer regressions.
- [x] S2: node-info API/event copying, contract guards and explicit fixtures.
- [x] S3: validated inclusion event adapter and real classic/LR helper tests.
- [x] S4: one host deadline across queues, retries and final admission.
- [x] Host validation matrix, both releases, and stable before/after manifests.

Implementation also exposed weak test startup/teardown preconditions: test
clients now wait for the existing native idle predicate, and stop their helper
before releasing the fake-NCP owner. The JSON example exposes that already-public
idle observation. Simulator S2 authenticated data now uses the configured
controller ID. These are bounded validation changes, not completion of the
production readiness/lifecycle workstreams.
This is the next executable slice of `PARITY_IMPLEMENTATION_PLAN.md`, following
`docs/zwrap-code-review.md`. Grizzly's copy is canonical.

Restore trustworthy existing functionality before adding another radio task:

- Real inclusion events complete without crashing Grizzly (review R1).
- Truncated Application Update callbacks cannot overread native input (R2).
- Work expired in an Elixir queue is not subsequently admitted for transmission
  because an older wake/retry message was dispatched first (R5).
- The current core and wrapper agree on their public API/events, and negative
  initialization tests specify their capabilities explicitly (R7).

This advances WP02/WP04/WP06/WP08 foundations. It does **not** complete C09,
P01/P06/P09/P11, any whole work package, or protocol/hardware acceptance.

## Checkouts and starting revisions

| Owner | Directory relative to Grizzly | Branch | Starting HEAD |
| --- | --- | --- | --- |
| Grizzly | `.` | `zwrap-experimental` | `a40edde` |
| Wrapper | `../zwrap-rust` | `zwrap-experimental` | `523de1a` |
| Core | `../zipato-zwave-core` | `zwrap-experimental` | `d486eef` |

Before implementation, record actual revisions, tracked/untracked changes and
source hashes. Preserve existing `mise.*` changes and review documents. If a
checkout moves, review the delta and update this baseline rather than resetting
someone else's work. Core's empty-NIF removal fixes are already committed at
this starting point and must remain covered.

Use explicit `ZWAVE_CORE_ROOT` and `GRIZZLY_ZWRAP_PATH` for every cross-repo run.
Historical `*-parity` paths in old execution records are not these checkouts.

## Scope and contracts

### S1 — Bound the complete Application Update header before accessing it

**Owner:** core. **Dependency:** none.

Files: `src/serialapi/Serialapi_custom.c`, the corresponding maintained path in
`Serialapi.c`, `tests/unit/test_serial_tx.c`, and focused fake-NCP tests.

1. Promote the review's two exact-size ASan reproducers into normal regression
   coverage before changing parsing. Add the included-NIF header case too.
2. Parse `FUNC_ID_ZW_APPLICATION_CONTROLLER_UPDATE` (0x49) with a small checked
   cursor/remaining-length helper. Share that helper between source variants
   where practical; do not refactor the entire serial dispatcher.
3. Derive node-ID width from negotiated base type. Validate status, complete
   node ID, fixed fields and length byte **before** accessing each field.
4. Compute added lengths in a non-narrowing type; validate both input remaining
   bytes and `pCmd` capacity before copying. Do not truncate an oversized length
   into a valid-looking short frame. Decode into locals and publish only after
   the whole selected callback shape is valid.
5. Preserve each status variant's actual wire layout; do not apply one generic
   NIF header to SmartStart and included-NIF callbacks. Check the applicable
   Serial API layout and existing valid fixtures, including US/EU LR behavior.
6. Malformed input is dropped with a bounded diagnostic and no application
   callback/partial state publication. Do not fabricate inclusion failure,
   node zero, serial completion or a radio reset.

**Acceptance:** classic and wide IDs; truncation at every header boundary;
zero-length data where valid; exact capacity and capacity+1; declared length
beyond remaining bytes; length-addition overflow cases; valid ordinary,
SmartStart and included-NIF callbacks. ASan/UBSan must fail before the relevant
fix and pass afterwards, with fatal assertions and nonrecovering sanitizers.
Existing empty-NIF removal/re-inclusion and EU-LR regressions must still pass.

### S2 — Reconcile the wrapper with the existing node-info API/event

**Owner:** wrapper; core changes only for a demonstrated narrow contract hole.
**Dependency:** S1 before claiming the integration baseline green.

Files: wrapper `lib/zwrap.ex`, `lib/zwrap/controller.ex`, native
`command.rs`, `core.rs`, `events.rs`, API docs and tests.

1. Wrap the existing `zipatoZwaveCoreGetNodeInfo(nodeId, maxAge)` operation;
   do not add another core database query or replacement snapshot API.
2. Expose a typed asynchronous wrapper operation: validate node/age inputs,
   return accepted/busy/error, and deliver a typed `:node_info_report` event.
   `HANDLED` means accepted, not successful refresh. Retain native serialization;
   do not invent a radio transaction ID or overlap context-free refreshes.
3. Preserve actual node identity, result/status code, logarithmic age nibble,
   capability byte, protocol security byte, Z/IP granted-key mask, device-class
   bytes and command-class byte stream. Do not conflate protocol security with
   granted keys, map LR key-storage bits onto wire bits blindly, interpret age
   as seconds, or truncate extended CC/security markers.
4. Copy the borrowed command-class stream inside the callback, before C returns
   or is re-entered. Document a maximum derived from the actual native producer
   and port bounds, not the unrelated 160-byte application TX cap. Validate
   null/length combinations and reject invalid oversized native responses.
5. Preserve callback-before-return ordering. Cached/local/unknown reports can
   be synchronous; refreshed reports arrive during polling. Caller timeout or
   death must not release native ownership or authorize a second operation.
   Test maintenance exclusion during refresh and release after real completion.
6. Keep inclusion's existing public byte-list representation stable for this
   slice. Document the new node-info byte-stream representation explicitly;
   do not add undocumented tuple/map or list/binary fallback variants.
7. Make negative RF/LR tests explicit (`supported: false`, `supports_lr: false`)
   instead of depending on fake-NCP defaults. Preserve supported US/EU LR tests.

**Acceptance:** both public API/event inventory guards pass without exemptions;
callback-copy lifetime tests; local alias 0 resolving to actual controller IDs
1/7; classic/LR known and unknown targets; cached/refresh/not-responding cases;
invalid ages/reserved IDs; synchronous and deferred delivery; second refresh
busy; maintenance busy while native work remains. Do not disable the inventory
guards or stop reporting a supported event to obtain green tests.

**Boundary:** ordinary Grizzly directory reads remain direct coordinated SQL.
This slice exposes the existing native API and forwards its typed observation;
it does not add a parallel Grizzly cached-read service or claim a complete C09
refresh/cancellation facade. If native refresh has an uncovered ownership hole,
retain/fail closed and report it; never manufacture terminal success.

### S3 — Consume production-shaped inclusion events without synthetic reparsing

**Owner:** Grizzly. **Dependencies:** S2's documented event contracts; S1 for
real-helper acceptance.

Files: `lib/grizzly/backends/zwrap/management.ex`, native-profile unit and
integration tests, wrapper contract fixtures where appropriate.

1. Replace binary-only handling of `command_class_bytes` with one validated
   adapter from the documented byte list. Validate entries and native list
   bounds; do not silently accept arbitrary iodata or truncate invalid input.
2. Decode the existing scalar device-class/listening fields and CC stream
   directly into compatibility report parameters. Avoid building a fictitious
   node-info binary solely to pass through another decoder. Reuse focused pure
   decoding helpers rather than duplicate command-class semantics.
3. Define malformed-event behavior: bounded typed diagnostic, no backend crash,
   no fabricated successful inclusion and no premature reuse of an unresolved
   native operation. Do not wrap the entire backend in a broad rescue.
4. Preserve existing report names and native statuses. Success/failure/security
   failure and empty class lists must all be accepted in their documented
   shapes. Do not invent grants, KEX metadata or extended device information.
5. A completion without a pending host inclusion must remain visible as a
   native event and must not terminate the backend or complete an unrelated
   request. Do not create a fake explicit operation for autonomous inclusion.
6. Make the fake API use the real wrapper shape. Add helper/fake-NCP tests that
   exercise actual Rust event encoding/Elixir normalization through Grizzly.

**Acceptance:** explicit classic completion and LR completion through the
existing SmartStart/native event path; failure/security failure; empty lists;
malformed list rejection; controller IDs 1/7; duplicate/late and no-pending
completion. Backend stays alive and explicit requests finish at most once.
Do not add a manual LR inclusion mode. Autonomous completion is observable, but
full SmartStart application/storage adoption (P11) remains open.

### S4 — One absolute logical deadline across host admission and retries

**Owner:** Grizzly. **Dependency:** none; can proceed alongside S1/S2.

Files: selected sync/async calling facades as needed, native `connection.ex`,
`mailbox.ex`, backend transport admission, and native-profile tests.

1. Stamp one monotonic deadline at the native caller-dispatch boundary, before
   GenServer queueing/classification/submission can block. Keep the public
   timeout unit/default and document the boundary. Internal forwarding/retries
   carry the same deadline; they must never restart the logical timeout.
2. Store/share that value through existing request entries. Use a small pure
   deadline helper if useful; do not introduce a new scheduler framework or
   consolidate all request ownership in this slice.
3. Check expiry before initial admission, every dequeue and retry, and again
   at backend transport admission after any asynchronous mailbox hop. On expiry
   do not invoke the native API. Include locally dispatched management requests
   in the admission check; do not let their mailbox bypass reset the budget.
4. Timers trigger cleanup using remaining time; timer delivery order is not
   authority to transmit. Preserve attempt/generation checks so stale expiry,
   failure and TX messages cannot retire fresh work or produce a second result.
5. Expiry remains a timeout, not NACK or a retry opportunity. Existing sync and
   async report/error conventions remain compatible. Cleanup request, scheduler
   and subscriber ownership exactly once, retaining native operation ownership
   when it has already been accepted and remains unresolved.

**Acceptance:** the deterministic suspend/wake/expiry reproducer passes without
radio admission; test delayed initial dispatch/classification, zero timeout,
dequeue, retry at/after deadline, remaining-budget retries, both timer orderings,
caller death, cancellation, stale attempts, and TX completion racing timeout.
Exercise at least one public sync and async path, not only Mailbox callbacks.

**Guarantee:** expired work still owned by the host is not newly admitted.
Already accepted native/over-air work may complete after a logical deadline;
this is not confirmed RF cancellation, rollback or prevention of a late device
response satisfying an indistinguishable later request. P07/P09/P10 remain open.

## Explicit exclusions and safety gates

Do not pull these into this slice as incidental refactors:

- R3/R4/R8: full RX security/addressing context, truthful Supervision execution,
  wrapper-aware routing, local application/NIF ownership. These form the next
  receive-path slice; they remain **release blockers**, not approved behavior.
- R6/R9: physical awake windows, session leases, classification invalidation,
  routine SQL read-model changes. Deadlines alone do not fix sleeping policy.
- R10: LR provisioning semantic decoding; retain its reproducer for a dedicated
  provisioning contract change rather than mixing it into inclusion fixes.
- Secure learn, full SmartStart adoption, new controller roles/radio operations,
  broader serial callback families, whole-stack writer audit, OTA/OTW,
  lifecycle recovery, automatic journal removal and backend retirement.

Do not enable new state-changing RF handlers or broaden production claims while
security context, false Supervision success and wake-policy defects remain.
Keep one compiled backend, one isolated native owner, direct SQL maintenance
contracts and existing fail-closed wire ownership intact.

## Commit and dependency order

1. **Core:** failing 0x49 regressions, bounded parser correction, retained valid
   classic/US-LR/EU-LR behavior (S1).
2. **Wrapper:** node-info API/event, owned callback copy, explicit capability
   fixtures and API documentation (S2).
3. **Grizzly:** typed inclusion adapter, realistic fake events and actual-helper
   inclusion regression (S3).
4. **Grizzly:** shared deadline value/admission checks and deterministic public
   path regressions (S4; implementation can run in parallel with steps 1/2).
5. **Validation/docs:** current-path defaults, reproducible environment checks,
   complete validation run, source manifest and outcome accounting.

No commit should claim a whole parity package is complete. Keep the four review
regressions independently attributable; don't mix build-selector or broad
architectural rewrites into the corrective commits.

## Integration acceptance and reporting

Promote the relevant temporary review reproducers into committed tests; do not
make successful validation depend on files under `/tmp`. Keep the deferred
reproducers and finding IDs visible without adding permanently failing tests
to the default suite or disguising them as passes.

Before final validation:

- Correct executable script/dependency defaults for the current siblings while
  retaining explicit environment overrides. Keep historical execution records
  historical rather than silently changing the revisions they describe.
- Preflight the documented Python environment (`cryptography` included), Rust,
  C compiler and sanitizer prerequisites; do not hard-code the review's temp venv.
- Extend `scripts/validate_parity.sh` to include all six existing host harnesses
  (including init settings), node-add reports and the relevant actual-core
  classic/US-LR/EU-LR fake-NCP regressions. Preserve fatal assertions/nonrecovering
  sanitizer policy for focused native tests. Do not relabel address-only full
  integration as whole-stack UBSan coverage.
- Write revision/source hashes before testing and retain them on failure as
  well as success. Record branch movement/dirty state and verify tested source
  identity at the end, so passing logs cannot be attributed to different heads.

Required final matrix:

| Layer | Required evidence |
| --- | --- |
| Core | Six strict host sanitizer harnesses, node-add reports, valid/truncated 0x49 callbacks, existing removal/re-inclusion and classic/US-LR/EU-LR flows |
| Rust | All unit tests including both inventory guards; formatting and strict Clippy |
| Wrapper | Full unit and helper/fake-NCP integration suites; explicit supported/unsupported capability fixtures |
| Grizzly native | Full suite plus actual-helper inclusion and deterministic deadline regressions |
| Grizzly legacy | Full existing regression suite in its own BEAM/profile |
| Packaging | Both production warning-as-error builds and host releases; artifact/backend isolation checks |
| Bookkeeping | Formatting, Credo, whitespace checks, exact cross-repo manifest and review finding disposition |

Update `PARITY_IMPLEMENTATION_REPORT.md` only with observed outcomes and exact
new revisions; synchronize the agreed plan/report copies across repositories at
the implementation checkpoint. Mark R1/R2/R5/R7 resolved only after their
regressions pass. Leave all deferred findings and package/task gates open.
There is no production rollout, physical radio or certification acceptance in
this slice.
