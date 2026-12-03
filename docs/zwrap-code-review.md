# Zwrap experimental: cross-repository code and protocol review

## Verdict and scope

**Directionally aligned, but not ready for parity acceptance or production.**
The compile-time backend split, isolated native owner, bounded callback copying,
native TX ownership and Elixir policy ownership are worth keeping. However,
existing green tests miss several integration and protocol defects. Some are
inherited code newly used by the adapter, not regressions introduced by the
latest continuation commits.

Reviewed the plan/report, their task-level architecture references, current
implementation/diffs, and relevant tests in these checkouts:

| Repository | Branch | Reviewed HEAD |
| --- | --- | --- |
| `grizzly` | `zwrap-experimental` | `a40edde` |
| `zwrap-rust` | `zwrap-experimental` | `523de1a` |
| `zipato-zwave-core` | `zwrap-experimental` | Initially `50df649` plus existing changes; `d486eef` at review completion |

Paths below are relative to the Grizzly repository root. No implementation files
were changed by this review. Existing `mise.*` changes and core work-in-progress
were preserved. Core's initially uncommitted empty-NIF removal correction was
included in testing. Another concurrent workflow committed that correction and
its tests/docs during review; the core finished clean at `d486eef`. Its diff
from the initial HEAD contains the same six initially modified files. The
reported parser defects remain present at the final HEAD as well.

This is a risk-based review, **not exhaustive certification of every native
FSM, command class, serial callback or supported radio/role**. No physical
radio, certification harness, ARM/Nerves target or interrupted OTW was tested.

## Implementation follow-up

The R1/R2/R5/R7 remediation slice is now implemented and host-validated in the
three working trees. See `PARITY_NEXT_SLICE_PLAN.md` and the current section of
`PARITY_IMPLEMENTATION_REPORT.md` for regression evidence, source provenance and
full validation results. The findings below describe the reviewed baseline;
their original failure descriptions are retained as the regression record.
The subsequent R3/R4/R8 native receive repair is recorded in
`PARITY_RECEIVE_SLICE_REPORT.md`; the latest R6/R9 mailbox follow-on is tracked in
`PARITY_MAILBOX_SLICE_PLAN.md` and `PARITY_MAILBOX_SLICE_REPORT.md`. Those reports,
not the historical failure descriptions below, state current acceptance.
R10's subsequent codec/report repair is tracked in `PARITY_PROVISIONING_SLICE_REPORT.md`.
Full SmartStart/reliability, application/Working/lifecycle contracts and target/
hardware gates remain open.

## Findings

### R1 — P1: real inclusion completion crashes the Grizzly backend

- `lib/grizzly/backends/zwrap/management.ex:235-242`
- `../zwrap-rust/native/zwrap_port/src/events.rs:135-156`

Rust emits `command_class_bytes` as an ETF **list**. The public wrapper preserves
that representation, but Management calls `byte_size/1` and uses `::binary`.
A genuine terminal inclusion event therefore raises `ArgumentError` in the
backend GenServer instead of completing inclusion. This also occurs with no
pending explicit inclusion, because parsing happens before `finish/5` checks
operation ownership; autonomous SmartStart completion can crash the backend.
Existing Grizzly inclusion tests inject a binary instead of the real shape.

**Evidence:** a standalone regression with `[0x25, 0x9F]` fails at line 239.

**Fix:** normalize one documented event representation at the boundary, preferably
without constructing and reparsing a fictitious node-info frame. Add a real
helper inclusion test through Grizzly, including autonomous completion and
failure reports with an empty class list. Covers P06/P11 and basic inclusion.

### R2 — P1: Application Update parsing still reads beyond truncated serial frames

- `../zipato-zwave-core/src/serialapi/Serialapi_custom.c:973-995,1012-1048`

The empty-NIF fix correctly repairs Add/Remove callbacks, but adjacent `0x49`
Application Update parsing still validates too late:

- With 16-bit IDs, an ordinary five-byte frame passes the header guard and
  reads the missing low node-ID byte at line 1046.
- A ten-byte LR SmartStart update passes the ten-byte guard and copies four
  Home-ID bytes from offset seven, reading past the allocation at line 987.
- The included-NIF branch reads source bytes before its remaining-length check.
  The SmartStart branch also needs a non-narrowing length calculation and an
  explicit destination-buffer bound, not only an input-frame bound.

**Evidence:** exact-size allocations passed to production `Dispatch`, using the
existing serial harness's connection mocks, produce ASan failures for the first
two cases. The six existing focused sanitizer harnesses still pass.

