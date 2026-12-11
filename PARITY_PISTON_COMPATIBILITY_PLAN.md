# Make native Grizzly compatible with the existing Piston lifecycle

## Objective and scope

Reduce the Piston integration branch to the minimum changes required to consume
Grizzly's backend-independent contract. Preserve normal ZIPGateway behavior and
all confirmed Macaw recovery fixes. Do not move application device/service
ownership into Grizzly merely to make the Piston diff disappear.

This is a plan, not an implementation or acceptance claim. The current five
repository candidate remains intact. The native profile remains experimental;
`PARITY_RECOVERY_PLAN.md` is still a mandatory deployment gate.

Inputs at planning time:

- Grizzly `133734da8b4abe89c58c6d5eb1157ef17517d22a`.
- Zwrap `587bb30048b537a0e2659c7eca2955c98332332e`.
- Core `530792959b57fd082f7d8da9677b847b6ca24683`.
- Piston `bbca77b95f829851898cb35b2b839cf7a1e5d7c2`, based on `v2.5.3`
  (`e182d091b316bb7c4eb07bb050949af39ebbd7f6`). Its original Controller and
  Hub matched the original firmware's 2.5.3 package exactly.
- Hub `b1f4e964369767ede7eb1b5c14a77e579367ea8d`, minimal PR, GitHub pins.

## 1. What is actually different?

Do not assume that because the legacy firmware worked, all of its consumers'
implicit assumptions were documented guarantees of ZIPGateway. Establish the
actual contracts before changing them. The current source already explains
several important gaps:

| Existing behavior | Native difference / issue | Responsible layer |
| --- | --- | --- |
| `Grizzly.ZIPGateway.ReadyChecker` waits for node-list evidence before broadcasting `:ready`; Piston also checks `zipgateway_ready?()` | `Grizzly.Backends.Zwrap.init/1` broadcasts `:ready` immediately after helper/identity/role initialization, before all Grizzly children exist and potentially before the controller's own RD description is complete | Grizzly readiness/lifecycle |
| `Piston.Utils.get_node/2` calls cached `Grizzly.Node.get_info/2` first and constructs a `Node` from any returned command report | Native raw reports truthfully distinguish partial, complete-offline and failed-security cache states, which the old consumer does not distinguish | Grizzly usable-description contract, small consumer adapter |
| Inclusion report contains granted-key names; Piston stores them | Native terminal report originally omitted them; now fixed. Old members and interrupted delivery still need recovery from current authoritative metadata | Grizzly inclusion metadata and reconciliation |
| Virtual registration invokes an inclusion handler; Piston skips virtual IDs during physical startup recovery | A real local registry entry can exist although its application callback was missed or its delayed Hub message was not handled. A callback returning `:ok` is not a device service acknowledgement | Grizzly virtual registry/notification contract; Piston service restoration |
| Failed-security inclusion invokes Piston's existing failure service; inclusion status is persisted in Piston | Native current RD can retain `KNOWN_BAD` without a previously delivered/retained application event | Grizzly current security evidence; Piston mapping to existing failure service |
| Piston tracks expected device/endpoint services and broadcasts aggregate recovery | Removal can leave aggregate readiness stale; late virtual service completion and replayed actual service completion require correct handling | Piston, not a controller/backend responsibility |

Relevant evidence is in `PARITY_M0_M1_REPORT.md`: real early startup failure;
node 6 interrupted-root/partial description recovery; registered virtual devices
without services; node 8 actual S2 Access Control with absent app metadata;
node 9 failed secure inclusion still an NCP member. Missing virtual notification
ordering was not conclusively captured. Aggregate readiness after removal and
status preservation have host regressions, not independent physical acceptance.

## 2. Target responsibility boundary

- **Core** remains the sole RF protocol, RD probe and awake/mailbox scheduler.
  It reports actual membership, current usable descriptions, security evidence,
  operation outcomes and retirement. No host scheduler or re-inclusion replay.
- **Zwrap** copies and validates FFI evidence and owns helper/operation lifetimes.
  Do not move policy or application services into Rust.
