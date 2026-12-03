# Provisioning identity implementation report (R10)

> Commit checkpoint: This is a historical planning/validation record. The
> implementation is now committed; see [PARITY_COMMIT_CHECKPOINT.md](PARITY_COMMIT_CHECKPOINT.md)
> for commit order, companion ABI dependencies and evidence limits. Base HEADs,
> dirty-tree manifests and "no commits" statements below describe their capture
> time, not the current checkout.

Scope: `PARITY_PROVISIONING_SLICE_PLAN.md`. This is a bounded follow-on to the
mailbox slice, not completion of SmartStart or feature parity. Current checkouts
remain on zwrap-experimental with unchanged base HEADs (Grizzly a40edde, wrapper
523de1a, core d486eef). All prior dirty work and user mise changes are preserved;
no implementation commits, C/Rust ABI changes or backend retirement.

## Implemented

- `lib/grizzly/zwave/smart_start/meta_extension.ex` now consumes the full LR node
  ID from four-byte Network Status values when the classic byte is zero. The
  TLV's own zero-byte convention is used, not another command's 0xff sentinel.
  Classic/two-byte decoding and nonzero classic-byte precedence remain compatible.
- LR encoding uses length four, classic zero and a big-endian 16-bit identity;
  classic encoding remains length two. Supported IDs match Grizzly's existing
  ranges (unassigned zero, classic 1..232, LR 256..4000). The Network Status type
  now names its actual three statuses rather than inclusion-setting statuses.
- Complete unsupported Network Status shapes/statuses/IDs are preserved as raw
  unknown extensions, with neighbors and ordering intact. Strict TLV framing still
  rejects truncation instead of returning a misleading partial list.
- Native provisioning get/iteration callbacks guard metadata decoding. A terminal
  query with malformed TLVs produces `:invalid_provisioning_metadata` and a bounded
  native-error diagnostic, not a backend crash or fabricated report. That completed
  local query slot is retired so another query can proceed; this is not inclusion
  abort, accepted-RF cancellation or a change to native operation ownership.
- No native API/store change was needed: the selected core already emits the
  correct classic/LR fields. The Rust wrapper already preserves the full TLV bytes.

## Protocol evidence and limits

The wire layout was read directly in the selected core's
`pal/CC_provisioning_list_custom.c`, `CC_provisioning_list_add_tlvs` (lines 94–120),
and matches Silicon Labs' public producer:
https://github.com/SiliconLabs/zipgateway/blob/master/src/CC_provisioning_list.c

The producer writes `[classic_id, status, lr_id_msb, lr_id_lsb]`: only the active
identity is nonzero; no directory match yields both zero. Public registry PDF
retrieval failed (403/404/timeout), so normative behavior for contradictory fields
is not independently claimed. Existing classic precedence is explicitly retained,
including previously tolerated unused-field padding. This is not certification of
arbitrary malformed peer behavior or complete provisioning metadata semantics.

## Regression and integration evidence

- New codec regressions failed before the fix: an LR ID decoded as zero and LR
  encoding raised invalid-iodata. Original 35 codec tests passed before changes;
  the focused codec suite now passes 43 tests.
- Shared tests cover 256/310/4000, classic/unassigned forms, all known status bytes,
  malformed/truncated lengths, reserved IDs/statuses, unknown critical/opaque data,
  neighboring TLVs, and both provisioning report codec round trips.
- Native callback tests exercise get and iteration, large unknown metadata, typed
  failure on truncation, backend survival and immediate subsequent valid queries.
- `test_native/provisioning_integration_test.exs` uses the real Rust helper and
  fake NCP with controller 7, classic 2, LR 310 and an unassigned provision. Existing
  interview import supplies deterministic cached DSK/node associations, while both
  included IDs are also in the simulated NCP inventory. Get/iteration, raw native
  bytes, a 100-byte opaque TLV and same-store helper restart all pass. This fixture
  proves cache-backed metadata, not radio inclusion/security bootstrapping.
- The existing S2 LR inclusion workflow additionally verifies real Grizzly get and
  iteration report node 310 and retain the opaque TLV after successful inclusion.
  That strengthens the genuine workflow boundary without claiming the independent
  intermittent SmartStart reliability issue has been solved.
- The restart fixture initially exited with Registry shutdown because it was still
  subscribed. It now unregisters its event registrations before intentional runtime
  shutdown. No production event/lifecycle workaround was added for that test.

## Validation status

Targeted shared codec, native callback, restart and S2 LR checks passed. A complete
native preflight passed 94 tests; strict Credo passed. Logs and starting provenance
are retained under `/tmp/zwrap-provisioning-validation`.

The first full matrix stopped in the unchanged standalone C/fake-NCP suite: LR
inclusion timed out in `test_long_range_removal_with_empty_node_info`, and
`test_s2_authenticated_leak_reports_and_set_default` timed out waiting for HTTP
state. Those failures occurred before the changed Elixir code ran. No native or
wrapper implementation bytes were changed in this slice. Their causes remain
unresolved; a later pass does not repair or waive those software reliability gaps.
The failed run and manifests are preserved under `final-matrix`.

A subsequent **complete unchanged-source host matrix passed**, exit status `0`,
under `/tmp/zwrap-provisioning-validation/accepted-matrix`:

| Validation | Result |
| --- | --- |
| Six strict C ASan/UBSan harnesses, node-add regression, legacy Serial API compile | Passed |
| Normal fake-NCP integration | 29 tests, zero failures, one reduced-node-build skip |
| Address-only ASan fake-NCP integration | 29 tests, zero failures, same skip |
| Rust tests, strict Clippy and formatting | 36 tests, passed |
| Wrapper including actual-helper integration | 58 tests, zero failures |
| Native Grizzly including provisioning/inclusion/receive/mailbox workflows | 94 tests, zero failures |
| Legacy Grizzly including shared codec regressions | 1,192 tests + 53 doctests, zero failures, six exclusions |
| Both warning-as-error production builds and host releases | Passed |
| Backend/dependency/artifact isolation and stale-artifact repair | Passed |
| Formatting, strict Credo, whitespace and provenance guards | Passed |

Reproduce from Grizzly with the sibling roots exported and a Python environment
containing `cryptography` on PATH:

```sh
ARTIFACT_DIR=/tmp/another-provisioning-validation PARITY_FULL_ASAN=1 scripts/validate_parity.sh
```

Only documentation changed after this accepted run. The checkpoint
`/tmp/zwrap-provisioning-validation/checkpoint-after-docs.json` is compared with
the accepted manifest to verify every implementation byte remains unchanged.
Original HEADs/branches and user `mise.toml`/`mise.lock` are preserved. No commits
were created.

## Still open

Intermittent ignored-to-enabled/LR SmartStart and the observed S2 leak/reset
failure remain unresolved software concerns. Full SmartStart/inclusion/provisioning mutation workflows, local
NIF/Version/Supervision Working, directory/role/lifecycle APIs, OTA/OTW, persistence
recovery and remaining native audits are not closed. Full-stack UBSan startup
signed-shift, physical/certification and ARM/Nerves gates remain. ZIPGateway stays
until task, deployment and legacy-support retirement gates are explicitly met.
