# Mandatory boot and recovery acceptance

## Non-negotiable requirement

The Macaw user requires recovery from **every phase at which a hub can be
rebooted or lose power**. A permanent `Piston not ready` retry loop or an
application-supervisor startup crash is not an acceptable end state. This
supersedes treating unresolved journals as an adequate operational recovery
strategy. Failing closed protects the RF network, but must lead to a bounded,
observable reconciliation workflow rather than a dead-end firmware boot.

The required operator interface is **IEx**, not a recovery UI. Automatic
reconciliation should restore normal Piston/device readiness whenever the
available evidence establishes a safe path. When it cannot, the firmware must
remain accessible through a supported local IEx console even if Grizzly,
Piston or the main hub application failed to start. Recovery must be able to
run without those processes and restore the normal application lifecycle
without reflashing firmware or manually editing/deleting stores. Keep other
services available where feasible, but a separate degraded-mode Flutter UI,
web workflow or recovery gRPC service is not an acceptance requirement.

Do not claim radio/device readiness, regenerate keys, reset a network or
silently discard uncertain records to make a UI check pass. Physical damage
or irretrievably lost keys cannot guarantee preservation of the old RF
network; provide an explicit operator-authorized restore/recommission path
from IEx for those states. A recoverable error must not leave the operator
with only an unbounded wait or repeated application crash.

## First repair: observed completed inclusion plus interrupted read

Macaw successfully excluded and included a sensor, completed configuration in
the web interface, then was powered off about one minute later. Startup found
both exact v1 markers: `v1 inclusion pending\n` and
`v1 acquiring read\nread-or-rollback\n`. The exact source of the retained
transition marker is not established. Two concrete defects were found:
management admission can overtake a reserved directory worker, and a definite
wrapper `:maintenance_active` rejection retains a pending transition. Also,
file fsync alone does not durably create or remove the directory entry.
Serialize directory/management admission, retain worker ownership until actual
retirement, and sync parent directories on creation/removal. Log transition
recording, rejection and retirement. Existing pending markers still need real
reconciliation, not unconditional deletion.

Bounded v1 recovery: only the exact inclusion marker and no maintenance marker
or an exact read-only marker can request settled-inclusion reconciliation.
The isolated helper must own the persistence and UART, check the existing
configuration, matching live NCP identity, database schema/integrity, complete
classic/LR membership and settled node states before ordinary directory
initialization. If a matching node lacks its root endpoint, repair the cache
transactionally using an empty, explicitly incomplete root and reinterview
through the native probe engine (a real wake for sleepers). Preserve node
identity, granted security, DSK and wake interval, without manufacturing
capabilities or replaying inclusion. Node/endpoint replacement and deletion
are atomic SQLite transactions. No original terminal outcome is inferred.
A successful match/repair permits retirement of the unchanged markers and
normal startup. A failed match is still a recovery-required state, not
repaired by this slice. Reboots during marker retirement must be safe to retry. Do not
qualify this as general recovery of interrupted security exchange, a changed
Home ID, missing keys, incomplete interviews, arbitrary DB writes or all
management phases. A settled native `KNOWN_BAD` member can now be represented
through Piston's existing failed-inclusion service without normal application
capabilities or fresh RF interview; this unblocks the other actual services
but is not re-inclusion or membership removal. Controller rejection of
exclusion/failed-node removal still needs a supported explicit recovery path.
Remove inherited automatic factory-reset-on-invalid-identity behavior;
failed identity/bitmap reads cannot justify empty-network cleanup.

## R1 first increment: offline persistence audit

`Grizzly.Backends.Zwrap.Recovery.audit(data_dir)` now works independently of
running Grizzly/Zwrap applications. Require ordinary backend and Directory
supervision stopped or failed (do not forcibly stop active operations just to
inspect). A separate helper uses the same canonical OS owner lock, then checks
existing configuration format, read-only SQLite quick-check/schema/stored
identity, selected RD record flags, provision-store header and recognized host
journals. No normal init, UART, RF traffic, or store/marker repair. Refuse WAL
mode and any rollback/WAL/shared-memory sidecar rather than opening a DB that
may require recovery. Preserve unknown journals without exposing their bytes.
Work is bounded by file sizes, SQLite VM instruction budget, two-second lock
wait and twelve-second port deadline. The persistent lock file may be created
but is never deleted. Selected flags do not assert completed interviews or
current membership; configuration and nonempty provisioning audit do not prove
security material intact. Read-only observation is not a coherent backup or
permission to repair; ownership ends after the snapshot. This deliberately
leaves actual radio identity/full membership/role, full provisioning and key
availability validation, application/backup audit and recovery apply/resume
open. Do not classify R1 or the console recovery requirement as accepted yet.

## IEx recovery contract (to implement)

Provide a small, documented recovery facade in the assembled native firmware.
The following are the intended end-state operations; currently only passive
`status/1` and the offline portion of `audit/1` are implemented:

