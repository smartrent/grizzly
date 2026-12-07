# Controller backends

## One backend per compiled build

This worktree implements compile-time selection and isolated host release
artifacts, but not full feature parity. See the current implementation report:
`../PARITY_IMPLEMENTATION_REPORT.md`.

Set the early Mix build input before resolving dependencies:

```sh
# Legacy build: no wrapper dependency or Cargo invocation.
GRIZZLY_BACKEND=zipgateway mix deps.get
GRIZZLY_BACKEND=zipgateway mix test

# Native build, using the pinned GitHub wrapper and core dependencies.
export GRIZZLY_BACKEND=zwrap
mix deps.get --check-locked
mix compile
mix test --include zwrap_integration
```

The environment selector above is for standalone Grizzly builds. When Grizzly
is a dependency of a consuming Mix project, its compile-time application
configuration selects the dependency graph and modules instead:

```elixir
# In the consuming project's config/config.exs or target config
config :grizzly, :backend, :zwrap
```

The selector defaults to `:zipgateway`. Invalid values fail. Do not set it in
`runtime.exs`. Consuming projects should keep distinct backend build directories
and dependency locks. The native profile fetches exact GitHub revisions of
`smartrent/zipato-zwrap` and its source-only `smartrent/zipato-zwave-core`
dependency. For explicit local development, set `GRIZZLY_ZWRAP_PATH` and
`ZWAVE_CORE_ROOT` to absolute checkout paths instead. They select source
locations only, not a runtime backend. There is no implicit sibling fallback.

`Grizzly.Backend.name/0` reports the compiled choice. Startup options may only
assert that same choice; they cannot change it. Runtime environment changes,
application configuration, backend failure and mutable options do not select
another stack. Build outputs use separate `_build/<backend>` directories.

Both backends remain temporarily in source. Each build excludes the inactive
controller/transport implementation and dependencies. Shared command codecs
remain. ZIPGateway will be retired only after
parity, deployment and legacy-support gates are met. No deployed backend
conversion or bidirectional database converter is required.

## Native build candidate and lifecycle (ABI 5)

For a clean three-repository checkout on the intended Linux host architecture:

```sh
ARTIFACT_DIR=/tmp/native-host-candidate bash scripts/build_native_candidate.sh
```

This creates a host release archive and source/target/hash/loader evidence.
For ARM/Nerves, build in the actual consuming firmware project with explicit
`MIX_TARGET`, `CARGO_BUILD_TARGET`, matching C compiler/linker/sysroot and
`ZWAVE_CORE_SYSROOT`. Verify the extracted helper with
`scripts/verify_native_artifact.py --target <rust-target> --mix-target <mix-target>
--loader <expected-loader> <path-to-zwrap_port>`. The host build is not firmware.

The first target integration is Macaw (`../smartrent_hub/smartrent_hub_fw`,
local branch `zwrap-macaw-bringup`). Its `config/macaw.exs` selects the compiled
backend, including dependency resolution. The wrapper derives the AArch64 Rust
cross-build settings from the compiler and staging sysroot Nerves provides;
no separate Macaw toolchain selection is required. See its
`ZWAVE_MACAW_BRINGUP.md` and `scripts/build_zwrap_macaw.sh`. The AArch64 helper
build has passed; full firmware assembly remains blocked by private package
authentication. See `../PARITY_M0_M1_REPORT.md` for evidence.

The native runtime exposes quiet planned stop/start/restart in
`Grizzly.Backends.Zwrap`. `stop_native/0` returns busy rather than discarding
accepted mailbox, transport, NM or directory work. Only a confirmed helper exit
allows planned replacement. `management_status/0` returns active/last operation
facts and readiness faults, not a durable history. The core owns management IDs
and retirement. Cancel intent is not a terminal outcome: stop waits for the
actual callback and native retirement, or remains busy/recovery-required.

A `.host-transition` marker means a management operation or shutdown may be
unresolved. Directory admission is serialized against journaled management;
marker creation/removal syncs the parent directory. A definite non-submission
retires its marker, as does genuine terminal completion and retirement. The
exact pending inclusion marker has a bounded startup reconciliation path
below. Other unresolved transitions fail closed until reconciled. Do not
remove markers solely to boot. See `../PARITY_RECOVERY_PLAN.md` for the mandatory
broader recovery and usable hub-boot acceptance contract.