- **Grizzly** defines and implements the same task-level readiness, description,
  membership, inclusion and virtual-device facts for consumers of either backend.
  It owns its own persisted network facts, freshness/provenance, command
  admission, deadlines and transport errors. Preserve the direct raw reports and
  truthful low-level diagnostics. It does not know Piston's Store, Registry,
  DeviceWorklist, service supervisors, model definitions or UI semantics.
- **Piston** requests descriptions and starts its existing services, reconciles
  its own cached metadata, handles application-owned readiness and service
  lifecycle events. No native RD fields, bit masks, helper APIs or independent
  RF interview scheduler in its recovery workflow. Retain only backend checks
  for genuinely ZIPGateway-specific functions until equivalent capabilities
  exist. Prefer capability predicates over backend names if practical.

No dependency inversion (no Grizzly reference to `Piston` or `HubStore`), no
runtime backend switch, no deployed store conversion, no manufactured ready
state or inclusion success. In particular, a failed-security member must remain
represented as failed, not become an unsecured ordinary device. Do not solve
this by making `zipgateway_ready?/0` lie for Zwrap.

## 3. Work sequence

### G0. Characterize and freeze compatibility behavior

Read existing legacy codecs, ZIPGateway ReadyChecker and resource directory
implementation, native helper contracts, and Piston 2.5.3 `Controller`, `Hub`,
`Utils`, `Node`, `InclusionHandler`, `Store`, and `Device`. Verify protocol fields
against specification/reference code, including the cached-report byte currently
ignored as `_keys`; do not assume a reserved field carries portable grants.

Build a shared consumer contract test fixture with the actual v2.5.3 recovery
paths, genuine legacy-format reports and the actual native helper/fake NCP.
Capture the report/notification order at each public boundary, redacting secret
material. Exercise delayed registration, subscription before/after readiness,
unknown/incomplete/complete responding/complete offline descriptions, failed
secure inclusion, cached keys, node removal and actual service recovery after
restart. Use existing saved tests and evidence as a failing-before baseline.
Where a legacy scenario is not verified, record it as a new explicit contract,
not a claim about historical ZIPGateway behavior.

**Deliverable:** public contract table and focused regressions, with a list of
which differences require Grizzly normalization vs a small application change.
No Piston feature reverts in this stage.

### G1. Backend-independent controller readiness and inventory

Problems in `lib/grizzly/backends/zwrap.ex`, `supervisor.ex`, `events.ex`,
`network.ex` and legacy `zipgateway/ready_checker.ex`:

- Separate native helper initialization from public command/recovery readiness.
  Publish public ready only when the required Grizzly services are started,
  actual identity/role and local controller description are usable, and a fresh
  controller membership observation succeeded. The rest of the physical network
  need not be reachable or fully interviewed. Do not block supervisor startup
  waiting for application children. Avoid a circular gate where the internal
  readiness query itself requires public readiness. Preserve explicit
  `:initializing`, `:recovery_required` or fault observations and bounded IEx
  recovery. Prefer a small shared readiness coordinator or additive readiness
  contract rather than a Piston-specific polling workaround.
- Establish shared current-state plus transition subscription. Existing
  `Events.subscribe(:ready)` is edge-only; propose an opt-in initial replay or
  a combined snapshot/subscription from the readiness owner. Design ordering and
  generation checks so there is no gap or stale ready=true on helper retirement,
  reset, reconnect or concurrent subscription. Keep ordinary event subscribers
  compatible; don't call into a GenServer while its own init/callback is blocked.
- Make the recovery inventory API return only fresh, confirmed membership (or
  an explicit unavailable/outdated error) and actual controller ID. The list-only
  `Network.get_all_node_ids/1` currently drops report freshness; preserve the
  detailed/raw report path. Do not silently turn an outdated list into current
  membership. Combine real members and virtual registry facts as distinct sources.
- Verify identity/readiness and role across the same helper epoch. Piston's
  historical assumption that its own controller is node 1 remains a consumer
  limitation; do not hide other actual controller IDs in Grizzly.

