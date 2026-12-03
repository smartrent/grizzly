# Native mailbox migration — next implementation priority

> **Accepted host implementation checkpoint:** see
> `PARITY_NATIVE_MAILBOX_MIGRATION_REPORT.md` for the final full matrix.
> The user clarified that the actual upstream scheduler/defaults and commit
> ancestry are authoritative. The proposals below describe the prior review;
> do not interpret the old Elixir capacity/timing-policy migration suggestions
> as current implementation requirements.

## Decision and scope

The user's latest direction supersedes the earlier decision to keep sleeping-node
mailbox policy in Elixir. Use the actual mailbox implementation from
`../zipato-zwave-core` branch `origin/SRDC-6988-EU_LR` as the **one** native
application scheduler. Do not add a second competing core mailbox or retain
`Grizzly.Backends.Zwrap.Mailbox` as a queue in front of it. The purpose is to
remove duplicated scheduling/classification/wake logic and let the native owner
observe radio/protocol state directly.

Elixir still owns application command encoding/decoding, request/report matching,
logical caller deadlines, application retries, statistics/report presentation,
session/OTA intent and owner monitoring. It passes those intentions and bounded
lifetimes to the native mailbox, rather than implementing another RF queue or
awake timer. Rust owns FFI lifetime/correlation and the helper watchdog, not
application scheduling. Only the isolated helper owner thread calls native C.
Coordinated Elixir SQLite access remains; no new native database CRUD, runtime
backend fallback, store conversion or ZIPGateway retirement is in scope.

**Pause all other parity implementation until this migration's gates pass.** The
controller-application slice is parked, not discarded. Its final host matrix
returned zero; the source manifest was verified unchanged when this plan began.
It remains uncommitted, with its prior failed attempts and pending documentation
status retained. This plan does not modify that implementation or claim it is
complete. Before merging mailbox code, preserve/checkpoint those bytes independently
and use reviewable integration commits/worktrees to avoid mixing the two slices.

## 1. Inspected source and evidence

Local tracking reference inspected: `origin/SRDC-6988-EU_LR` at
`d08e72187629b7fc1c640e6fc00078ae79438d2f`. `git ls-remote` could not authenticate
to the origin (private repository; no credentials available), so freshness beyond
the local ref is not asserted. Recheck/fetch with authorized access before starting
implementation and pin the actual imported revision. No branch checkout, merge,
reset, source commit or production changes were performed by this review.

Current companion HEADs: Grizzly `84217a6`, wrapper `70fc643`, core `6f4a3ec`.
Core merge-base with the inspected upstream ref is `568981e55f4f`. The core
has substantial independent parity changes after that base (ABI 3, bounds,
maintenance, transport callback ownership, receive context and reliability).
A wholesale replacement of the core with the remote branch would regress those
contracts. Preserve the existing dirty application-slice work across all three
repositories and user `mise.*`.

### What the upstream branch contains

| Upstream commit | Implemented change / relevance |
| --- | --- |
| `a950c4d` | Fake NCP enforces classic vs LR SmartStart radio-mode matching. Reconcile with our sequence/timer/dispatch reliability fixes. |
| `ab3eda0` | LR node-list bitmap correction. Check against already reconciled local version. |
| `1f6e623` | Configured node database limits. Preserve below-capacity classification and full-width IDs. |
| `8ea8cb2` | Empty-NIF LR removal handling. Already has local equivalent; preserve both regressions. |
| `638cbc6` | `zipatoZwaveCoreGetNodeList`, `CORE_RESPONSE_NODE_LIST_REPORT`: actual NCP classic/LR inventory, sorted IDs and actual controller ID, independent of interview cache. Later directory work, not a mailbox dependency unless proved necessary. |
| `fd07033` | SmartStart investigation/verification documentation. Retain evidence. |
| **`6030a74`** | **Core mailbox implementation**, C/Make/CMake integration, native entrypoints, wake/RD/remove/reset hooks, unit tests and authenticated sleeping-device integration. |
| **`5d22499`** | **Inclusion wake session without automatic WUNMI**; a real later WUN restores normal sleep behavior. Import together with the mailbox. |
| `071b885`, `d08e721` | EU LR and LR node-limit changes, equivalent patches already in the local history. Do not blindly duplicate them. |