## Native reset admission

Set-default returns `{:error, :busy}` while native application/serial callbacks, protocol
work, probing or maintenance prevent the existing idle observation from being
true. An RF log or a terminal inclusion report alone is not proof of drain.
Rejection neither cancels accepted work nor releases its ownership; await actual
completion before requesting reset again. Acceptance is still distinct from
the `:set_default` native completion event. This bounded guard is not a complete stop/restart,
identity-refresh, serial-handoff or recovery workflow.

The reliability slice and remaining historical SmartStart/S2 failures are recorded
in `../PARITY_RELIABILITY_SLICE_REPORT.md`.

## Native startup

```elixir
{Grizzly.Supervisor,
 serial_port: "/dev/ttyACM0",
 associations_file: "/data/grizzly-associations.etf",
 zwrap_options: [data_dir: "/data/zwrap"]}
```

Create the associations parent directory first. Runtime serial, persistence,
logging and probe options remain configurable. Never run both native stacks on
one serial device. Native initialization requires Linux, Elixir 1.19+, Rust,
a C toolchain and libclang. ARM/Nerves deployment is not yet validated.

Native mode starts no ZIPGateway, TUN, DTLS listener or ZIP readiness poller.
`Grizzly.ready?/0` reflects initialization and maintenance fault journals, not
completion of every interview or a complete serial-health state model.

Typed RF/power/product settings are forwarded, capability-checked and verified
before startup succeeds. For example, `rf_region: :us` and
`power_level: {-5, 6}` use the SDK's signed calibration values. Product settings
configure the native host, not the NCP factory identity. Conflicting nested
settings, unsupported hardware, malformed values and failed readback fail startup.
Unspecified region retains the module setting. Physical calibration and on-air
application/NIF parity are separate gates; arbitrary legacy config text is not
accepted as native configuration.

## Commands and policy

The native path sends raw command-class frames through Zwrap, without creating
Z/IP packets. Request handlers retain ACK/report/retry/deadline semantics.
Native TX contexts distinguish attempts; frames without protocol IDs cannot
provide perfect provenance after a timeout.

The upstream native core owns sleeping queues, classification, wake sessions and
WUNMI. Elixir owns request matching, logical deadlines/cancellation and session
intent. `more_info` uses the native three-second inactivity grace (also applied
to ordinary successful sends). Statistics retain separate host-application and
native application-pipeline views, not complete RF/IMA accounting.

Opted-in async sessions receive unmatched firmware requests. OTA fragments are
capped conservatively at 128 bytes; complete OTA/OTW acceptance is outstanding.
Raw incoming frames are available through `Grizzly.Events.subscribe(:raw_frame)`;
other native observations through `:native_event`. Neither includes exported
private/network keys. Do not log secret replies from direct key-export calls.

## Native transmission facts

`Grizzly.Events.subscribe(:native_event)` includes `:tx_observation` facts from
host sends and autonomous core interviews/replies. Stages distinguish queueing,
entry into encapsulation, genuine completion, confirmed unsent-queue removal
and active abort intent. Abort intent is not successful cancellation or rollback.
IDs are helper-scoped observations, not protocol IDs or cancellation handles.

`Grizzly.Backends.Zwrap.Statistics.snapshot/0` keeps the existing host `nodes`
view and a separate `native_tx` view with `:application_pipeline` coverage.
These views overlap: never sum them. Counts describe observed events, not
inferred in-flight work, all radio frames or persistent lifetime counters.
Native transport endpoints/security requests are not decoded from opaque CC
payloads or promoted to verified on-air security.

Serial FAIL retires the native attempt without hidden replay/soft-reset timers.
A missing uncorrelated serial callback fails the isolated helper, not an
arbitrary newer request. Complete health/recovery and task cancellation remain
unfinished; helper failure must not start the other backend.

## Direct SQLite access

```elixir
alias Grizzly.Backends.Zwrap.Directory
Directory.snapshot()
Directory.get_node(2)
Grizzly.listening_mode(2)
Grizzly.home_id()
Directory.edit_node(2, %{wake_up_interval: 600})
```

The directory acquires a native quiet window, closes native SQLite access,
executes a host transaction, reloads directory cache after edits, and resumes
with the previous probe-block state. Snapshot/lease acquisition can return busy.
A cache removal is not RF exclusion.

