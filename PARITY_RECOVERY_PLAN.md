# Mandatory boot and recovery acceptance

## Non-negotiable requirement

The Macaw user requires recovery from **every phase at which a hub can be
rebooted or lose power**. A permanent `Piston not ready` retry loop or an
application-supervisor startup crash is not an acceptable end state. This
supersedes treating unresolved journals as an adequate operational recovery
strategy. Failing closed protects the RF network, but must lead to a bounded,
observable reconciliation workflow rather than a dead-end firmware boot.

Separate hub availability from controller readiness. A working controller and
recoverable persistence should converge automatically to normal Piston/device
recovery on the same network. If essential hardware, identity or security
material is genuinely unavailable, the hub must still boot its non-Z-Wave
services and recovery interface, report actionable degraded status, retry
recoverable failures within defined budgets, and support an explicit repair
or restore workflow. Do not claim radio/device readiness, regenerate keys,
reset a network or silently discard uncertain records to make a UI check pass.
Physical damage or irretrievably lost keys cannot guarantee preservation of the
old RF network; define an operator-authorized restore/recommission path for
those states. Unavailable radio hardware is not a reason to strand HVAC, UI,
networking and local recovery access.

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
classic/LR membership, settled node states and root endpoint presence before
ordinary directory initialization. No original terminal outcome is inferred.
A successful match permits retirement of the unchanged markers and normal
startup. A failed match is still a recovery-required state, not repaired by
this slice. Reboots during marker retirement must be safe to retry. Do not
qualify this as recovery of interrupted security exchange, a changed Home ID,
missing keys, incomplete interviews, arbitrary DB writes or all management
phases. Remove inherited automatic factory-reset-on-invalid-identity behavior;
failed identity/bitmap reads cannot justify empty-network cleanup.

## Recovery milestones (required before native deployment acceptance)

| Stage | Required work | Acceptance |
|---|---|---|
| R0 | Durable markers, exclusive admission, truthful status and diagnostics; exact matching completed-inclusion reconciliation | Real-helper reboot with the observed marker pair preserves identity, membership and existing records; mismatch leaves evidence intact |
| R1 | Recovery owner and startup audit independent of ordinary mutable initialization | Actual identity, full membership and role, validated configuration/DB/provisioning and backup provenance; no implicit factory reset, store creation or state clearing on failed reads; exclusive owner across audit and recovery |
| R2 | Interrupted operation reconciliation | Inclusion (before/after assignment, S0/S2, prompts, interview, completion), foreign/local exclusion, failed remove, SmartStart, and reset paths; current membership and security evidence determine safe resume/reinterview/cleanup; no replay or fabricated old completion; reset identity changes require confirmed reconciliation |
| R3 | Persistent data durability and repair | Audit NVM/provisioning/SQLite/application storage/association writers, atomic replacement, fsync ordering, corruption detection, versioned recovery records and coherent backup/restore; restore only to matching network identity; no key output |
| R4 | Hub/Piston availability and recovery lifecycle | Boot non-Z-Wave services despite unreconciled controller failure, expose explicit booting/reconciling/degraded/ready health states and retries, decouple Flutter startup/Sentry settings from unrelated RF unavailability, recover Piston normally and adopt actual inventory when radio becomes ready; bounded restart and no permanent generic readiness loop |
| R5 | End-to-end fault injection and physical acceptance | Repeated power cuts/reboots at every durable phase and UI/device recovery boundary, including first/second boot, real enrolled classic/LR/sleeping sensors; preserve data and identity unless explicit authorized restore/recommission; exercise degraded boot and return to normal without manual marker deletion |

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
no stale completions, and hub readiness/degraded state plus a bounded route
back to readiness. Also test missing/stale/malformed journal files, permission
or storage errors, corrupt/truncated stores, mismatched network/backup and
unavailable/replaced radio. Operator repair must be explicit and evidence-based,
not a generic reset fallback. Success requires the actual Macaw UI/Piston
workflow and device communication, not simply a booted BEAM.