**Piston rollback:** remove native timer, `native_membership/0` and
`recover_native_membership/1`, direct cached-probe/freshness/virtual merging and
native key-status logic that can be replaced by verified shared Grizzly facts.
Retain a small shared startup handshake after Piston's own required consumers
are subscribed/started (Controller currently starts before Hub, DeviceRegistry,
DeviceServicesSupervisor and NetworkHealer). Grizzly cannot make that order safe
by delaying an event an arbitrary amount. Use `Grizzly.ready?/0` or the verified
common readiness contract. Scope legacy automatic reset/SDK query logic to
legacy support. If an insecure native configuration is detected, report it
truthfully and preserve the network pending recovery; no automatic reset.
The node-1 restriction remains explicit until Piston supports arbitrary IDs.

**Gate:** both profiles, early/late subscribers, initially unavailable controller,
local interview pending, stale/malformed inventory, duplicate ready events,
helper stop/failure/restart, other controller IDs, unaffected incomplete remote
nodes and Piston Supervisor ordering. No fake `:ready` event or hard-coded delay.

### G2. Common recovery-grade node description

`NodeInfoCachedReport.status` describes cache refresh, not description completeness.
The existing native `:interview_complete?` is reliable evidence, not a new
protocol wire status. Do not change raw `Grizzly.Node.get_info/2` into a fake
successful full interview or break the diagnostic consumers of partial reports.

Propose a small shared task-level API (`Grizzly.Node.get_description/2`, final
name/shape decided by G0) returning a report/description suitable for normal
consumer recovery or a specific error. It should keep the familiar node info
fields and have backend-independent metadata, not force consumers to parse RD
state/masks:

| Observed state | Task-level result |
| --- | --- |
| Actual completed, usable description | Return the existing description fields and available current security metadata |
| Complete cached description but currently not responding | Return description with truthful health/age; no new RF probe or replacement of completed storage with empty CCs |
| Native incomplete/blank/partial interview | `{:error, :interview_pending}` or equivalent explicit pending result; no ordinary device setup based on partial metadata |
| Verified current failed-security record with actual membership | Return a failed-security description suitable for the consumer's existing failure representation, no usable command classes; do not mark interview complete |
| Missing/unknown/stale member/identity | Explicit unknown/unavailable/identity-changed result, not empty normal success |

For legacy, derive description usability from the verified existing behavior
and evidence available in its reports/storage; don't add an invented explicit
completion flag to old wire data. Keep status of health separate from usability.
Virtual descriptions come from the live registration's actual device spec.
Use a cache-only query for recovery; actual sleeping/listening reinterview is
native RD policy. Preserve absolute deadlines, and the inventory reservation
until real callback retirement. If previously completed storage can supply a
safe description, require proven matching network/membership incarnation;
never substitute stale metadata from a reused node ID. If this proof is absent,
return pending/error. Don't make unconditional use of old `Storage` entries.

Expose a common node-description-changed/available observation if needed,
based on genuine backend completion, not periodic invented success. It is
reasonable for a shared consumer to wait/retry on this fact (or use a bounded
cache-only fallback); do not implement an application service scheduler in
Grizzly. In particular never hold the entire Grizzly readiness gate until
all nodes have completed interviews or a sleeper next wakes. A persistent
unresolved member still requires the supported IEx recovery route.

**Piston rollback:** return to `Hub.do_recover_inclusions` and a common
`Utils.get_node/2` / `ZwaveNetwork.get_node_info` adaptation instead of
`native_recovery_node/1` and the parallel native Hub recovery implementation.
Use the common description task for recovery; retain raw queries where the
consumer explicitly requests refresh or diagnostics. Use the existing recovery
retry path for pending results, with a generic faster notification-driven or
bounded cache-only retry if needed. Remove the native-specific retry map/timer
when the common replacement proves no duplicate or missed retry. Piston must
not retry RF security or configuration merely to make service recovery succeed.

**Gate:** same consumer sees complete online/offline descriptions appropriately;
partial report is diagnostic only, no normal Piston capabilities/services built
from it, real wake/interview completion eventually resumes normal recovery;
no sleeper polling or deadline extension; unknown/mismatch errors preserved.

