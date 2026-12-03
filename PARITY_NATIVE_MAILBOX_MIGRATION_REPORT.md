# Upstream native mailbox integration and history checkpoint

## Source provenance

The authoritative core base is the locally available tracking ref
`origin/SRDC-6988-EU_LR` at
`d08e72187629b7fc1c640e6fc00078ae79438d2f`. Remote freshness was not
verified because authenticated remote access is unavailable. The real upstream
commits are ancestors, not copied patches or a merge after our work. In
particular, `6030a74` (native mailbox), `5d22499` (inclusion wake session),
`638cbc6` (NCP node inventory) and their preceding bitmap, node-limit,
empty-NIF and SmartStart fixes are retained with upstream authorship.

Core `zwrap-experimental` was rebased in an isolated worktree. The 23 distinct
local commits after the former equivalent EU/LR pair were replayed onto the
upstream tip, preserving commit subjects/authors. The two local patch equivalents
`e0369b1` / `121b1ea` are replaced by actual upstream `071b885` / `d08e721`.
Rebase conflicts retained the upstream mailbox and node list implementation,
local RF bounds, callback/maintenance ownership and simulator reliability work.
No force push was performed. Original dirty core state (all source files and
untracked plans) is reachable at:

- `backup/zwrap-experimental-before-native-mailbox-rebase-20261202-164506` (`9347f5f791524e81c4e7f4a612cbf299046a3d56`)
- Original pre-rebase committed core tip: `6f4a3ec` (parent of backup).
- Replayed prior local core tip: `e42f6e8`.

Paired checkpoints:

| Repository | Paused application checkpoint | Native mailbox integration |
|---|---|---|
| Core | `0c2e48b` | `e027aa8`, `b0c5001` |
| Zwrap | `e28d707` | `f20298b` |
| Grizzly | `7b217b3` | `3881d8a` |

The older application validation is historical; checkpointing is not a decision
that the parked feature slice is complete. The three repositories remain
separate, with no backend switching or store conversion. ABI 4 is required in
the paired native release. All three implementation branches were committed
locally; the existing ZIPGateway profile remains available.

## Implementation and ownership

Use the upstream `zipato_zwave_core_mailbox.c` / `zipato_mailbox_process` as
sole scheduler. Preserve its 32-entry RAM-only global FIFO, 24-hour maximum
unsent TTL, 3-second idle grace, 30-second stalled interval, 250 ms tick and
NM/RD priority. Remove Elixir's mailbox process, SQL classifier, policy timers,
mode overrides and automatic WUNMI. Nonempty former host mailbox options are
rejected rather than silently reinterpreted. See `docs/backends.md`.

The host integration adds only bounded deadline mapping, admission and terminal
observations, caller release/cancellation and response-lane retention, native
session lease intent and coordinated maintenance. An accepted wire operation
remains owned until genuine completion. Native queued acceptance is not an RF
ACK; Grizzly correlates reports only after admission in observation order and
checks the request attempt and logical deadline again. Explicit RF replies
retain ABI-3 endpoint/security context and do not wait in sleeping queues.
Rust has no competing queue or wake policy; it retains copied contexts through
native retirement and starts a separate wire watchdog at transport admission.

Direct upstream send/request classification is retained. Host-managed unknown
or incomplete RD records wait for coherent facts instead of pretending to be
listening. Native enqueue/lease renewal does not create RF awake evidence.
The upstream direct root WUN, SIS broadcast and inclusion suppression behavior
is retained. Interval-zero or missed wake checks do not purge work independently
of its deadline. Native SQL maintenance freezes mailbox dispatch, accepts pure
RAM release intent, and invalidates queued identities on committed reload.
The restored upstream node-list API is wrapped through copied bounded callbacks
and the maintenance guard; no new Grizzly directory workflow is developed.

## Validation and retained failures

Before rebase, the first secure sleeping workflow reached genuine WUNMI and TX
completion but failed the reset idle guard. The newly activated native
`sleeping_node_is_in_firmware_upgrade` lookup retained an RD reference. The
strict unit regression failed before repair at `refCnt == 0` and passed after
releasing the reference, including flagged firmware mode. The same real
secure-sleeping integration test passed after the repair; no reset guard or
wait timeout was weakened.

Prior intermediate failures are retained (first build undeclared RD helper,
control range test, scripted event timestamp mismatch, full core sleep/idle
failure). Passing unrelated retries are not accepted as fixes. Before rebase
62 Grizzly scripted/actual-helper tests and 61 wrapper tests passed. After
rebase the strict C mailbox and node-list harnesses passed; 37 Rust tests
passed. All those checks precede the final full matrix, so do not treat old
source evidence as final acceptance. Physical radio, target, OTA, certification,
full-stack UBSan and remaining parity/retirement gates remain open.

Evidence root: `/tmp/zwrap-native-mailbox-implementation.xIk1PV`. The `upstream-history/` subdirectory holds the original
source manifest, backup ref, patches/untracked archives, rebase log, range-diff
and final graph. The `ref-lifetime-regression/` directory holds the exact
before/after implementation and sanitizer outputs. The final unchanged-source host matrix is accepted as recorded below.

