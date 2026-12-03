# Provisioning identity slice (R10)

> Commit checkpoint: This is a historical planning/validation record. The
> implementation is now committed; see [PARITY_COMMIT_CHECKPOINT.md](PARITY_COMMIT_CHECKPOINT.md)
> for commit order, companion ABI dependencies and evidence limits. Base HEADs,
> dirty-tree manifests and "no commits" statements below describe their capture
> time, not the current checkout.

Follow-on to the accepted mailbox slice. Preserve all dirty work and user mise
files across the three zwrap-experimental checkouts; no commits or backend
retirement. Independent intermittent SmartStart failures are not fixed by this
slice and must remain visible.

## Wire contract and scope

The selected core's `pal/CC_provisioning_list_custom.c`, function
`CC_provisioning_list_add_tlvs`, emits Network Status (type 0x37, noncritical):
`[length=4, classic_id, status, lr_id_msb, lr_id_lsb]`. Classic records have their
8-bit ID and zero LR field; LR records have classic zero and their full LR ID;
missing records have both IDs zero. Confirmed against Silicon Labs' public
zipgateway producer (`src/CC_provisioning_list.c`), not a Serial API 0xff sentinel.

- Decode the four-byte form without dropping LR identity. Preserve the existing
  two-byte/classic contract and classic-field precedence when nonzero; do not
  reinterpret this TLV using another command's extended-ID sentinel.
- Encode LR identities in the four-byte form; keep existing classic encoding.
  Validate supported classic/LR ranges, network-status values and declared TLV
  lengths. Preserve structurally complete unsupported/malformed Network Status
  values as unknown raw extensions, not fabricated identities or statuses.
- Preserve unknown noncritical TLVs and ordering. A truncated TLV must not be
  silently accepted as a successful partial report. Retain the strict shared
  parser's framing behavior; guard native provisioning get/iteration callbacks.
- A terminal provisioning query with invalid metadata returns an explicit error
  and diagnostic, without crashing the backend or inventing a report. Retire that
  completed query slot; this is not inclusion abort or RF cancellation.
- Test classic, unassigned and LR IDs (256, 310, 4000), status variants, mixed and
  unknown extensions, invalid/reserved IDs/statuses, malformed/truncated lengths,
  both provisioning report codecs and actual-helper get/iteration/restart.
- Use existing interview import/provisioning APIs for deterministic fixture
  membership; do not add native CRUD/test port operations or rely on stochastic
  SmartStart inclusion to prove a metadata decoder.

## Acceptance and exclusions

Capture the failing R10 regression before fixing it. Run focused shared/legacy
codec and native callback tests, real-helper fake-NCP provisioning workflows, then
both profiles and the complete unchanged-source host validation matrix. Preserve
failure artifacts and source manifests; do not waive known SmartStart failures.

No C/Rust ABI change is intended. Full SmartStart orchestration/reliability,
provisioning-list mutation semantics, whole-store recovery, secure learn,
NIF/Version/Supervision Working, native audits, targets and radio/certification
remain separate tasks. Public registry PDF fetches were unavailable during initial
research; cite the exact inspected producer and compatibility tests rather than
claiming independently verified normative behavior for every malformed input.

## Outcome

R10's bounded identity/codec/native query repair is implemented. The complete
unchanged-source host matrix passed; the slice report records both accepted
results and earlier standalone-core LR/S2 failures, whose causes remain open.
No overall SmartStart, provisioning mutation, production, target or radio task
acceptance is claimed. Subsequent changes are documentation only.