### G3. Authoritative inclusion and security metadata

The native terminal granted-key/KEX propagation in core/wrapper/Grizzly is
already fixed; preserve it. Piston currently has a second native decoder in
`Hub.reconcile_granted_keys/2`, and its `Node.from_info/2` reads inclusion status
only from its own `Store`. `Device.get_network_key/1` similarly reads only
Piston's grant list. `Grizzly.Storage` already has node inclusion info storage;
make the common Grizzly facts sufficient for any consumer instead of teaching
Piston the native grant-mask encoding.

- Define shared typed metadata in the recovery description or a small public
  node metadata accessor: known grant names (confirmed empty list vs unknown),
  current failed-security evidence, genuine recorded inclusion outcome if known,
  relevant provenance/identity. Do not put network keys or DSKs in diagnostic
  metadata or emit synthetic historical inclusion outcomes.
- Normalize native current grants and persisted known-bad state from genuine
  owner-scoped evidence. Verify classic and LR distinctions; do not silently
  discard unfamiliar bits via `Security.byte_to_keys/1` or duplicate Piston's
  current classic-only mask guard. A zero grant mask is not proof of successful
  unsecured inclusion when evidence is missing or known-bad. Do not infer masks
  from advertised secure classes/requested keys. Failed-security descriptions
  must stay quarantined by existing native application TX guards.
- Preserve real terminal status/grants/KEX on genuine admission/retirement and
  persist before callbacks where the existing ownership contract requires it.
  `InclusionServer.handle_report` currently calls the handler before
  `node_add_complete`; review this ordering and durability. Review removal/reset
  invalidation and `Storage.node_key` (node-number based today), including
  interrupted delivery, node reuse, wrong Home ID, and local-controller aliases.
  Avoid inventing `:done` or old KEX status from current membership alone.
- Make legacy metadata come from verified terminal reports/persisted facts or
  explicitly remain unknown. Do not write fake grants to old legacy stores.
  Preserve fallback for old legacy devices that have Piston-owned historic
  metadata but no Grizzly metadata. The normalized accessor must not perform
  uncontrolled RF work or change the security negotiation.

**Piston rollback:** remove `Hub.reconcile_granted_keys/2` and
`recover_failed_security/2` and direct native fields from Hub. At a single
backend-neutral application mapping boundary (`Node.from_info/2` and, if
needed, the device descriptor/storage accessor), consume the common metadata:
known failed security maps to existing `Node.inclusion_status = :security_failed`,
known grants map to the existing key names, unknown preserves the appropriate
legacy historical fallback only when it is not contradicted by current evidence.
Keep actual failure service lifecycle in Piston. Decide in G0/G3 whether a small
metadata reconciliation in that mapping is needed for its stored descriptors
or whether a shared read accessor can replace duplicate storage. Preserve
Piston-owned metadata except for explicit supersession by authoritative facts.
Grizzly must never write the Piston Store to make an unmodified `Node.from_info`
work. The separate ordering bug in `InclusionHandler`/`Hub` (store status, then
forget the same data) belongs to Piston: retain the smallest backend-neutral
fix to persist the new status *after* correct stale-device cleanup, without
replaying inclusion or copying stale grants to a reused member.

**Gate:** actual native manual S2/SmartStart classic and LR, missing/truncated
metadata, known zero vs unknown, restart/recovery of previously missing grant
fields, failed-member recovery without ordinary capabilities, same ID re-added
with different security, real removal/reset, legacy old data. Node 8-style
metadata repair and node 9-style failed-security service must still work after
the Hub-specific branches are removed. No secret data in protocol diagnostics.

### G4. Virtual registration and recovery notification semantics

`Grizzly.VirtualDevices.add_device/3` inserts the registry entry, invokes the
configured handler and returns the ID. The native rollback on raised callback
is useful but doesn't prove application service creation. Piston's handler
currently schedules a message to Hub after 500 ms, so even `:ok` is not a
service acknowledgement. The old Hub skips virtual IDs in startup recovery.