The actual implementation is `zipato_zwave_core_mailbox.c` and
`zipato_zwave_core_mailbox.h`, not the older `src/Mailbox.h` Z/IP service.
Primary sources are `git show <pinned-ref>:<path>`; relevant integration is in
`zipato_zwave_core.c`, `zipato_zwave_core_runtime.c`, `pal/ZIP_Router_fake.c`,
`pal/CC_NetworkManagement_extended.c`, `pal/misc_defines.c` and
`src/ResourceDirectory_custom.c`. Read `README.md` and `tests/unit/test_mailbox.c`
at the pinned ref as well as the implementation.

### Upstream baseline validation (no live tree edits)

Exported the exact upstream tree with `git archive` into an isolated `/tmp`
directory. `make test-mailbox CC=gcc` initially failed with current GCC's default
C dialect in `pal/mDNSService_fake.c` (old-style `do_we_have_ptr()` declaration).
The unchanged upstream export built and passed with
`make test-mailbox CC='gcc -std=gnu99' BUILD_DIR=build-gnu99`. The resulting binary
also passed a focused rerun with `ASAN_OPTIONS=detect_leaks=1` and
`UBSAN_OPTIONS=halt_on_error=1`. Upstream checks use the fatal `CHECK` macro, but
their normal target still uses Contiki's logging assert and disabled leak checks;
import into our strict host harness policy. No full upstream integration suite,
physical radio or target acceptance was performed by this review.

Evidence: `/tmp/zwrap-native-mailbox-review.22W122` (initial/compatibility build
logs, runtime log and distinct exit statuses). Parked application-slice matrix:
`/tmp/zwrap-application-validation.zuFgST/full-matrix-02`, exit 0, manifest
verified at `paused-for-mailbox-plan.json`; wrapper 61, native Grizzly 100,
legacy 1,192 + 53 doctests, no failures. These historical results do not validate
the proposed migration.

## 2. Upstream behavior versus required migrated behavior

The upstream mailbox is a RAM-only Contiki process (`zipato_mailbox_process`),
polled on submission, callbacks and 250 ms ticks. It copies queued payloads,
maintains FIFO per queued node, and lets different awake nodes progress. Its
known Wake Up classification reads the native RD mode and supported Wake Up
CCs directly. It delegates listening/FLiRS/unknown/firmware-upgrade sends to the
ordinary transport. It waits for accepted transport callbacks, does not replay
possibly delivered application commands, and defers queued work while NM or
interviews are active. It sends WUNMI after idle, supports SIS broadcast-wake
delivery without WUNMI, and suppresses WUNMI after inclusion. Existing callbacks
carry original context; queue rejection has no completion callback.

This is a useful foundation but **cannot be enabled unchanged under our current
wrapper and Grizzly**. Critical differences:

