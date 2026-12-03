# Mailbox/awake policy implementation report

> **Mailbox ownership superseded:** use the native implementation imported from
> `origin/SRDC-6988-EU_LR`, not the historical Elixir scheduler described below.
> See `PARITY_NATIVE_MAILBOX_MIGRATION_REPORT.md` at the repository root.

> Commit checkpoint: This is a historical planning/validation record. The
> implementation is now committed; see [PARITY_COMMIT_CHECKPOINT.md](PARITY_COMMIT_CHECKPOINT.md)
> for commit order, companion ABI dependencies and evidence limits. Base HEADs,
> dirty-tree manifests and "no commits" statements below describe their capture
> time, not the current checkout.

Scope: `PARITY_MAILBOX_SLICE_PLAN.md`, R6/R9. Follow-on to the accepted receive
slice; no commits, runtime fallback, backend retirement or C/Rust ABI changes.
The three original base HEADs are unchanged. Implementation remains partial
feature parity, not a production-ready replacement or software-only certification.

## Implementation

- Independent, bounded awake observations replace the indefinite marker. The
  default opportunity is nine seconds. Authorized singlecast RX and actual
  successful application TX callbacks refresh it, not leases/native acceptance,
  failed TX, group traffic or unrelated nodes. Wrapper `observed_at` timestamps
  precede backend/worker queues. These are same-VM host timestamps, not exact RF
  timing or a guarantee of physical wakefulness.
- WUNMI sessions require root Wake Up Notifications. Expiry cannot be prolonged
  by leases or global native busy. Admission checks both logical and awake
  deadlines, including delayed backend dispatch; a window rejection queues on the
  original deadline. WUNMI acceptance discards evidence conservatively, not marks
  confirmed transmission/sleep. Existing native quiet-window gating is retained.
- Ordinary async connections no longer acquire one-hour leases. Explicit session
  subscriptions get owner-monitored 120-second leases renewed/reacquired on real
  request/session progress. Actual successful TX with more_info suppresses
  deliberate WUNMI for at least three seconds, not merely one second after queue
  removal. Unsent cancellation/failed TX creates no such grace.
- Unknown/incomplete mode is not listening. Finite-TTL classifications and
  invalidation on native/directory changes replace sticky unknown fallback. One
  linked/monitored worker performs coherent, coordinated SQLite reads without
  blocking other nodes/deadlines. Stale lookup results cannot override newer
  cache versions, invalidation or helper epochs. Routine maintenance reader
  recovery semantics are not weakened or replaced with native CRUD.
- Eligible nodes drain round-robin, one native admission per node per pass, with
  eight default native slots and existing per-node/class serialization. Accepted
  TX reserves its slot through logical timeout/cancel/owner death until its real
  callback. Lost mailbox ownership stops the backend/controller instead of
  reusing the helper with an empty ledger; epoch-tagged admissions reject old
  dispatch. Native rejection, logical expiry and actual completion remain distinct.
- Host mailbox policy options are validated/kept out of native initialization;
  they cannot rename the runtime process or inject classifier/transport functions.

## Validation

Targeted tests cover stale/delayed observations and timers, busy/lease ageing,
lease ownership/renewal, three-second more_info behavior, native callback ordering,
slot retention after owner death, unknown/busy recovery, TTL/invalidation and slow
lookup, fairness, original deadlines and ledger-loss/helper-epoch handling.

The new real-helper/fake-NCP workflow uses controller 7, an explicitly nonlistening
node, controlled offline/online RF availability, real Wake Up Notifications and
captured outgoing traffic. It verifies no queued GET is sent before a wake,
WUNMI is actually submitted after idle, a session suppresses deliberate WUNMI,
and expiry still queues new work until another wake. It does not emulate or
certify a physical device's autonomous inactivity timer.

The receive-only LR fixture had an incomplete :not_probed row that the previous
fallback silently treated as listening. Its known always-listening fixture fact
is now explicit; production unknown rows still queue. The existing interview
import API rejects updates while probing is unblocked; that was not weakened to
make the fixture pass. Complete native node reconciliation remains unfinished.

Initial development failures and logs are retained under
`/tmp/zwrap-mailbox-validation`, including syntax/boolean regressions, fixtures
missing explicit mode/native completion, a lease-expiry/reacquisition assertion,
and one LR SmartStart timing failure that passed in isolation. A retry alone is
not acceptance. The first complete matrix also stopped in the unchanged
standalone core's ignored-to-enabled SmartStart test, before the changed Elixir
code was exercised. The manifest confirms no core implementation bytes changed
in this slice. That intermittent SmartStart failure remains an unresolved software
reliability concern, not a waived test, a fixed defect, or a hardware-only gate.

A subsequent **complete unchanged-source matrix passed**, exit status `0`:
`/tmp/zwrap-mailbox-validation/accepted-matrix`. The earlier failed matrix and its
before/after manifests remain under `final-matrix`; no failure log was overwritten.

| Validation | Result |
| --- | --- |
| Six strict C ASan/UBSan harnesses, node-add regression, legacy Serial API compile | Passed |
| Normal fake-NCP integration | 29 tests, zero failures, one reduced-node-build skip |
| Address-only ASan fake-NCP integration | 29 tests, zero failures, same skip |
| Rust tests, strict Clippy, formatting | 36 tests, passed |
| Wrapper including real-helper integration | 58 tests, zero failures |
| Native Grizzly including sleeping/receive/inclusion workflows | 91 tests, zero failures |
| Legacy Grizzly | 1,184 tests + 53 doctests, zero failures, six exclusions |
| Both warning-as-error production builds/host releases | Passed |
| Backend/dependency/artifact isolation and stale-artifact repair | Passed |
| Formatting, strict Credo, whitespace and provenance guards | Passed |

Reproduction from Grizzly, with the sibling roots exported and the Python crypto
environment on PATH:

```sh
ARTIFACT_DIR=/tmp/another-mailbox-validation PARITY_FULL_ASAN=1 scripts/validate_parity.sh
```

Only documentation changed after this accepted run. The checkpoint
`/tmp/zwrap-mailbox-validation/checkpoint-after-docs.json` is compared against its
accepted manifest to verify implementation bytes remain identical. The original
HEADs/branches and user `mise.toml`/`mise.lock` are preserved. No commits were made.

## Remaining gates

R10 LR provisioning metadata, complete local NIF/Version and Supervision Working
contracts, directory/inventory/provisioning/management/role/lifecycle workflows,
OTA/OTW/recovery and remaining native audits remain open. This slice does not
complete serial handoff/recovery, physical-radio/certification or ARM/Nerves
acceptance. The independently documented full-stack UBSan startup signed-shift
issue is unchanged. Host-green cannot authorize ZIPGateway retirement.