Define a coherent common local registration snapshot plus change notification
contract, keyed by registration generation, with real device owner lifetime
and explicit subscription/consumer availability. Verify race-free registration,
removal, duplicate registration, owner death and app restart. An ordinary
registry change and a device service already started are different facts. Do not
replay historical RF inclusion or issue destructive `:new` callbacks to recreate
an existing service; those cause `Store.forget_device/1` and may discard tags.
Local registry restoration is not radio management. Retain the existing API
and inclusion callback compatibility where justified by G0.

**Piston rollback:** remove the native special-case registration/recovery path
and restore common Hub service recovery using the actual virtual descriptions
and registration changes from Grizzly. A small shared change to remove the
old unconditional "virtual devices will be added later" assumption is likely
necessary; prefer recovering real registered virtual nodes through the same
`get_node` / `do_complete_device_inclusion` path as other descriptions rather
than maintaining a duplicate native path. Piston remains responsible for
idempotently adopting already-started services and preserving their metadata.
If explicit handler attachment/reconciliation is needed after child startup,
it must be a generic public contract, not Grizzly inspecting `Piston.Hub`.

**Gate:** actual early HVAC thermostat and occupancy registration, late local
registration, registration during snapshot, Hub/Controller/service supervisor
restart, callback failure and removal/re-registration. Both real service and
aggregate ready evidence must be present, no orphan registry entry or duplicate
service, persisted tags preserved, legacy behavior and ordinary callbacks intact.

### G5. Membership retirement and remaining Piston event fixes

Review `Grizzly.InclusionServer`, native `Management`, `Grizzly.Network` and
Grizzly's Storage cleanup on real membership change. Keep controller-confirmed
membership as authority. Event/operation generation must represent actual
terminal and retirement; do not replay obsolete inclusion/exclusion events.
Ensure complete member-removal observations and invalidate any Grizzly facts
for the retired membership incarnation only, not merely a failing RD cache row.
An unsuccessful or timed-out removal does not delete anything. No new
controller bypass, security downgrade or network reset.

Piston needs to know its own service completions and endpoint ownership. Restore
the ordinary Controller handlers and retain only necessary small generic
changes: track genuine late local-service registration, deduplicate actual
endpoint IDs where needed, remove endpoints on confirmed service/member
retirement, and re-evaluate its aggregate readiness when expected membership
changes. The old `fully_recovered?` check runs only in the recovery handler;
Grizzly cannot legitimately signal that all Piston services have initialized.
Similarly `do_complete_device_inclusion` should re-observe actual service
completion, not fabricate an inclusion event for an initializing device. Audit
Piston's default `ready_node_ids: [1]`: a real controller description is not
proof that its Piston device service has initialized. Aggregate readiness must
use actual current service evidence, including for the controller.
Do not add these Piston-specific responsibilities to Grizzly just to eliminate
lines from the Piston PR. Generalize and test them for both backends, or drop
any of these changes that G0 proves redundant with the new contract.

**Gate:** removal of the last unresolved member, removal failure (unchanged
membership/readiness), duplicate/stale completion, late register, existing
service still starting, actual endpoints after Controller restart, genuine
ready only for all current required services. No duplicate application cleanup.

## 4. Explicit Piston revert matrix and expected end state

Revert in responsibility-sized groups after the corresponding Grizzly/common
consumer tests pass. Keep the current branch and candidate available until the
replacement passes all gates. Do not revert everything first and expose the
already reproduced permanent not-ready states.

