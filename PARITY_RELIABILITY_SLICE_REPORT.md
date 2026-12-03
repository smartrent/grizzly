# SmartStart/S2 reliability implementation report

Scope: `PARITY_RELIABILITY_SLICE_PLAN.md`. This is a bounded reliability repair,
not full SmartStart/task parity or production acceptance. Starting committed
companions are Grizzly `14059f4`, wrapper `099ef55`, core `5b77719`, on
`zwrap-experimental`. No commits, ABI/store-format changes, runtime fallback,
backend retirement or deployment changes are part of this slice.

## Investigation and limits of attribution

Earlier reports describe ignored-to-enabled SmartStart, LR inclusion and S2
leak/reset failures. Their old `/tmp` logs are absent in this environment; those
historical failures cannot be attributed from unavailable traces.

Six fresh, unchanged baseline runs of the three original targets all passed
(18 workflow executions). This does not reproduce or close the historical
intermittents. Fresh attempts, native stderr, Serial API/RF logs and HTTP states
are retained separately under the artifact root below.

Controlled TX callback delay (120 ms instead of the simulator's default 10 ms)
then reproduced a concrete native reset race in the original leak-sensor flow:

1. The simulator logs outgoing Wake Up No More Information when it handles the
   send, before the real native TX-completion callback.
2. The test observes that HTTP log and immediately requests set-default.
3. Set-default accepts while transport/serial ownership is outstanding; reset
   reinitializes that state before the genuine callback is processed.
4. The helper aborts with `Unresolved or malformed serial TX; helper recovery
   required`. The other two delayed-callback workflows pass.

This is an established reset-admission defect, not evidence that every earlier
HTTP-state timeout or LR/ignored SmartStart failure had this cause.

## Captured LR timeout: S2 sender-sequence collision

The third full matrix reproduced the original LR inclusion timeout in
`test_long_range_removal_with_empty_node_info`, on its first inclusion (before
removal). The new retained trace establishes a simulator wire defect:

- The fake device copied the controller's `0x43` Nonce Get sequence into its
  Nonce Report. Its independent encrypted-frame counter was also at `0x43`.
- The following encrypted Transfer End reused `0x43`. The native implementation
  first registers the Nonce Report sequence (`S2_register_nonce`), then correctly
  rejects the encrypted duplicate (`S2_decrypt_msg` / `S2_verify_seq`). Inclusion
  consequently waits and times out. RF/HTTP fake-device `included`/`secure` flags
  were not proof that native security bootstrapping completed.
- The selected core's `S2_send_nonce_get`/`S2_send_nonce_report` use the sender's
  counter, shared with encrypted frames; a report is not an echo token.

The fake device now allocates Nonce Get, Nonce Report and encrypted-message
sequences from one sender counter, with byte rollover. Do not weaken native
replay/duplicate rejection, change native crypto, or add native PRNG controls.
Three unit regressions cover the captured `0x43` collision, every peer sequence
(256 subcases), rollover and nonce-get/encrypted-echo continuity. They fail before
and pass after the fix.

A permanent real-core workflow forces the incoming Nonce Get sequence at the
fake-device receive boundary to collide with its next sender value. This chooses
a legal peer sequence without controlling native randomness or adding a port
API. Before repair it deterministically reproduces the same 35-second LR timeout;
after repair it completes inclusion/exclusion/re-inclusion in three consecutive
runs. The unchanged original target triplet also passes after the sequence fix.

This attributes the fresh captured LR failure and forced equivalent. It does
not retroactively attribute unavailable historical logs or prove every earlier
ignored-to-enabled/HTTP-state failure had the same cause.

## Native reset admission

- Share the existing owner-thread idle observation with set-default admission.
  The predicate includes NM, application TX, request waits, security/fragment
  work, tracked serial ownership, RD readiness, raw SAPI and maintenance state.
- Return the existing `REQUEST_STATUS_BUSY` before invoking reset when that
  boundary is not quiet. Observation does not drain, cancel or retire work.
- Rejected reset leaves the original TX owned until its genuine callback. A
  later caller can request reset after actual drain; acceptance still differs
  from asynchronous set-default completion.
- Add a real-core deterministic regression whose in-process fake NCP holds a
  genuine callback until explicitly released, with no timing sleep. Original
  code returns accepted (`0`) instead of busy (`2`); repaired code rejects reset,
  delivers the original completion exactly once, then resets successfully.
- Every existing strict maintenance `busy()` assertion also checks reset refusal
  while protocol/timer/callback ownership is live.
- The original leak test now waits on the already-public native idle observation
  before its deliberate reset, instead of treating an RF log as completion.
  Existing inclusion/report/HTTP timeout budgets were not increased.
- Wrapper documentation names the busy/acceptance/completion distinction; no
  wrapper implementation or public C function/event addition was required. Its
  actual-helper missing-callback test also verifies reset stays busy without
  inventing either TX or reset completion.

The first post-fix deterministic test exposed a fixture limitation: its server
accepted only one TCP connection, whereas reset reconnects. The fixture now
accepts reconnects against the same NCP. That failed attempt is retained; no
production transport workaround was added.

## SmartStart simulator callback ownership

Deterministic manual-timer tests found three separate simulator defects:

- A search queued before stop/start could run in the new listen session and
  create an additional recurring search chain.
- A queued learn notification from the old session could prime the new session.
- A queued notification could prime a device after its learn mode was cancelled.

Searches/notifications now carry a listen generation. Stop, HOME_ID inclusion and
set-default invalidate old work. A simulator-only lock makes generation checking,
priming and rescheduling consistent with mode changes; callbacks also recheck
current device learn mode. Repeated enable retains one search chain. Three
regressions fail before the fix; all four manual-timer cases pass afterward.

These are established simulator defects, not proof that they caused the missing
historical LR/ignored-to-enabled failure logs. Pending accepted native RF work is
not cancelled by these simulator priming-generation changes.

## Retained evidence and trace correctness

- `FAKE_NCP_ARTIFACT_DIR` enables per-test unique artifact directories outside
  the core checkout. Capture process arguments/PIDs, monotonic command/event
  observations, native stderr, consumed/pending events, HTTP state and bounded
  Serial API/RF snapshots before teardown. Failed HTTP captures record their
  own error rather than replacing the test's original failure.
- The full parity script enables separate normal/address-only-ASan trace roots.
  Repeated attempts never reuse a test artifact directory.
- Simulator traffic IDs were allocated before the append lock and could collide
  across callback/HTTP/serial threads. Allocate ID, observation timestamps and
  append under one lock. Tests check the locking boundary and concurrent cursor
  uniqueness/order. Add host-monotonic `observed_at`; these are not RF timestamps.
- A post-matrix artifact audit also exposed the fake TCP server's peer-close
  path: connection-reset/broken-pipe exceptions escaped its connection handler
  and could terminate the accept loop. Treat only those peer-disconnect errors
  as connection end; unexpected errors still propagate. Three deterministic
  regressions cover peer reset, closure during ACK, subsequent-client service
  and non-suppression of unrelated errors. Two fail on the original handler.
- These traces are for synthetic local fixtures and can contain test protocol
  material. They are not production secret logging or an instruction to collect
  real network keys.

## Validation

Focused checks passed: the held-callback reset regression, strict native
maintenance harness, four manual-timer cases and two trace-log cases. The
original three workflows passed three subsequent runs (nine executions), plus
one delayed-callback run (three executions), with unchanged original budgets.
Retain all preceding failing-before and fixture-debug attempts.

The first unchanged-source full matrix passed all native strict harnesses,
normal/address-only-ASan integration (36 tests each, one reduced-node skip each),
Rust tests and strict Clippy. It then failed the wrapper's existing reset test:
that fixture requested reset immediately after abort acceptance, with probing
still outstanding. It now waits on the actual idle observation, without retrying
reset or weakening the busy guard. The new missing-callback wrapper regression
ensures the busy path is still observable.

That matrix also exposed a controlled-NCP fixture thread traceback on expected
peer reset/teardown, despite its test returning success. The fixture now handles
peer disconnects, accepts reconnects, joins its thread and fails on unexpected
thread errors. The first matrix is retained, not accepted or relabeled green.

The second matrix returned exit status zero and passed all test/release checks.
It is not the final accepted source set: the post-run artifact audit found
truncated fake-server thread-exception prefixes in ignored-to-enabled teardown
stderr. A diagnostic-only teardown-grace attempt passed without reproducing the
prefix; the targeted peer-reset/broken-pipe tests independently established the
accept-loop defect above. Do not infer that the truncated prefixes or older
inclusion timeouts have a proven common cause. The matrix and post-review record
are retained under `full-matrix-02` and `post-matrix-02-review.json`.

The third matrix failed the original LR inclusion target (39 tests, one error,
one reduced-node skip), providing the fresh sequence-collision trace above.
Before/after source identity matched. Its failure is retained under
`full-matrix-03`, along with the failing-before forced sequence workflow and
unit regressions. This failure was investigated and fixed, not retried as proof
of resolution.

The final **unchanged-source full host matrix passed**, exit status `0`, under
`/tmp/zwrap-reliability-validation.LckmlZ/full-matrix-04`:

| Validation | Result |
| --- | --- |
| Six strict C ASan/UBSan harnesses, node-add regression, legacy Serial API compile | Passed |
| Normal fake-NCP integration, including forced-collision and held-callback workflows | 43 tests, zero failures, one reduced-node-build skip |
| Address-only-ASan fake-NCP integration | 43 tests, zero failures, same skip |
| Rust tests / strict Clippy / formatting | 36 tests, passed |
| Wrapper including actual-helper integration | 58 tests, zero failures |
| Native Grizzly including actual-helper LR/receive/mailbox/provisioning workflows | 94 tests, zero failures |
| Legacy Grizzly | 1,192 tests + 53 doctests, zero failures, six exclusions |
| Strict Credo, formatting, whitespace and source-manifest guards | Passed |
| Both warning-as-error production builds and assembled host release isolation | Passed |
| Backend/dependency/artifact separation, stale-artifact repair and unspecified-target rejection | Passed |

A post-run scan of all retained matrix logs found no Python thread tracebacks,
AddressSanitizer errors or UBSan runtime-error diagnostics. Source identity was
verified again before final documentation. Only Markdown report/status copies
were changed afterward; the final checkpoint is compared with the accepted
manifest to verify every implementation byte and original HEAD/branch remains
unchanged. User `mise.toml`/`mise.lock` are unchanged. No commits were created.
This is host acceptance of this bounded slice, not full task/hardware parity.

Reproduce from Grizzly with the sibling source roots exported and a Python
environment containing `cryptography` on PATH:

```sh
ARTIFACT_DIR=/tmp/another-reliability-validation PARITY_FULL_ASAN=1 scripts/validate_parity.sh
```

The standalone maximum-node build was not rerun. Physical radio, certification,
ARM/Nerves and full-stack UBSan startup acceptance are not implied.

Artifact root: `/tmp/zwrap-reliability-validation.LckmlZ`. Starting source
manifest, toolchain, crypto-environment installation, baseline/reproduction
logs, deterministic before/after logs and per-test captures are retained there.
Temporary evidence is environment-local; this report preserves the conclusions
if those files are later unavailable.

## Still open

The fresh LR timeout has an established sequence-collision cause and regression.
Uncaptured historical ignored-to-enabled/LR/S2 HTTP-state failures cannot all be
attributed or waived by these fixes. This slice establishes narrower defects
and regression coverage, not universal SmartStart/S2 reliability. Full secure
learn/inclusion/security metadata, autonomous application adoption, role and
provisioning mutation workflows, full lifecycle/serial handoff/OTW recovery,
remaining native audits and the startup full-stack UBSan signed-shift issue
remain open. Physical radio, certification and ARM/Nerves acceptance remain
unperformed. ZIPGateway is retained.