| Concern | Upstream implementation | Migration contract |
| --- | --- | --- |
| Logical timeout | One 24-hour TTL before TX; native request timeout only after TX | Carry each original caller's admission deadline into C, check at final dispatch; expiry is typed pre-TX outcome, not RF failure. |
| Queue admission | 32 global entries; direct bypass for listening/unknown | Single bounded scheduler with global/per-node/byte and active limits; no hidden listening backlog or unknown-as-listening. |
| Native watchdog | Existing Rust pending-send watchdog starts on submission (120 s + request wait) | Separate queued vs transport-owned phases. An intentionally sleeping queue must not kill the helper after 120 s; missing real callbacks still fail closed. |
| Cancellation | `CancelNode`/`Reset` mark cancelled; `service_mailbox` frees even in-flight with synthetic FAIL | Individual cancellation; confirmed unsent removal distinct from logical cancellation. Retain accepted wire ownership until real callback, confirmed abort or helper retirement. |
| Ordering | FIFO per queued node; native `SendRequest` holds its slot through one response | Preserve Grizzly request/session matching, multipart/Working results and logical lane through application completion, not merely TX ACK. |
| Classification | Unknown/deleted/non-Wake-Up mode bypasses queue | Use coherent native RD facts; absent/deleted/incomplete is not listening. Unknown admission should be bounded/deferred, deleted targets rejected. |
| Awake evidence | 30-second stalled check only while trying queued delivery; enqueue updates lastActivity | Independent finite RF observation window; no extension on enqueue/admission/lease/native busy. Recheck at actual transport dispatch. |
| Sleep close | 3 s idle; callback clears session even on failure; explicit WUNMI bypass | Native owns WUNMI, with distinct session/attempt epoch and callback ownership. No stale close or sleep past valid opportunity. |
| Session intent | No host lease or `more_info` contract; firmware-upgrade flag check | Native bounded expiring leases, renewed only on real host progress; successful TX + `more_info` gives at least 3 s grace. Leases never create awake evidence. |
| RX wake recognition | Direct frame only; source highest scheme plus S0 plaintext exception; permits SIS broadcast; checks endpoint/foreign flag | Verified transport/RF context plus bounded wrapper validation and consistent authorization; root WUN only starts deliberate WUNMI session. Explicitly validate broadcast/CRC/S0/LR rules rather than copying permissive assumptions. |
| Reply framing | `zipatoMailboxSend` reconstructs default `ts_param_t`; no ABI-3 explicit endpoint/security/low-power options | Retain actual scalar send options for queued commands; immediate bounded reply lane preserves authorized RX context rather than deferring stale replies to next wake. |
| RD/purge | `mb_enabled` true enables Wake Up interview config; old dead-node timer now purges queued work, even interval-zero nodes | Audit actual Wake Up ownership/config, expiry vs purge, LR/SUC ID width and node incarnation; interval-zero devices not failed solely for inactivity. |
| Reset/maintenance | Reset discards sessions, synthesizes failure; no current coordinated SQL pause/reload | Separate quiet wire from nonempty sleeping queue. Freeze scheduling across maintenance/reset; never send old queued work into a new node/network or release live wire ownership early. |
| Observability | Existing completion callbacks; no queued/started/expiry identity | Typed helper-scoped queued/admitted/terminal observations and read-only native mailbox status; no fabricated Z/IP ACK/queued-delay estimates. |

## 3. Target ownership and interfaces

**C owns all mailbox mechanics:** bounded copied application entries, authoritative
RD classification, per-node lanes and fairness, finite awake evidence, timers,
transport admission, native queued expiry, cancellation/owner-release effects,
lease/grace state, WUNMI and node/reset cleanup. Use the imported `mailbox_operation_t`,
`wake_session_t`, process and token design as the basis; extend rather than
replace it with a second scheduler. Preserve the direct/internal radio paths for
security, interview and protocol work; those paths still inform sleep/maintenance
safety. Existing application send and request APIs can remain convenience
functions for standalone callers with documented native defaults.

**Rust/BEAM wrapper owns translation/lifetime:** propose a narrow mailbox submit
operation accepting owned payload, actual node and typed TX options, logical
operation/attempt ID, conservative native admission deadline, `more_info` and
whether a higher application layer retains the response lane. Add typed release/
cancel, lease acquire/renew/release and mailbox status/snapshot operations.
All lease/operation IDs are helper-epoch scoped, non-reused bounded integers,
never arbitrary native pointers supplied by an untrusted caller. The wrapper
maps them to opaque Elixir contexts and monitored owners. This is mailbox control,
not native CRUD. Finalize API shape after C harnesses demonstrate required ownership;
prefer reuse of existing `control`/send options only when their typed bounds suffice.
If callbacks/struct semantics change, bump ABI and fail startup on mismatched
companion build; append stable event variants rather than reusing TX statuses.