| Current Piston change | Disposition |
| --- | --- |
| Native Controller readiness timer, local node probe, raw inventory validation/virtual merge | Replace with shared Grizzly readiness/inventory contract (G1) |
| Native S0 startup check and SDK skip | Use verified backend capability/recovery facts; retain minimal guard against ZIPGateway-only reset/SDK path (G1). Never reintroduce native automatic reset |
| Native Hub recovery retry and `native_recovery_node` | Restore common recovery flow using Grizzly recovery description, explicit pending/errors and shared availability/retry (G2) |
| `reconcile_granted_keys` raw mask handling | Move decoding and evidence into Grizzly, use shared consumer metadata (G3) |
| `recover_failed_security` and native failure branch | Move failed-state evidence and empty unusable description into Grizzly, translate to existing Piston failure lifecycle at common node mapping (G3) |
| Preserve newly written inclusion status during `forget_device` | Retain small backend-neutral Piston fix only; lifecycle/storage ordering is Piston-owned (G3) |
| Native-only virtual inclusion handler branch | Restore common virtual/physical service recovery with reliable registration observation (G4) |
| Endpoint tracking, already-started service handling, aggregate completion after removal | Keep only genuine shared service bookkeeping required by tests; remove parallel backend-specific versions (G5) |
| `hub_ready?` requiring actual Grizzly and controller readiness | Shared truthful readiness contract/consumer predicate; retain the minimal application gate for all current services, no native-only branch necessary (G1/G5) |
| Pinned Grizzly dependency | Keep during experiment, update to validated replacement commit |
| Integration-branch README and stand-alone extra script | Move focused tests into appropriate existing Piston/Grizzly test suites where practical; don't make firmware PR carry them. Keep evidence externally |

Expected final Piston changes relative to v2.5.3: a small startup/capability
adaptation; one common node/metadata consumer boundary; any necessary generic
virtual adoption and service/readiness bookkeeping fixes. No separate native
interview decoder, raw key mask decoder, native-only device-recovery algorithm
or Piston-specific Grizzly behavior. It may not be possible to return every
non-ZIPGateway-specific line to the original v2.5.3: the Piston-owned store
and service lifecycle fixes should remain in their owning project if tests
show they are needed. Measure the final diff after the evidence, not a
preselected arbitrary target number of lines.

## 5. Validation, rollout and review sequence

1. G0 contract evidence and failing-before tests. Implement G1/G2/G3/G4/G5 in
   focused Grizzly commits; core/wrapper changes only if verified observation
   gaps require them. Preserve native mailbox and management owner invariants.
2. Land minimal common consumer adapters and staged Piston reverts on an
   integration candidate. Prefer a fresh branch based on v2.5.3 or a protected
   reviewable consolidation only after the final behavior is tested; don't
   rewrite or move published dependency refs without coordination. Retain a
   working reference for the existing hardware build.
3. Run equivalent public contract suites with both compiled profiles; actual
   helper and real legacy-format fixture, Rust/C strict regression if changed,
   complete language tests, original Piston tests and actual Hub startup smoke.
   Use the authoritative Piston source and full private-dependency tests when
   accessible. No consumer patch hook, no duplicate legacy/native controller
   processes. Keep failed attempts and source manifests.
4. On authorized physical Macaw lab hardware, verify initial boot, ordinary
   inclusion, exclusion, late/early virtual services; power-cut during inclusion
   and after configuration; node 6-style missing root plus real wake; node 8
   actual grant descriptor without re-inclusion; node 9-style failed security
   with healthy Hub services and no RF/membership/security bypass; genuine
   member removal and service readiness without reboot. Confirm actual legacy
   behavior on its independent supported network, not by switching backend on
   the same deployed store/radio. Complete the relevant R1–R5 console recovery
   cases; no claim of full deployment acceptance from this slice alone.
5. Update pinned Grizzly/Piston and (if needed) wrapper/core revisions in
   dependency order. Keep the minimal Hub PR limited to necessary build/runtime
   integration and pin changes. No new Hub docs/scripts/committed native lock.
   Use normal `MIX_TARGET=macaw MIX_ENV=dev mix deps.get` and `mix firmware`;
   the separate generated native lock remains local. Verify a fresh authorized
   clone/build, preserve legacy lock, record external provenance. No push or
   physical deployment without authorization.

**Exit criteria:** the same common Piston recovery workflow operates both
backends, raw native-only evidence interpreted in Grizzly, minimal application
adaptations justified by genuine service ownership, confirmed physical recovery
behavior retained, and no extra retries/configuration writes to hide failures.