| Operation | Contract |
|---|---|
| `Recovery.status()` | Return current startup/recovery phase, blocking reason, sanitized journal and persistence facts, helper ownership and last attempt; work even if normal applications are down |
| `Recovery.audit()` | Acquire a dedicated recovery owner only after confirmed retirement of any old helper; inspect actual radio identity/role/membership and persisted configuration, directory, provisioning and application state without destructive initialization |
| `Recovery.plan()` | Describe evidence-supported reconciliation or restore choices and unresolved facts; identify which actions preserve the network and which require operator approval |
| `Recovery.recover()` | Run the safe, deterministic automatic reconciliation when its preconditions hold; bounded outcome, idempotent across interruption, no replay of uncertain management commands |
| `Recovery.apply(plan, confirmation)` | Apply a reviewed repair/restore/recommission plan with exact scope, fresh identity/evidence validation and explicit confirmation for destructive changes |
| `Recovery.resume()` | Retire the recovery owner, start/restart normal Grizzly and Hub/Piston supervision, and report actual readiness or a new actionable failure within a bounded interval |

Use one authoritative recovery owner and the existing exclusive persistence
and serial ownership model. Recovery must never open the UART alongside a
live native or legacy controller. It must not depend on a working Piston,
Grizzly backend GenServer, Directory GenServer, Flutter or network connection.
The local recovery code must be available in the assembled release even when
normal application startup fails. Test how IEx reaches it in that exact
failure state, including watchdog/restart behavior. Return only bounded,
nonsecret observations to the console; backup/export must keep security
material in protected storage, not print it. Audit and dry-run do not imply
consent to modify persistence or RF state. No general force-ready or
ignore-journal command. If a repair cannot proceed, return the reason and
next supported action, retain evidence and allow another attempt after the
operator corrects the condition.

## Recovery milestones (required before native deployment acceptance)

| Stage | Required work | Acceptance |
|---|---|---|
| R0 | Durable markers, exclusive admission, truthful status and diagnostics; exact matching completed-inclusion reconciliation | Real-helper reboot with the observed marker pair preserves identity, membership and existing records; mismatch leaves evidence intact |
| R1 | IEx recovery facade, recovery owner and startup audit independent of ordinary mutable initialization | Console audit works with normal applications stopped/failed; actual identity, full membership and role, validated configuration/DB/provisioning and backup provenance; no implicit factory reset, store creation or state clearing on failed reads; exclusive owner across audit and recovery |
| R2 | Interrupted operation reconciliation | Inclusion (before/after assignment, S0/S2, prompts, interview, completion), foreign/local exclusion, failed remove, SmartStart, and reset paths; current membership and security evidence determine safe resume/reinterview/cleanup; no replay or fabricated old completion; reset identity changes require confirmed reconciliation |
| R3 | Persistent data durability and repair | Audit NVM/provisioning/SQLite/application storage/association writers, atomic replacement, fsync ordering, corruption detection, versioned recovery records and coherent backup/restore; restore only to matching network identity; no key output |
| R4 | Console-driven recovery and normal Hub/Piston lifecycle | IEx remains usable despite failed controller/application startup; inspect/recover/resume from the console, expose explicit booting/reconciling/recovery-required/ready status, bounded retries and restart, recover Piston normally and adopt actual radio and registered virtual inventory; defer incomplete interviews without confusing complete offline caches with incomplete descriptions; no dedicated recovery UI required |
| R5 | End-to-end fault injection and physical acceptance | Repeated power cuts/reboots at every durable phase and device recovery boundary, including first/second boot, real enrolled classic/LR/sleeping sensors; preserve data and identity unless explicit authorized restore/recommission; prove IEx repair/resume works from failed startup without manual marker deletion |

M0-M5 hardware candidates remain experimental until the recovery milestone is
accepted. An exact simulator recovery result is not proof of physical power
cut behavior. Retain failed attempts, before/after manifests, journal and
membership evidence, and the assembled firmware provenance. Never use customer
network hardware for destructive validation.

## Required state matrix

Exercise both normal completion and interruption at journal creation (before
file/directory sync), pre-admission, accepted/queued work, serial ACK without
terminal callback, RF protocol change, key negotiation, directory commit,
release, terminal notification, retirement sync, application storage commit,
and Piston recovery/configuration. Include a second interruption during every
recovery path. Assert actual native ownership, unchanged or explicitly
reconciled identity/membership, persistent security and device metadata,
no stale completions, and normal hub readiness or a bounded IEx recovery
route back to readiness. Also test missing/stale/malformed journal files,
permission or storage errors, corrupt/truncated stores, mismatched
network/backup and unavailable/replaced radio. Start each console recovery
case with the ordinary application failed or stopped as well as with a live
faulted runtime; verify inspection is possible and recovery can resume normal
services without a new firmware image. Operator repair must be explicit and
evidence-based, not a generic reset fallback. Success requires actual normal
Macaw/Piston readiness and device communication after repair, not simply a
booted BEAM. Recovery interaction itself is exclusively through IEx.