**Grizzly owns interpretation and intent only:** keep `Deadline`,
`Requests.Request`, `matches_command?/2`, connection/session owner monitors,
report handlers and retries. Route device submission directly to the wrapper,
not via a separate sleeping-node queue. Local controller/management commands
still bypass RF scheduling. Host timers may end logical wait, but send a release/
cancel to the native owner; they never conclude that RF was cancelled. Remove
host mailbox classifier worker, wake/lease/grace timers, scheduling and WUNMI
send once cutover passes. Keep endpoint/security validation and request/session
routing in the receiver; no duplicate host awake decisions.

### Operation lifecycle — essential to avoid regression

One logical request ID, potentially many attempt IDs; all scoped to the helper
and node incarnation. For Grizzly, native mailbox lane key is the node + original
application CC (or a deliberately stricter per-node FIFO policy, documented and
tested); do not use outer Multi Channel/Supervision CC as an accidental lane key.
Use a node FIFO with independently eligible lanes if retaining existing
concurrency; no silent loss of multipart or cross-class progress. Enforce a lane
through higher-layer application completion, including response waits, not just
TX callback. Standalone native `SendRequest` can keep its own simple response
matcher and post-TX timeout; **do not turn all Grizzly GETs into `SendRequest`**.
It would consume reports before custom/multipart/Supervision/session handlers.

Recommended state distinctions:

1. Rejected: no native owner or callback. Accepted `queued`: copied input and
   native ownership, no TX/ACK/application success. No matching report eligible
   yet. Transport admission `started` makes the logical attempt correlatable;
   emit/order that observation before resulting RX (including synchronous calls).
2. On a lower transport rejection, the queued entry may remain eligible on its
   original deadline; it is not a TX failure or an application retry.
3. On genuine TX completion, retain the logical lane/awake-sleep suppression
   until the host confirms its request outcome or releases it. A report may
   arrive before the TX callback; release must not retire accepted TX early.
4. On logical timeout/owner death/cancel, remove a still-unsent job with a typed
   confirmed-queued-cancellation/expiry outcome. If already accepted by lower
   layers, mark logically retired but keep an ownership record/lane until actual
   completion or explicit confirmed cancellation. Do not report synthetic TX
   failure as a wire fact. Retry with a new attempt only after prior ownership
   permits it, and never renew the original deadline.
5. Removal/reset invalidates the node/network epoch. Complete queued jobs with
   explicit removal/reset outcomes, retain accepted wire obligations, and prevent
   a reused ID from inheriting old work. New wake/session generation must not
   be closed by old WUNMI callbacks. No callback for a previously retired token
   can complete or free a new request.

The BEAM `System.monotonic_time` origin is not a portable native C timestamp.
Carry the original logical budget safely across BEAM/controller/port/helper
queues: design and test a conservative clock mapping (native owner clock sample
bracketed by BEAM monotonic send/receive timestamps, bounded uncertainty/drift)
or equivalent common-clock deadline contract. Current C Linux `clock_time()`
uses `CLOCK_MONOTONIC_RAW`; verify actual target clock/width/rollover. Do not copy
an arbitrary BEAM absolute monotonic value into C, restart a relative timer at
helper dequeue or let time spent in the port restore budget. Reject expired or
unmappable deadlines; test delayed port and native scheduler dispatch and clock
rollover. Logical expiry remains in Elixir for caller responsiveness even while
native work is still outstanding.

### Awake policy and options

Keep a finite native awake observation (default max 9 s, independently of leases)
from validated, relevant RX or genuine successful application TX; submission,
failed completion, unrelated/group/foreign traffic and lease renewal do not
refresh it. A legitimate broadcast WUN on SIS may create a special delivery-only
opportunity under upstream semantics; verify normative addressing/security and
physical behavior, keep no WUNMI for broadcast or inclusion. Generic valid RX
can open delivery without asserting a WUN session; explicit inclusion-complete
allows initial configuration but never sends WUNMI until a new real root WUN.
A new generation after WUNMI admission is independent of the older close token.
Suppress WUNMI while accepted transport/application response lanes, explicit
session leases or successful `more_info` grace remain. Bound leases (existing
120-second explicit session default; owner death and expiry release). Never
infer radio awake because lease or native busy remains true. On expiry discard
opportunity even if requests remain queued; wait for new evidence.