## Final rebase and mailbox host acceptance

The first post-rebase full matrix (`rebased-full-matrix-01`) passed all strict
C harnesses and the normal 55-test fake-NCP suite, but failed the reduced-node
controller inventory test. The merged EU/LR `ZW_MAX_NODES=310` configuration
also capped `ZW_LR_MAX_NODE_ID`, and the upstream full inventory builder,
bounded Serial API bitmap reader and semantic decoder reused that local limit.
Consequently the inventory omitted actual NCP members above 310. The
before/after source manifests of this failed run match; its failure is retained.

A separate deterministic reduced-node build of the existing upstream
`test_node_list_reports.c` failed before the repair at the eight-member
inventory check (line 93). The fix distinguishes the full protocol inventory
bitmap (`MAX_LR_NETWORK_NODEMASK_LENGTH`, 469 bytes) from the configured local
node limit. Only full inventory callers use the full capacity. The bounded
Serial API reader still honors smaller destination capacities, and RD/mailbox
admission still uses the configured node limit. No table size, persistence
format, transport eligibility or ABI change is made. The same deterministic
sanitizer harness and the two reduced-node real-core tests passed after the
fix, including membership above 310 and the existing local acceptance limits.
Core commit: `8f8429e`. Grizzly commit `f02fe4d` adds the reduced-node inventory
harness to the matrix and simplifies the deadline predicate to resolve a strict
Credo finding without changing its semantics. The failed preflight logs are
also retained. No timeout or acceptance assertion was relaxed.

Final accepted run: `rebased-full-matrix-02`, using `PARITY_FULL_ASAN=1` and
`MAKEFLAGS=-j8`. Exit status: **0**. All three worktrees were clean and the
source/branch identity stayed unchanged from preflight to the final gate.

| Check | Result |
|---|---|
| Strict native ASan/UBSan/leak checks | 11 passed (including node-add, default/reduced node-list and default/reduced native mailbox) |
| Legacy Serial API translation unit | Compiled |
| Normal fake-NCP integration | 55 discovered, 54 passed, 1 reduced-build skip |
| Reduced-node controller ASan integration | 2 passed, including full NCP inventory |
| Full address-only-ASan fake-NCP integration | 55 discovered, 54 passed, 1 reduced-build skip |
| Rust unit tests / formatting / strict Clippy | 37 passed; checks passed |
| Elixir Zwrap with actual-helper integration | 62 passed |
| Native Grizzly with actual-helper integration | 72 passed |
| ZIPGateway Grizzly regression suite | 1,192 tests and 53 doctests passed; 6 excluded |
| Both production warning-as-error builds and assembled host releases | Passed, including stale-artifact repair, fixed backend selection and unspecified cross-target rejection |
| Formatting, strict Credo, source-manifest tests and whitespace gates | Passed |

The secure sleeping-device workflow passed in both normal and address-only-ASan
runs after the RD reference-lifetime repair. Relevant host regressions cover
native FIFO delivery, deadline expiry, held application-response lanes,
release/callback ownership, inclusion sleep suppression, native session holds,
maintenance freeze and cancellation. The old Elixir scheduler is absent; no
second automatic WUNMI sender is introduced. The lower native transport still
owns accepted work. The upstream node-list API remains intact and bounded;
Grizzly's public inventory workflows are a later parity slice.

Diagnostic audit: all 213 retained matrix logs were scanned and reviewed.
The intentional fatal-assertion self-check and SUC-rejection, optional missing
fixture config, wrong-radio-mode rejection and offline-probe diagnostics were
classified rather than counted as unexpected failures. No unexpected sanitizer
report, assertion failure, traceback, helper-recovery abort or crash was found.
No separately emitted ASan report files were present in the integration build.
This is not whole-stack UBSan acceptance; the previously documented startup
signed-shift issue remains open.

Exact accepted revisions (before documentation-only recording):

- grizzly: `f02fe4de4bd435deb203cbae1c39dff55490cc36`
- zwrap-rust: `e044df61615ff4d070095f16773a384b274eba73`
- zipato-zwave-core: `8f8429ec844c640642d6fd3bf4bd446d68885690`

Artifacts: `/tmp/zwrap-native-mailbox-implementation.xIk1PV/rebased-full-matrix-02` (`source-manifest.json`, before/after manifests, `exit-status`,
`diagnostic-audit.json`, all test/release logs and per-test fixture observations).
The failed matrix, reduced-node failing-before/passing-after harness outputs and
corrected focused integration logs remain in `/tmp/zwrap-native-mailbox-implementation.xIk1PV`. The accepted manifest is
not rewritten to make later documentation HEADs appear tested.

**Acceptance boundary:** the current rebase and upstream mailbox migration's
host matrix is complete. P01/P02 physical sleeping-device/OTA behavior,
additional request/operation lifecycle contracts, full controller task parity,
production recovery and actual target/hardware/certification gates remain open.
The user-directed upstream policy supersedes the former Elixir scheduler's
specific capacity/fairness/timing defaults; do not restore that scheduler to
satisfy historical proposals. ZIPGateway retirement remains unauthorized.
