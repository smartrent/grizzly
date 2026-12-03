# Committed parity checkpoint

This checkpoint records the user-authorized commit organization of the completed
R1/R2/R5/R7, R3/R4/R8, R6/R9 and R10 remediation slices. It is not full
feature-parity acceptance, production authorization or permission to retire ZIPGateway.

## Source identity and history

All three repositories remain on `zwrap-experimental`. Every Git-aware working-tree
file hash was identical before and after organizing the implementation commits:
575 Grizzly paths, 39 wrapper paths and 451 core paths. No implementation bytes
were changed to create the sequence. The original user-owned `mise.toml` and
`mise.lock` contents are included unchanged in a separate tooling commit, as part
of the request to commit all pending changes.

The plans/reports preserve their original validation-time base HEADs and dirty-tree
manifests. Statements below their checkpoint notices such as "no commits" or
"unchanged HEADs" are historical, not descriptions of the current branch tips.
Only Markdown checkpoint notices and this document were added after the checks
listed here. Documentation-only closing commits are not included in the sequence
tables below.

| Repository | Original base | Implementation/test/tooling tip before documentation |
| --- | --- | --- |
| `zipato-zwave-core` | `d486eefc52f716520467eb1cb885197472fde405` | `2b4401641031a69dc1c56f18a8f0d1201b617d7b` |
| `zwrap-rust` | `523de1a96453ccfe6d1beab6c0cf3128b31d58c7` | `964aa6ba80becca876dda088fe93f94503ce4dfc` |
| `grizzly` | `a40edde7d150345bcf79c432b160ccfca4848ea8` | `923aea24f40bb9da2448256ae61e655784b95887` |

## Reviewable commit sequence

### zipato-zwave-core

| Commit | Change |
| --- | --- |
| `1a3e13d215d9` | fix: validate Application Update frames before decoding |
| `8a81d998cd75` | fix: bound node-info command-class callback data |
| `d2d6f61dada5` | test: use actual controller identity and protocol idle in NCP fixtures |
| `e652e5ac60b6` | feat: preserve RF context and explicit reply options in ABI 3 |
| `2b4401641031` | fix: stop advertising unimplemented native application handlers |

### zwrap-rust

| Commit | Change |
| --- | --- |
| `0697f4c76637` | feat: expose bounded cached and refreshed node information |
| `32675440f69d` | feat: carry ABI 3 receive context and explicit application replies |
| `964aa6ba80be` | fix: timestamp RX and TX completion before subscriber queuing |

### grizzly

| Commit | Change |
| --- | --- |
| `4641f4c4359e` | build: validate sibling parity sources with failure-safe provenance |
| `132f1490d4ef` | fix: consume native inclusion byte lists without synthetic frames |
| `cd40e6d2b15f` | fix: preserve absolute deadlines through native queues and retries |
| `86f06e443b82` | feat: normalize native receive routing and report real Supervision outcomes |
| `a1b2de7bebf2` | fix: bound awake evidence and refresh native classifications fairly |
| `0f746b1a11de` | fix: retain LR provisioning identities across reports and restart |
| `7ed50f3c6272` | test: exercise inclusion, receive and sleeping workflows through the helper |
| `923aea24f40b` | chore: refresh Erlang toolchain resolution and lock entries |

## Cross-repository dependency order

- Wrapper node-info commit `0697f4c76637` uses the producer
  bound introduced by core `8a81d998cd75`; that pair still used ABI 2.
- Core `e652e5ac60b6` expands receive metadata to ABI 3.
  Rebuild it with wrapper `32675440f69d` or later; do not pair
  an ABI-3 core callback layout with an ABI-2 consumer.
- Grizzly receive commit `86f06e443b82` requires
  the ABI-3 wrapper receive and explicit-response options.
- Grizzly mailbox commit `a1b2de7bebf2` requires wrapper
  observation timestamps from `964aa6ba80be` or later.
- The final tips are one companion source set. This is compile-time backend
  selection, not runtime switching, fallback or store conversion.

## Validation evidence and limits

The previously accepted full host matrix remains the one described in
`PARITY_PROVISIONING_SLICE_REPORT.md`, captured before these commits. Its source
bytes were preserved; its historical revision metadata was not rewritten to claim
a new full-matrix run. Failed SmartStart/LR/S2 attempts and their manifests remain
part of that evidence. A later green run does not resolve those failures.

After organizing the code commits, the following checks were rerun successfully:

| Check | Result |
| --- | --- |
| Six strict native ASan/UBSan harnesses, node-add regression, legacy Serial API compile | Passed |
| Rust unit tests and strict Clippy | 36 tests, zero failures |
| Wrapper including actual-helper integration | 58 tests, zero failures |
| Native Grizzly including fake-NCP workflows | 94 tests, zero failures |
| Legacy Grizzly | 1,192 tests + 53 doctests, zero failures, six exclusions |
| Source-manifest regression tests | Two tests, passed |
| Elixir/Rust formatting and shell syntax | Passed |
| All original source hashes and branches | Preserved |

Normal/address-only-ASan standalone fake-NCP suites and production release
isolation were not rerun solely for commit organization; their latest full-matrix
results are historical evidence in the provisioning report. No new physical-radio,
certification, full-stack UBSan, ARM/Nerves or firmware-recovery acceptance is
claimed. Intermittent ignored-to-enabled/LR SmartStart and S2 leak/reset failures
remain unresolved. No backend was retired and no commits were pushed.

Commit-organization snapshots, before/after source manifests and focused-check logs
were retained outside the checkouts at:

`/tmp/zwrap-commit-sequence.guUd7o`

These temporary artifacts are environment-local, not durable test infrastructure.
Grizzly holds the canonical slice plans/reports and checkpoint, copied into both
companion repositories. Repository-specific historical ledger differences are retained.