Native wake recognition should observe actual post-transport `ts_param_t` at the
owner thread, retaining actual source/destination IDs, endpoints, scheme and flags.
Audit `zipatoMailboxFrameReceived` placement before the native report consumer.
Port only the bounded **structural** checks needed for mailbox observations of
Multi Command/Supervision (full container framing/count/length/nesting before
child effects; no duplicate app decoder or actuator execution in C). Authorized
receive policy must match the existing direct RX/context rules; check root WUN,
malformed wrappers, foreign/group frames, highest common scheme and known bad
nodes. Do not add blanket plaintext or security downgrade exceptions just to
match an upstream fixture. Reconcile the existing upstream S0 WUN/broadcast
exception with applicable specifications and test actual controller IDs 1/7.
Useful timing reference: Silicon Labs [Sleeping Nodes training](https://docs.silabs.com/z-wave/1.0.1/z-wave-training-docs/gateway-session4-sleeping-nodes).
This plan is not a normative assertion about all WUN/role/security variants.

Migrate existing `zwrap_options[:mailbox_options]` into verified native init
settings, not runtime Elixir functions. Preserve the existing Grizzly profile's
9 s awake bound, 500 ms idle grace, ≥3 s `more_info` grace, 8 accepted active
slots, and per-node/global bounds (128/1024) where the selected native resource
profile can support them. Upstream standalone defaults (32 global, 3 s idle,
24 h upper pre-TX TTL) may remain explicitly documented for standalone usage.
Set a hard compiled limit and explicit byte/entry budget, including outstanding
wire obligations. Advertise/verify actual capacities; if target constraints
require smaller Grizzly capacity, treat it as an explicit reviewed change or
reject incompatible settings, not silent truncation. Align the wrapper's pending
context cap and callback drain budget (currently 64 sends / 1024 copied events),
including bulk purge/reset. Avoid unbounded scanning, allocation, callback bursts
or a second wrapper queue. Native RD access removes host `classification_ttl`/
`classification_retry`; deprecate these options explicitly, preserve tests via
native clock/RD fixtures. A 250 ms tick may retry pool pressure; actual admission
still uses precise deadline checks. Prefer event-driven polling and bounded work
per turn; ARM/embedded memory/timer budgets require measurement.

### Maintenance, reset and node identity

Quiet **transport** is not the same as empty sleeping mailbox. Preserve the
existing `zipatoZwaveCoreRuntimeIdle`, SQL journal/lease, RD refs/timers and
serial/S2/TS callback guards. Define separate native mailbox pending/active/
closing/terminal facts. A queued sleeping operation alone must not indefinitely
block a coherent SQL snapshot or planned reset. While maintenance held, C must
not drain/observe/write via mailbox process; retain absolute deadlines, expire and
reclassify after reload before sending. Never hold stale RD pointer in a queue entry.
Owner cancel/release during the maintenance pause must take effect before resumed
dispatch: use pure ownership-state mutation safely gated under the lease or an
atomic resume-with-retired-token phase before enabling polling; do not permit
ordinary operations around SQL safety. Reconcile cache/node epoch on committed
reload, rollback, owner death, failed reload and journal recovery. On actual
set-default, reject while wire ownership active (existing busy guard); atomically
freeze dispatch and retire *queued* work for old network before reset. Do not
weaken raw SAPI or native reset ownership guards. Pending owner contexts survive
until typed terminal event/definitive helper loss. No persisted mailbox or replay
on helper restart.

Audit new `mb_enabled` impacts: `STATUS_CHECK_WU_CC_VERSION`, Wake Up Interval
Set/Report, role/SUC and full-width controller identity, failing-node timer,
`mb_purge_messages`, `mb_failing_notify`, and `mb_is_busy` (still a stub in the
upstream branch, used by S2 verification). Port only the legitimate native wake
configuration behavior; do not make "queue nonempty" a global busy flag or purge
interval-zero nodes merely for lacking regular reports. Maintain protocol priority
and fairness without blocking unrelated listening-node work indefinitely. C owns
these decisions; no additional native DB service required.

## 4. Implementation sequence (gated, cross-repository)

1. **M0 — freeze/checkpoint and integration base.** Preserve the parked application
   bytes and manifests, confirm pinned upstream tip through authorized Git access,
   and capture current HEAD/source hashes. Use isolated integration worktrees from
   current parity sources; checkpoint application changes independently or carry
   their snapshot without rewriting history. Reconcile `6030a74` + `5d22499` and
   necessary supporting changes explicitly. Compare the other upstream LR/NCP
   commits by patch equivalence and scope. Do not reset/rebase away current ABI-3,
   input bounds, callback epochs, SQL maintenance or reliability fixes. Keep
   node-list exposure separate until mailbox done. Document upstream authorship
   and imported revisions. Baseline `test-mailbox` evidence above is preliminary.
2. **M1 — import and harden the single C mailbox.** Bring over module/header,
   Contiki process, existing tests and inclusion/remove hooks. Update Makefile,
   ESP-IDF CMake and Rust explicit source list (compile checks only for ESP/target
   until hardware acceptance). Add native ownership/deadline/lease/awake/queue
   contracts and typed state facts as described; implement checked copy of ABI-3
   options and physical bounds (160-byte current app limit, correct NOP, configured
   node range). Reuse native TX and request callbacks without discarding their
   existing lifetime hardening. Native harness uses fake clock, strict fatal
   assertions, ASan/UBSan/leaks; migrate the upstream tests, adjusting those that
   currently assert early synthetic failure as successful cancellation. Add
   deterministic gaps/regressions before switching the Grizzly path. Do not
   enable two automatic WUNMI schedulers in a runnable production profile.
3. **M2 — wrapper protocol and ownership.** Add validated typed mailbox submit,
   release/cancel, leases, status and copied callback variants. Keep one isolated
   owner thread; adapt `pending.rs`, `command.rs`, `core.rs`, `events.rs`, ABI
   handshake/API coverage and `lib/zwrap{,.Controller}.ex`. Separate intentional
   queue lifetime from wire watchdog; install token owner before any native call,
   retain until real terminal facts, bound cancellation before resume. Return
   native capability limits; no duplicate mailbox queue. Unit and actual-helper
   tests must prove missing-callback failure still closes helper, long queued
   work does not trigger 120-second wire watchdog, cancellation/death ordering,
   synchronous callbacks, stale events, and reset/maintenance.
4. **M3 — Grizzly cutover, one coherent companion build.** Delete the actual
   `lib/grizzly/backends/zwrap/mailbox.ex` scheduler and child/monitor state. Replace
   `Connection.transmit` with typed direct submission to native scheduler, carry
   caller deadline and request lane, and release/cancel through native operation
   ID on all terminal paths (`stop_command`, retries, timeout, owner death,
   backend death). Register correlation only after native admission, not sleeping
   acceptance. Keep `matches_command?`, aggregate/session/Supervision handling,
   and explicit app replies. Remove `Backend.finish_wake`, `awake_until` check,
   `Mailbox.activity/wake/invalidate`, host classification generation and manual
   test mode fallback. Directory stays coordinated for SQL; native RD change/reload
   owns classification. Sessions/OTA use explicit native lease intent. Replace
   `Mailbox.stats/set_mode` test introspection with native read-only facts and real
   imported RD fixtures; delete production injection hooks. Typed native events
   support truthful `queued`/expiry/cancel reports and statistics, not ZIP packet
   emulation. No runtime dual-queue switch or fallback. Verify Grizzly legacy
   ZIPGateway profile never loads the native mailbox dependency/artifacts.
5. **M4 — workflows, docs and final acceptance.** Port every applicable
   `test_native/mailbox_test.exs` contract to strict C tests or actual-helper
   integration (below); keep coverage of the prior Elixir behaviors in the right
   owner. Reconcile original and upstream fake-NCP flows, including reliability
   fixes and real sleeping secure inclusion. Update API/README/backends and parity
   ledger: supersede prior Elixir-ownership decisions, document defaults and
   intentional behavior changes. Run complete unchanged-source matrix with
   `make test-mailbox` added, prior six strict harnesses, normal/address-only ASan
   fake-NCP, reduced-node regression, Rust/Clippy, wrapper and native/legacy tests,
   formatting/Credo, assembled host release and backend isolation. Retain
   every failed attempt, manifests, trace diagnostics and exact companion commits.
   Only when native sole-owner cutover and full host acceptance pass, resume the
   paused controller-application work on the new ownership model. Physical radio,
   certification, ARM/Nerves/embedded and firmware recovery remain separate gates.

## 5. Must-pass regression matrix before deleting old scheduler

| Test area | Deterministic and actual-helper acceptance |
| --- | --- |
| Classification/membership | Listening/FLiRS immediate eligibility; sleeping queues; unknown/not-probed/deleted/failing not silently listening; correct Wake Up detection after probe/import; native RD reload invalidates old facts; controller 7 and classic/LR configured limits (including reduced build). No host SQL worker. |
| Deadlines | Caller and port dispatch delay; zero/expired budget; no RF after queued deadline, no renewal on retry; timer rollover/quantization; long queue residence beyond current watchdog; timely logical timeout and genuine later wire completion. |
| Bounded ownership | Global/per-node/byte/active cap and backpressure, payload copy, allocation rejection; simultaneous callback and new submission; no silent loss on increased capacity/bulk purge; typed queue stats. |
| Correlation/fairness | Native queued/admitted distinction; no pre-admission unsolicited match; per-class/endpoint logical lanes through actual app report, multipart empty aggregate and Working; retry and early report ordering; fair across awake/listening nodes; native request timeout starts post-TX. |
| Wake and WUNMI | Root actual secure WUN; valid RX/TX freshness; no enqueue/lease refresh, stale timing or group/foreign/malformed effects; non-1/LR; inclusion suppression, SIS broadcast delivery-only; one deliberate WUNMI after idle; old close callback cannot close fresh session. |
| Leases/OTA | Ordinary async requests no lease; explicit bounded owner session renew/release/death; successful more_info grace ≥3 s, failed/unsent no grace; leases/firmware state never create awake evidence; firmware requests and safe-size replies continue. |
| Cancellation/reset | Unsent cancel prevents RF; active timeout/cancel/death retains wire ownership and correct stats until completion; no false FAIL/ACK; removal/ID reuse and set-default with queued work, busy with active work; late duplicate callbacks cannot complete new attempt. |
| Maintenance | Nonempty sleeping queue can coexist with coherent quiet maintenance; no send during held/faulted journal; deadlines/cancel intent applied before resume; reload/rollback/node deletion/owner death. Maintain original writer/serial/S2/TS guards. |
| Frame/context | Public send options survive queueing; immediate bounded local response preserves original endpoints/scheme/low-power; no stale reply after epoch/awake expiry; raw and native protocol/management paths do not bypass ownership. |
| Workflows | Existing authenticated sleeping-device C flow + Grizzly offline/wake/queued GET/lease/WUNMI, inclusion initial configuration, ignored-to-enabled/LR re-inclusion, S2 report/reset; capture actual traffic/callbacks and correct failure/expiry reasons. No timing sleeps or timeout increase as substitutes for deterministic tests. |
| Deployment | Companion ABI/source checks, production profiles fixed at compile time, no duplicate mailbox process/sleep sender/SQL classifier, startup limits verified, targeted memory/CPU/timer measurements and later physical/target tests. |

## Completion definition

Native mailbox is the only scheduling and awake-state authority in the Zwrap build;
all Grizzly application radio paths and session intents use it. Native queued work
can be removed or expire without ever transmitting, accepted lower-layer work
retains true ownership, and the existing application's logical/response contracts
remain intact. No old network/ID work is sent after removal/reset, no bogus RF success
or timeout/cancellation claims, no new SQLite race and no duplicate WUNMI policy.
All M0–M4 host regressions/validation pass with retained evidence. No declaration of
full Z-Wave compliance, hardware acceptance or ZIPGateway retirement follows merely
from this host migration.