**Fix:** use a checked cursor/remaining-length reader, derive header sizes from
negotiated node-ID width, and validate before every read/copy. Apply the same
correction to the maintained source variant(s). Add truncation tests for every
header offset, not only Add/Remove callbacks. These are inherited parser defects
on active paths, not evidence that the new removal correction is wrong.

### R3 — P1: RX security/addressing context is lost before application handling

- `../zipato-zwave-core/pal/ZIP_Router_fake.c:562-591`
- `../zipato-zwave-core/zipato_zwave_core_runtime.c:670-694`
- `../zipato-zwave-core/zipato_zwave_core_response_handler.h:245-252`
- `../zwrap-rust/native/zwrap_port/src/events.rs:322-345`
- `lib/grizzly/backends/zwrap.ex:350-362,487-518`

The native router knows the received security scheme, RX flags and destination
node. The unsolicited callback drops those facts. Grizzly receives only source
node/endpoints and bytes, then dispatches state-changing Association handlers,
Supervision and replies without the original authorization/addressing context.
Application reports also match pending requests without checking received
security. Replies always use root-source/AUTO-security sends, not a validated
reply context.

This prevents correct secure/nonsecure admission and singlecast versus
multicast/broadcast response decisions. AUTO on a reply does not establish the
security of the received request. The existing top-level native RF management
block is valuable, but authorization also needs to survive/cover host-side
unwrapping of Multi Command and Supervision.

**Fix:** carry a bounded frame context end-to-end: source/destination node and
endpoint, actual RX scheme, RX flags/addressing type. Enforce command-specific
security/authorization after unwrapping, and build replies from that context.
Reject unsupported local endpoints rather than silently changing them. Do not
enable additional local state-changing handlers before this boundary is sound.
Static path tracing establishes the missing context; this review does not claim
a hardware-demonstrated security exploit. Relates to D02/D04/C17/P13.

### R4 — P1: unsupported supervised commands receive fabricated success

- `lib/grizzly/unsolicited_server/response_handler.ex:111-127,default handler`
- `lib/grizzly/backends/zwrap.ex:494-518`

The reused Supervision handler defaults to `:success` when the inner command
returns no explicit supervision status. The generic inner handler merely emits
`:notify`; it does not implement the requested operation. For example, a
supervised Switch Binary Set is notified and receives Success although this
controller implements no switch actuator. Other forwarded actions can be
silently discarded by the native backend.

**Evidence:** a regression wrapping Switch Binary Set expects No Support and
gets Success. This is inherited shared-handler behavior newly exposed as the
native application's response path. The plan already marks P13 open, but an
open feature should not produce a false on-air success in the meantime.

**Fix:** require an explicit execution result; unsupported means No Support,
execution failure means Fail, and Success requires actual successful handling.
Also implement session duplicate handling and addressing/security rules before
claiming full Supervision support. Keep those semantics distinct from TX ACK.

### R5 — P1: expired queued work can still be transmitted

- `lib/grizzly/backends/zwrap/mailbox.ex:84-96,222-259`
- `lib/grizzly/backends/zwrap/connection.ex:80-94`

Mailbox entries have expiry messages but no absolute deadline. `drain/1` and
retry submission do not check time before native admission. If a wake message
is queued before the expiry message and the scheduler is delayed beyond the
deadline, the stale wake sends the expired command first. This can execute a
state-changing request after its caller has given up.

**Evidence:** queue a 30 ms sleeping-node request, suspend the Mailbox, enqueue a
wake, wait 60 ms, and resume: `transmit` is called before expiry processing.
The recent mailbox-first timeout fix repairs report classification, not this
admission race.

**Fix:** compute one monotonic logical deadline before potentially blocking
submission work. Check it immediately before every dequeue/retry/native send.
Timers should trigger cleanup, not define whether execution remains permitted.
Use the same deadline throughout the request, not independently started timers.

### R6 — P1: an awake lease is incorrectly treated as proof a device remains awake

- `lib/grizzly/backends/zwrap/mailbox.ex:160-181,222-244,272-280`
- `lib/grizzly/backends/zwrap/connection.ex:40-43`
- `lib/grizzly/backends/zwrap.ex:264-271`

A node remains in `state.awake` until WUNMI submission succeeds. If native work
stays busy, or a lease prevents WUNMI, that marker never ages. A sleeping device
may go back to sleep after ten seconds without exchanged traffic; suppressing
WUNMI does not keep it awake indefinitely. Later work is nevertheless sent
immediately rather than queued for a new wake. The global native-idle test can
make unrelated nodes' work prolong this stale assumption.

**Evidence:** with `finish_wake` returning busy and no exchanged traffic, wait
10.1 seconds after a wake; a new sleeping-node request still transmits immediately.

