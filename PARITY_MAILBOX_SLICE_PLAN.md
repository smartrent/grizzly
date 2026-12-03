# Mailbox/awake policy slice (R6/R9)

> **Mailbox ownership superseded:** use the native implementation imported from
> `origin/SRDC-6988-EU_LR`, not the historical Elixir scheduler described below.
> See `PARITY_NATIVE_MAILBOX_MIGRATION_REPORT.md` at the repository root.

> Commit checkpoint: This is a historical planning/validation record. The
> implementation is now committed; see [PARITY_COMMIT_CHECKPOINT.md](PARITY_COMMIT_CHECKPOINT.md)
> for commit order, companion ABI dependencies and evidence limits. Base HEADs,
> dirty-tree manifests and "no commits" statements below describe their capture
> time, not the current checkout.

Follow-on to the accepted receive-context slice. Preserve the dirty three-repository
baseline, compile-time backend isolation and user-owned mise files. No native CRUD,
runtime fallback, commits or ZIPGateway retirement are authorized.

## Scope and design

- Separate finite host-monotonic awake evidence from logical leases that only
  suppress deliberate Wake Up No More Information (WUNMI). Use a conservative
  nine-second default observation window, not a guarantee of physical wakefulness.
- Stamp relevant RX/TX at the first BEAM wrapper observation, before backend or
  receive-worker queuing. Refresh evidence from
  authorized singlecast RX and actual successful application TX completion, never
  native acceptance, retries, leases, group traffic or unrelated nodes' activity.
  Enforce freshness again at dispatch; stale timers/events cannot resurrect it.
- Only Wake Up Notifications establish a WUNMI session. Successful WUNMI admission
  discards awake evidence conservatively; it does not prove transmission or sleep.
  Retain native quiet-window gating, but busy cannot keep evidence alive forever.
- Remove ordinary async-connection leases. Explicit session subscriptions obtain
  finite, owner-monitored leases, renewable on actual session/request progress.
  more_info suppresses deliberate WUNMI for at least three seconds after confirmed
  successful TX, not after unsent queue cancellation or logical timeout alone.
- Unknown/incomplete classification is not listening. Queue unknown nodes unless
  fresh relevant RX establishes an opportunity. Cache known classifications for a
  finite TTL; retry unknown/busy lookups and invalidate on directory/native changes.
- One linked/monitored classification worker performs coordinated directory reads
  without blocking the mailbox. Do not kill an active SQL reader merely to speed a
  retry. Late results cannot override invalidation/manual hints/new helper epochs.
- Drain fairly across eligible nodes with bounded native slots and one admission
  per node per pass. Keep per-node/class serialization and original host deadlines.
  Accepted TX retains a slot through logical expiry/cancel/owner death until its
  actual callback; native rejection remains distinct from RF completion/cancel.
- Losing the mailbox ledger stops its backend/controller, rather than reusing the
  helper with empty ownership state. Existing maintenance recovery guards remain.
- Keep all scheduling and lease policy in Elixir. No C/Rust ABI changes are planned.

## Acceptance

Deterministic regressions cover awake ageing under busy/lease conditions, delayed
RX/wake dispatch, successful-vs-rejected/failed TX, node isolation, lease renewal and
owner cleanup, more_info timing, async lease scoping, unknown/busy recovery, slow
classification, invalidation/stale replies, fair progress, saturation, deadlines,
cancellation/native callback ordering and helper-epoch reset. Exercise sleeping
workflows through the real helper/fake NCP where feasible, then run the complete
unchanged-source validation matrix. Retain failed attempts and exact manifests.

Wake Up references: Silicon Labs Gateway Session 4 Sleeping Nodes training
(https://docs.silabs.com/z-wave/1.0.1/z-wave-training-docs/gateway-session4-sleeping-nodes)
describes ten-second inactivity and the More Information/WUNMI distinction.
The facade's three-second more_info contract remains a host policy, not a claim
that a lease can prevent a device's own inactivity sleep.

R10, complete NIF/Version/Supervision Working contracts, broader management,
OTA/OTW/recovery, native audits and target/physical/certification acceptance remain
outside this slice. Host observations are not exact on-air timestamps.

## Outcome

The bounded R6/R9 policy repair is implemented. The complete unchanged-source host
matrix passed; see `PARITY_MAILBOX_SLICE_REPORT.md` for logs, provenance, failed
attempts and acceptance limits. The unchanged core also exhibited an intermittent
SmartStart failure in an earlier run; this remains an unresolved software concern.
No production, full feature-parity, target or radio/certification acceptance is
claimed, and no backend retirement is authorized.