Quiet-window guards include native report waits, security/fragment work and
registered RD/protocol timers, not merely an empty TX queue. Busy can persist
while an S0 nonce exchange or fragmentation grace timer remains live. See the
[bounded native audit](zwrap-maintenance-audit.md); the complete writer/serial
callback audit is still open.

Interruption or synchronization failure leaves a `.host-maintenance` journal.
Only the exact v1 read-only states (`v1 acquiring read` with an optional
`read-or-rollback` line, including their original newlines) qualify for
automatic startup recovery. A new helper must acquire exclusive persistence
and serial ownership, confirm the existing current NVM configuration, reopen
the existing SQLite directory without create/clear, verify the actual network
identity/schema and SQLite integrity, and complete initialization before the
unchanged read marker is removed. Native SQL reads now also use SQLite's
read-only open flag. The persistent `.host-owner.lock` file is an OS advisory
lock, not a recovery marker; its existence does not indicate a live helper,
and it must not be manually unlinked.

An exact `v1 inclusion pending\n` marker, alone or with an exact read marker,
can be retired on startup only when the strict existing-persistence checks
also establish matching complete live classic/LR membership and settled
nonvirtual RD records. A missing root endpoint in such a record is repaired
transactionally as an incomplete interview, preserving node identity and
security metadata. Listeners reinterview through the native probe engine;
mailbox nodes retry on an actual wake. Node/endpoint writes and deletion use
atomic SQLite transactions. This reconciles the current network, not the old
inclusion outcome. No inclusion is replayed. Write
journals (even `read-or-rollback`), malformed/unknown markers, other
transitions and mismatches continue to block startup. Failed validation
leaves recovery evidence intact. An active helper with a failed lease is not
automatically resumed. Directory reload is not a general reload of keys,
S2 SPAN or other native caches. Full interrupted-operation reconciliation,
power-loss durability, backup/restore and degraded hub boot remain mandatory
work, not guarantees of this bounded repair.

### Independent offline persistence audit

```elixir
alias Grizzly.Backends.Zwrap.Recovery
Recovery.status("/data/zwrap-lab")
Recovery.audit("/data/zwrap-lab")
```

Status is passive; audit requires the ordinary backend and Directory server to
be stopped or failed. The separate helper takes the same OS owner lock (or
returns `:persistence_busy`) without opening the UART or running mutable startup.
It reports exact recognized host journals, the configuration magic/version/length
check (`:format_verified`), SQLite quick-check/current schema/stored identity and
cached record IDs, and the provisioning header (`:empty` or `:header_verified`).
The record lists distinguish deleted, missing-root, unsettled native state
(nonterminal state), and known-bad security records. A settled `:probe_fail`
record can still have an incomplete interview. Lists are not live membership.
The audit never returns key/DSK/blob contents or unrecognized marker bytes.

`{:ok, %{scope: :persistence_only, radio: :not_inspected, ...}}` means that
the observation completed, not that all files are valid. Inspect individual
results, including `{:error, reason}` for any missing/damaged/unavailable
store. WAL mode or any SQLite sidecar is `:sqlite_recovery_pending`: the
audit will not open/recover it. The helper is bounded by a 12-second port
deadline plus caller cleanup margin, a 2-second lock wait, file size limits
(configuration 1 MiB, directory 128 MiB, provisioning 16 MiB), and a SQLite
work budget. It can create the normal persistent lock file, but no stores or
journals. No radio identity/role, key correctness, nonempty provisioning
records, backup or application state is verified yet. This is a point-in-time
offline inspection, not a coherent backup, lasting ownership reservation,
or authorization to clear markers. Independent live radio audit,
plan/apply and console-driven service resumption remain open.

## Network inventory and cached inspection

The native backend implements the existing public task surface:

```elixir
Grizzly.Network.get_node_ids()       # report with controller_id, status, node_ids
Grizzly.all_node_ids()               # real membership + application virtual IDs
Grizzly.failed_node_ids()            # cached failure facts, not a new RF probe
Grizzly.node_info(310, max_age: :infinity)
Grizzly.node_info(2, force_update: true, timeout: 30_000)
Grizzly.send_command(:gateway, :network_management_multi_channel_end_point_get,
  seq_number: 1, node_id: 310)
Grizzly.send_command(:gateway, :network_management_multi_channel_capability_get,
  seq_number: 2, node_id: 310, end_point: 0)
```