Two policy mismatches compound this:

- Every async connection gets a one-hour lease, even an ordinary async request
  with no explicit long-running session. Connection lifetime is not work lifetime.
- `more_info` uses a one-second lease plus the default 500 ms idle grace, shorter
  than the public facade's documented at-least-three-second behavior.

**Fix:** separate logical “do not deliberately send WUNMI” leases from observed
physical awake windows. Age/refresh the latter from actual relevant RX/TX facts,
return to queued state when the guaranteed window expires, and scope renewable
leases to real application work. Preserve or explicitly revise the public
`more_info` contract. Keep this policy in Elixir. Relates to P01/P02/OTA.

### R7 — P2: the current three-repository contract no longer validates together

- `../zipato-zwave-core/zipato_zwave_core.h:165`
- `../zipato-zwave-core/zipato_zwave_core_response_handler.h:CORE_RESPONSE_NODE_INFO_REPORT`
- `../zwrap-rust/native/zwrap_port/src/events.rs:480,518-526`
- `../zwrap-rust/native/zwrap_port/src/core.rs:562-575`
- `../zwrap-rust/test/core_integration_test.exs:293-320`

Core's EU-LR reconciliation adds `GetNodeInfo` and its pointer-bearing callback,
but the wrapper has no action/event implementation. Fresh Rust tests fail on
`unwrapped API: GetNodeInfo` and `unhandled code 19`. Unknown callback codes are
otherwise silently discarded. This blocks the existing node-info/refresh path
from contributing to C09 and invalidates the canonical report's all-green
cross-repository result for these particular heads.

Two wrapper integration tests also fail because their negative-capability
fixtures rely on old fake-NCP defaults. The reconciled simulator now supports
RF-region setup and LR by default, so “unsupported” startup correctly succeeds.
Use explicit `supported: false` / `supports_lr: false` fixtures; do not restore
old simulator defaults and regress valid LR flows just to satisfy stale tests.

**Fix:** wrap/copy the new API/event and connect it to the task facade, or record
an intentional supported-surface exclusion and safe rejection. Do not delete
the inventory guards. Revalidate the three exact revisions together, and update
reports/manifests. The shared ABI number alone does not validate event shapes.

### R8 — P2: Multi Command unwrapping happens after request/session matching

- `lib/grizzly/backends/zwrap.ex:350-362,479-500`
- `lib/grizzly/unsolicited_server/response_handler.ex:82-90`

Only the outer decoded command visits pending-request matchers, OTA session
selection and wake detection. Multi Command children are unpacked later in the
unsolicited handler. Consequently an inner GET report cannot complete its
waiting request, an inner firmware request does not reach its named session,
and an inner Wake Up Notification does not drain the mailbox. Public
notifications may still be delivered, masking the missing workflow behavior.

**Fix:** one receive pipeline should normalize supported wrappers and feed each
child, with preserved frame/security context, through the same matching,
session, wake and local-handler path exactly once. Do not flatten away
Supervision ownership or repeat security/management authorization mistakes.
P10/P13 were correctly left partial/open; this identifies a concrete failure.

### R9 — P2: transient directory failure permanently bypasses sleeping-node policy

- `lib/grizzly/backends/zwrap/mailbox.ex:202-219,226`
- `lib/grizzly/backends/zwrap/directory.ex:158-187`

Classification requires a full native maintenance acquisition. During ordinary
TX/probing/security activity this can return busy. That is cached as `:unknown`
forever, and every non-`:sleeping` classification is transmitted immediately.
No RD event refreshes this cache. A single busy lookup can therefore cause all
later commands to a known sleeping device to bypass its queue. Even a successful
but incomplete not-probed record is classified as listening.

**Fix:** distinguish unknown/unavailable from listening, make fallback policy
explicit, retry transient lookups and invalidate classification on relevant RD
changes. Prefer a coherent directory read model that does not require stopping
the whole stack for every routine classification. The report mentions unknown
fallback, but not that a transient failure becomes sticky for the process lifetime.

### R10 — P2: complete native provisioning TLVs lose LR identity in Grizzly decoding

- `../zipato-zwave-core/pal/CC_provisioning_list_custom.c:89-113`
- `lib/grizzly/zwave/smart_start/meta_extension.ex:365-376`
- `lib/grizzly/backends/zwrap/management.ex:275-289`

The four-byte Network Status TLV contains both classic and extended LR node
IDs. Native code emits classic ID zero and extended ID 310 for an included LR
node. Grizzly explicitly ignores `_long_range_node_id` and reports node zero.
The native bounded-TLV work preserves the bytes, but the newly used Grizzly
report path still misrepresents their meaning.

