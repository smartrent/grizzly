# C07–C10: public native inventory and cached inspection

## Scope and ownership

Implemented on the polished mailbox/rebase history (`a06b10b` Grizzly,
`c362f2a` wrapper, `5742386` core). This slice changes Grizzly only: no new C
or Rust API, ABI change, native database CRUD, scheduler, backend selection or
store conversion. Core still descends from `origin/SRDC-6988-EU_LR` at pinned
`d08e72187629b7fc1c640e6fc00078ae79438d2f`.

- **C07:** `Inventory` maps the existing upstream NCP membership callback. It
  validates the controller ID and sorted full-width classic/LR IDs, preserves
  sequence number and list freshness, rejects failed observations, and does not
  add stale resource-directory rows. The existing all-nodes facade merges
  application virtual IDs once. Classic node-list binary layout is preserved;
  the existing extended mask codec is used for LR rather than truncating it.
  Controllers that cannot be represented by the classic wire field are rejected
  by the encoder. Native task reports do not depend on ZIP frame serialization.
- **C08:** failure inventory first requires a latest NCP list, then obtains a
  separate maintenance-coordinated persisted node snapshot. The report excludes
  controller, stale and deleted records. It distinguishes operational failures
  (failing state plus failed flag), failed interviews on listening/FLiRS nodes,
  and unclassified membership. It does not infer RF failure from queue
  deadlines, timeout or ordinary sleeping-node interview failure. The two
  observations are not atomic; application storage and native records are not
  pruned based on them. Outdated membership and denied maintenance produce
  explicit errors rather than empty successful reports.
- **C09:** `Grizzly.Node.get_info` maps the upstream native NM API, including
  cached-only, age-limited and forced-refresh options, local identity, partial
  and unknown cache statuses. Native capability/security/granted-key and raw CC
  bytes survive the mapping. Only `:ok` results replace application storage
  using the resolved node ID, not alias 0. No new host interview trigger or
  age clock is introduced. Native age is a report nibble, not elapsed seconds.
- **C10:** existing NM endpoint requests read the relevant rows under a single
  native maintenance lease. The node's persisted aggregate count and endpoint
  rows agree within that read window. Root is excluded from individual counts;
  incomplete topology is not reported as zero endpoints. Capabilities include
  raw information, secure/controlled CC decoding, aggregate member IDs, known
  capability flag, native probe states and last-update observation. Missing
  directory records do not imply missing NCP membership. Aggregate membership
  can be known while classes are not. Existing coordinated write/reload and
  fail-closed journal are unchanged.

## Lifecycle

Reserve one context-free inventory query through the genuine native callback or
SQL reply. Logical deadlines do not cancel native ownership. A mismatched
node-info target cannot release the slot. A query result carries its attempt
reference and is checked against the connection's original deadline; no fake
TX acknowledgement is emitted. Directory reads use an asynchronous OTP request
pinned to the current helper. They do not block the backend's mailbox or require
the directory worker to call back into a blocked backend. The directory's owner
monitor, transaction timeout, journal and maintenance release still apply.
Other local management is busy during the inventory observation. Direct Zwrap
context-free operations must not be mixed concurrently with their Grizzly facade.

## Evidence and limitations

The focused failing-before tests (`before-queries.log`, `before-node-info.log`)
returned `:unsupported_backend_command` for the previously missing public tasks.
Those tests pass with the new mapping. All logs are retained under the path
recorded in `/tmp/zwrap-inventory-current`.

The actual-helper fixture uses non-1 controller ID 7, classic and LR membership
up to 4000, an offline LR sleeper, a deliberately stale persisted row, persisted
operational/interview failures, root/individual/aggregate records and virtual
membership. It exercises restart and read/reload. The existing controller 1/7
workflow exercises real forced refresh and preserved synthetic DSK, then reset
and fresh membership. Classic inclusion/exclusion checks membership before and
after removal. The first augmented reset run returned `:busy` because the test
had not waited for native idle following refresh; the test now waits on the
existing idle predicate before reset, never retries/reset-overrides busy.

Remaining: qualifying TX failure-to-health transition and persisted recovery,
Grizzly sleeping health/clock policy (existing native dead-node timer and RX
recovery behavior were not changed), secure and sleeping refresh on hardware,
validated richer metadata-edit workflows, full writer/admission and identity
lifecycle audit. No new normative protocol or physical-radio claims are made.
The native cached report still uses its upstream age encoding and interview
behavior. A full controller reset/storage lifecycle repair is a separate slice.
ZIPGateway remains available as a separately compiled profile.

## Accepted host validation

The final implementation commit was tested without source changes:

| Worktree | Exact validated revision |
|---|---|
| Grizzly | `0d564d73627e5e404f20a039f96c7927bf1ec94c` |
| Zwrap | `c362f2aac32b28d70966d9a27e6492448c2f9a36` |
| Core | `5742386a27e8fd03a4e43b6aa94b0d0803796239` |

```sh
export ZWAVE_CORE_ROOT="$(realpath ../zipato-zwave-core)"
export GRIZZLY_ZWRAP_PATH="$(realpath ../zwrap-rust)"
export PATH="/tmp/zwrap-application-venv/bin:$PATH"
ARTIFACT_DIR=/tmp/another-inventory-validation PARITY_FULL_ASAN=1 MAKEFLAGS=-j8 \
  bash scripts/validate_parity.sh
```

Actual run: `/tmp/zwrap-inventory-validation.Hv5VM0/full-matrix-01`, exit **0**.
Before/after manifests match; `source-manifest.json` records exact file hashes.
The core and wrapper implementation histories are unchanged.

| Gate | Result |
|---|---|
| Strict targeted C ASan/UBSan/leaks | 11 passed |
| Legacy Serial API translation unit | Compiled |
| Normal fake NCP | 54 passed, 1 expected skip |
| Address-only ASan fake NCP | 54 passed, 1 expected skip |
| Reduced-node controller integration | 2 passed |
| Rust | 37 passed |
| Zwrap actual-helper suite | 62 passed |
| Grizzly native | 78 passed |
| Grizzly ZIPGateway | 1,195 tests + 53 doctests, 6 excluded |
| Formatting, Clippy, strict Credo | Passed |
| Production profiles, isolation, stale-artifact repair, both host releases | Passed |

Diagnostic scan of 213 logs found no sanitizer report, unexpected assertion,
crash, Python traceback or helper-recovery abort. The serial harness's deliberate
fatal-assertion self-check at `tests/unit/test_serial_tx.c:386` remains expected.
The 300 `SQL Error: Unknown` messages occur in simulator reset initialization
(the same 60 log files exhibited the diagnostic in the prior accepted mailbox
matrix); this pre-existing native cleanup issue is not repaired or certified by
this slice. Expected SUC rejection, offline-probe/wrong-mode and missing optional
fixture configuration diagnostics also remain. `diagnostic-audit.json` retains
matches. Earlier focused failures (obsolete unsupported-command expectation,
missing mock data directory, idle admission, formatting/Credo) remain in the
parent artifact directory. The final source manifest, not those earlier runs,
is the acceptance evidence. Whole-stack UBSan, physical-radio and target
acceptance remain unperformed.