Membership comes from the upstream classic/LR NCP inventory, not SQLite. The
report preserves full IDs and the actual controller ID. Native `:latest_list`
and `:no_guarantee` map to `:latest` and `:outdated`; use the detailed report
rather than the list-only convenience function when freshness matters. Virtual
IDs are merged only by the all-nodes facade. No stale-cache pruning, storage
deletion or RF operation is inferred from an inventory query.

Failed inventory intersects a latest NCP list with a subsequent coordinated
resource-directory observation (two observations, not a single atomic RF
snapshot). The detailed `:failed_node_list_report` distinguishes
`:operational_failed_node_ids` (failing state **and** failed flag),
`:interview_failed_node_ids` (failed probes on listening/FLiRS nodes), and
`:unclassified_node_ids` (missing/incomplete/ambiguous facts). Deleted rows,
the controller and stale nonmembers are excluded from the failure list. A
normal sleeping node is not deemed failing based on an incomplete interview or
one mailbox timeout. This does not implement a new TX/missed-wake health policy;
the existing native persisted decisions are reported as such. An outdated list
returns `{:error, :inventory_outdated}`; unavailable maintenance returns an
error, never an empty successful failure list.

Node information uses the existing native NM cached/refresh operation. Ages
`:force_update`, `1..14`, and `:infinity` map to native values 0, 1–14 and 15.
Local node ID 0 (or `:gateway`) selects the real controller. The report retains
native status, logarithmic age, protocol capability/security bytes, granted-key
mask and raw CC bytes alongside the decoded Grizzly fields. The native
`:interview_complete?` fact distinguishes a full cached description from a
partial interview, independently of health; a completed but failing node can
still be described without treating it as responding. `:security_failed?`
reports the persisted known-bad security flag separately; such a member is
not a usable completed interview, even if older RD data exists. Ordinary RF
application sends and reinterview are refused for known-bad members. This
neither removes membership nor authorizes a failed-node removal. Only `:ok`
with a completed interview updates application storage. A partial or unknown
cache entry is not evidence of nonmembership. The native operation, not the host,
owns interview scheduling. Incomplete non-inclusion interviews can retry at
an actual wake even if a previous attempt obtained a partial NIF. Cached reads may query NCP protocol information but do not initiate
a new device interview. Forced refresh can be deferred, busy or incomplete.

Native inclusion reports preserve the actual granted-key and KEX metadata
when present in the completed report trailer; key names are decoded from the
reported mask rather than the requested list. This does not change security
negotiation, grants, or transmit schemes. The cached node-info report can
also support reconciling existing application descriptor metadata. The
inclusion event's legacy 35-byte CC copy limit remains a separate open item.

Endpoint counts and capabilities are cached SQL observations, not promises of
current live topology. Counts exclude root endpoint 0 and distinguish aggregates.
Capability reports retain raw `:endpoint_info`, `:aggregated_members` (a list
of IDs, not a mask), `:capabilities_known?`, `:cache_state`, `:endpoint_state`
and native `:last_update` (not an epoch timestamp). An aggregate may have
members without discovered classes. Incomplete enumeration, missing cache rows
and missing endpoints are distinguishable errors. Use node-info refresh for an
explicit attempt to rediscover the node. Read windows select only the relevant
rows, execute asynchronously relative to the backend, and retain the existing
lease/journal contract. They do not wake a sleeping device or mutate metadata.

Only one inventory operation is reserved at a time; its native callback or SQL
reply retires the slot even after a logical timeout. Other local management
requests can return `:busy` until retirement. Do not concurrently submit the
same context-free NM queries through direct Zwrap calls behind Grizzly's back.

## Direct wrapper operations

```elixir
controller = Grizzly.Backends.Zwrap.controller()
Zwrap.capabilities(controller)
Zwrap.control(controller, :public_dsk, a: 1)
```

The PID changes on restart. These are privileged application calls, not remote
RF administration. Learn explicitly remains unsupported; role/hardware-specific
operations may reject. Public API coverage is not task-level parity.

## Current status and validation