**Evidence:** parsing `<<0x6E, 4, 0, 1, 310::16>>` returns
`[network_status: {0, :included}]`, not node 310.

**Fix:** interpret the extended identity according to this TLV's own wire
format, preserve unknown TLVs, and test complete set/get/iteration/restart
through Grizzly for classic and LR nodes. This is an inherited codec defect
surfaced by the richer native reports, not a reason to discard the TLVs.

## Architectural simplifications worth making

1. **Use task boundaries, not another emulated gateway.** The detailed plan's
   section 2.1 is right. Keep compatibility `send_command(:gateway, ...)`
   translation at the public edge. Internally expose controller tasks,
   directory access, command I/O and lifecycle operations. Currently local
   operations are translated into CC records, converted to native calls, then
   converted back into artificial CC reports and parsed by connection handlers.
   Do not keep growing this path into a second ZIPGateway command engine.
   Preserve the native secure NM FSM rather than bypassing it with raw serial.

2. **Have one Elixir logical request owner.** Connection, Mailbox and Backend
   currently keep overlapping copies of requests/attempts, timers and ownership.
   Keep one request record with its deadline/matcher/owner and terminal state;
   the scheduler stores IDs/order, and transport stores native-token mappings.
   Native wire ownership must still outlive logical timeout where necessary.
   This simplifies cleanup without pretending an application timeout cancels RF.

3. **Make matching explicit.** Replace “handler state changed means consumed”
   (`connection.ex:140-142`) with explicit unmatched/consumed-continue/complete
   outcomes. A legitimate intermediate Supervision report can be consumed
   without changing handler state. Do not infer protocol correlation from a
   BEAM reference or invent a ZIP sequence for ordinary CC traffic.

4. **One context-preserving receive/reply path.** Normalize wrappers once and
   route to the matcher/session/local handler. Add one validated raw-send
   options structure based on native transport parameters. That removes three
   manual Multi Channel constructions and lets C own actual encapsulation.
   Bound/serialize local handling rather than spawning unordered per-frame
   tasks for state-changing commands.

5. **Separate routine reads from exceptional SQL edits.** After making native
   multi-statement RD writes atomic, short read-only SQLite snapshots can avoid
   full quiescence, helper pause, journal creation and fsync for every lookup.
   Until then, keep coordinated snapshots: merely deleting the lease would
   expose intermediate delete/reinsert states. Reserve full quiet/reload
   coordination for writes. If safe arbitrary reload becomes too expensive to
   prove, use the plan's explicit controlled-stop/restart alternative; never
   resume stale native memory or automatically delete recovery journals.

6. **Serialize by real native ownership domain.** One explicit NM operation
   state is easier to reason about than a map of context-free tasks backed by
   one C NM FSM. Provisioning/store queries can remain a separate domain where
   safe. Keep ownership after client timeout and free it only on real terminal
   completion/state reconciliation. Replace synthetic node-zero stop reports
   with typed cancellation outcomes at the compatibility edge.

7. **Prefer small consistency improvements over new frameworks.** Reuse the
   current backend build split and sanitizer harnesses. Normalize one current
   port schema rather than accumulating legacy tuple/map variants; remove the
   duplicated `tlv` key in Rust's iteration notification. Over time, place all
   backend-exclusive source under its backend root to reduce parallel path and
   module exclusion lists. None of this requires an umbrella-app rewrite.

**Do not simplify away** callback copying, checked native bounds, tracked wire
slots, callback reentrancy guards, quiescence checks, fail-closed ownership after
ambiguous serial admission, or native security/fragmentation timers. Removing
hidden application retries is sensible; moving required S2/TS/NCP protocol
retry behavior into Elixir is not. The eight-bit callback reuse limitation is
real and remains a qualification/recovery gate, not something a wider host
counter can solve.

## Plan/report alignment and next order

The reports correctly call secure learn, autonomous Grizzly SmartStart,
local/NIF ownership, complete cancellation, raw APIs, OTA/OTW, recovery and
physical deployment unfinished. Those are software gaps as well as hardware
gates. Do not relabel existing native primitives or SQL reads as completion of
all public task contracts.

The low-level safety continuations are justified, but repeated serial-family
hardening is not a substitute for finishing a vertical parity workflow. Next:

1. Fix R1/R2/R5 and cross-repository contract/fixture drift; commit regression
   tests with production-shaped events.
2. Carry full RX context; fix R4/R8 and truthful local capability/NIF ownership.
3. Finish sleeping-node policy and directory read/classification behavior,
   including actual asynchronous leases and deadline tests.