- Plan: `../PARITY_IMPLEMENTATION_PLAN.md`.
- Current progress and every task ID: `../PARITY_IMPLEMENTATION_REPORT.md`.
- Original detailed proposal: `zwrap-feature-parity.md`.
- Plain-text workstream overview: `zwrap-feature-parity-summary.md`.
- Reproduce host validation: `../scripts/validate_parity.sh`.

The earlier unsupported inventory and prototype implementation report are kept
as historical baselines; their current deltas are recorded in the new report.
No physical-radio, OTA/OTW recovery or Nerves release validation is implied by
passing host/fake-NCP tests.

### Native request deadlines

The native profile stamps one monotonic deadline at sync/async connection
caller dispatch, before GenServer queueing, directory classification or mailbox
submission. The default remains 15,000 ms. Dequeue, retry and backend admission
share that deadline; retries do not renew it. Timer delivery only drives cleanup:
an older wake message cannot authorize a send after the deadline.

Expiry is reported as a timeout, not an RF NACK. Work already accepted by the
native stack can still complete after the logical timeout; this does not confirm
cancellation or rollback. Awake-window/lease policy and ambiguous late-report
correlation remain separate unfinished contracts.

### Reproducing host parity checks

Use a Python environment containing `cryptography` (for example, create a venv
outside the source checkouts and run `python -m pip install cryptography`). Put
that environment on PATH before running `scripts/validate_parity.sh`. Linux C
build tools, ASan/UBSan, Rust/Cargo, libclang, Erlang/Elixir and Mix dependencies
are also required. The script records toolchain versions and fails preflight if
Python crypto support is missing.

Sibling defaults are `../zwrap-rust` and `../zipato-zwave-core`; override them
with `GRIZZLY_ZWRAP_PATH` / `ZWAVE_CORE_ROOT`. `ARTIFACT_DIR` must be outside all
source checkouts. Logs, exit status and before/after source manifests are kept
on failure too, and source/branch changes during a run invalidate acceptance.
Set `PARITY_FULL_ASAN=1` to additionally run the full address-only native
integration suite. Focused host harnesses always use fatal assertions and
nonrecovering ASan/UBSan; full address-only integration is not whole-stack
UBSan certification.

## Native receive dispatch (ABI 3)

An isolated Elixir worker normalizes bounded Multi Command/Supervision framing
before request/session/wake/local dispatch. The backend admits at most 128 frames
without waiting synchronously for handlers. Containers are bounded at 2,048 bytes,
64 leaves and four wrapper levels. Unsupported wrapper combinations do not execute.
Source/destination IDs, endpoints, RX scheme/flags and native security flags are
preserved. Missing/foreign/wrong-endpoint context is not silently promoted to a
root-device singlecast. RF network-management commands remain blocked after
unwrapping. Local protected commands require the highest common granted scheme;
always-nonsecure discovery classes retain their explicit exception.

Custom native request handlers must implement the optional
`Grizzly.Requests.Handler.matches_command?/2` callback or submission returns
`{:error, :unsupported_native_matcher}`. This separates consumption from a state
change, including empty aggregate fragments. ZIPGateway's callback contract and
legacy Supervision behavior remain unchanged.

Native Supervision reports synchronous execution results, not generic decoder or
notification success for unsupported actuators. Replies preserve endpoint/scheme
context and are suppressed for group/foreign traffic. The latest session per
source/endpoint/security peer is retained (maximum 1,024 peers); new peers at
capacity fail closed, without evicting execution history. Multicast follow-up
reports the prior result without re-execution. History is volatile across worker
or helper restarts, not durable exactly-once delivery. Intermediate Working/status
update workflows and full on-air timing acceptance remain open.

The default native NIF no longer claims unimplemented Z-Wave Plus/Application
Status handlers. Native Version CC responses do not advertise decoder-only device
classes. Full host/core application NIF negotiation (including supported local
association versions and richer Version/Z-Wave Plus handlers) remains unfinished;
this is not a claim of complete command-class or certification parity.

## Native application capability profile

At initialization the core publishes its normal PAN NIF to the NCP and retains
an owner-thread snapshot of the public/secure class lists. `Zwrap.control(c,
:application_info)` returns the bounded versioned binary snapshot, not the old
IP/ZIP NIF. A serial ACK is not an on-air NIF capture. Unsupported or invalidated
snapshots fail explicitly.

Grizzly selects the fixed `:grizzly_v1` host profile before helper initialization.
Version v1 uses actual controller version facts. Manufacturer Specific v1 is
advertised only when `manufacturer_id`, `product_type` and `product_id` are all
explicitly configured. The profile uses the native highest S2 scheme's secure
list (public on a nonsecure network); S0-only/learn and unexpected-reset
reconfiguration are not completed here. Standalone consumers do not select this
profile unless they implement its handlers.

`Grizzly.send_command(:gateway, :application_node_info_get)`, `:version_get`,
`:version_command_class_get` and `:manufacturer_specific_get` use the same
snapshot as RF answers. Unsupported class versions return zero; unimplemented
local services remain errors, not invented RF commands. The normal Version
report describes NCP library/protocol and firmware target 0, not a fictitious
host firmware version. Raw SAPI NIF writes are rejected.

Existing association handlers use actual capacity, root/endpoint projection,
bounded fragments and capacity-checked writes. Unsupported endpoint bit addressing,
invalid IDs and malformed mutation framing fail. The full lifeline/association
advertisement, Z-Wave Plus, Version v2/v3 and asynchronous Supervision contracts
remain unfinished. See `../PARITY_APPLICATION_SLICE_REPORT.md` for validation.

## Native mailbox (ABI 4)

The mailbox from `origin/SRDC-6988-EU_LR` (`d08e721`) is the sole scheduler.
The former `Grizzly.Backends.Zwrap.Mailbox` process, classifier and automatic
WUNMI sender are removed. The upstream native defaults are 32 RAM-only queue
entries, FIFO per node, 24-hour maximum queued lifetime, three-second inactivity
grace, 30-second stalled awake window and 250 ms polling. Network Management
and RD interviews retain priority. These are native defaults, not physical
wakefulness guarantees. Nonempty `zwrap_options[:mailbox_options]` is rejected;
build-time core constants replace the old host scheduler configuration.

The direct Zwrap standard send/request APIs follow upstream classification.
Grizzly's managed submit uses the same queue and waits for known native RD
classification (absent or incomplete records do not imply listening). It maps
the original BEAM deadline onto a sampled wrapping native clock, conservatively
subtracting sample latency and a drift allowance. It does not restart that
budget at wake-up. Queued acceptance, native transport admission, TX completion
and application report matching are separate. Native FIFO ownership persists
through report matching or logical release. Unsent expiry/cancel has a typed
non-TX outcome; cancellation after admission retains genuine callback ownership.
Explicit RF replies preserve their native endpoint/security context and bypass
the sleeping queue rather than being deferred to an unrelated wake.

Only a native validated root Wake Up Notification (or the inclusion hook) opens
a wake session. Enqueue and leases are not RF evidence. Upstream SIS broadcast
and inclusion sessions do not automatically send WUNMI. Explicit application
sessions acquire bounded 120-second native sleep-suppression leases; renewal is
by owner progress without creating awake evidence. Native removal/reset retires
leases and queued work. A quiet SQL lease freezes mailbox dispatch; release of
RAM intent is allowed during the lease. A committed RD reload conservatively
invalidates queued/held work because imported identities may have changed.

`Zwrap.mailbox_status/2` exposes native queued, in-flight, awaiting-report and
per-node awake/lease facts. There is no host classification cache or test mode
injection. Neither these facts nor the async compatibility `queued_delay` report
prove physical device wakefulness, guaranteed delivery or a Z/IP queue delay.
See `../PARITY_NATIVE_MAILBOX_MIGRATION_REPORT.md` for source provenance and validation.

## Provisioning Network Status identity (R10)

Get/iteration reports retain full classic/LR node IDs. The four-byte Network
Status value uses a zero classic byte for an LR identity, followed by status and
big-endian LR ID. Two-byte classic values remain supported; classic encoding and
nonzero-classic precedence remain compatible. LR encoding now uses the four-byte
form. Zero means unassigned, not the local controller. Network Status is reported
from the native directory association; it does not independently prove fresh NCP
membership or successful inclusion.

Complete unsupported Network Status values remain opaque `:unknown` extensions;
truncated metadata yields `{:error, :invalid_provisioning_metadata}` for native
get/iteration, plus a native-error diagnostic, without crashing the backend.
Successful provisioning/query/restart regressions do not close provisioning-list
mutation semantics or the separate intermittent SmartStart failures.