4. Finish operation cancellation/identity refresh and controlled helper
   lifecycle. Reset from a non-1 controller must refresh identity automatically;
   restarting must await the old helper/serial owner's exit. These are already
   listed as open, not newly certified here.
5. Complete secure inclusion/SmartStart and an actual OTA vertical slice, then
   remaining controller-role tasks, OTW/recovery and target/hardware acceptance.

Update the canonical worktree paths and revision manifest. Grizzly/wrapper
reports still describe historical `feature/task-parity` worktrees; core's report
explicitly records its newer reconciliation and warns that adjacent suites were
not rerun. Keep that distinction rather than copying historical green counts
onto the current branch combination.

## Validation performed for this review

| Check | Result |
| --- | --- |
| Grizzly ZIPGateway `mix test` | 53 doctests, 1,184 tests, zero failures; six excluded |
| Grizzly Zwrap `mix test --include zwrap_integration` | 42 tests, zero failures |
| Both production builds/releases via `scripts/check_backend_builds.sh` | Passed, including stale-artifact cleanup, runtime selector isolation and missing-cross-target rejection |
| Core `test-host-bounds`, `test-host-tx`, `test-host-maintenance`, `test-host-serial`, `test-host-suc`, `test-host-init-settings` | All six passed ASan/UBSan with fatal test assertions/nonrecovering sanitizers |
| Rust `cargo test --locked` against current core | 30 passed, two failed: GetNodeInfo API and event coverage |
| Wrapper `mix test --include integration` against current core | 52 passed, two failed: stale negative-capability fixtures |
| Additional Elixir review regressions | Five expected assertions fail: R1, R4, R5, R6, R10 |
| Additional exact-size native serial-dispatch regressions | Two ASan errors: ordinary/LR SmartStart Application Update headers (R2) |

The initial native integration attempt lacked Python `cryptography`; rerunning
with the existing `/tmp/zwrap-eu-lr-venv/bin` on PATH passed. This prerequisite
error is not counted as a product defect. No full `validate_parity.sh` green
result is claimed: its Rust stage fails for this checkout combination.

Review test sources are `/tmp/grizzly-review-regressions.exs` and
`/tmp/grizzly-review-serial.c`; logs are `/tmp/grizzly-review-*.log`. They were
kept outside the project test trees because their assertions intentionally fail
on reviewed code. The native reproducer includes the existing serial harness
and links its production sanitizer objects, replacing only its main object.
The Elixir deadline reproducer uses `:sys.suspend`/resume to make the scheduling
order deterministic. Native harness passes are targeted coverage, not whole-stack
UBSan certification; core's report already records an independent startup
signed-shift issue outside these harnesses.

Use the actual sibling locations when reproducing normal checks:

```sh
export ZWAVE_CORE_ROOT="$(realpath ../zipato-zwave-core)"
export GRIZZLY_ZWRAP_PATH="$(realpath ../zwrap-rust)"
export PATH="/tmp/zwrap-eu-lr-venv/bin:$PATH" # or another provisioned Python env

GRIZZLY_BACKEND=zipgateway mix test
GRIZZLY_BACKEND=zwrap mix test --include zwrap_integration
scripts/check_backend_builds.sh
(cd "$GRIZZLY_ZWRAP_PATH" && mix test --include integration)
cargo test --locked --manifest-path "$GRIZZLY_ZWRAP_PATH/native/zwrap_port/Cargo.toml"
```

## Protocol references and limits of evidence

- [Silicon Labs: sleeping nodes and Wake Up](https://docs.silabs.com/z-wave/1.0.1/z-wave-training-docs/gateway-session4-sleeping-nodes): the awake bound is the shorter of ten seconds after the last exchanged packet or WUNMI; `More Information` suppresses WUNMI, not the device's inactivity timeout.
- [Silicon Labs: Multi-Channel basics](https://docs.silabs.com/z-wave/8.0.0/z-wave-multi-channel-basics/): source/destination endpoint semantics and root/endpoint addressing.
- [Silicon Labs: Supervision](https://docs.silabs.com/z-wave/latest/zwave-api/supervision): distinct unsupported, working, fail and success outcomes and session/report behavior.
- [Silicon Labs: Serial API host commands](https://docs.silabs.com/z-wave/latest/z-wave-serial-api-host-app-programming-guide/08-serial-api-commands): negotiated node-ID base type and SendData admission versus completion.

These are retrieved vendor references, supplemented by the active native wire
structures/handlers and executable regressions. Full applicable certification
specification revisions and actual NCP firmware behavior still need to be pinned
for acceptance. Vendor examples, fake-NCP interoperability and this source review
cannot establish complete Z-Wave certification conformance.
