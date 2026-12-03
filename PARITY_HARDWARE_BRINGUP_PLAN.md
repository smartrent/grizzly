# Native backend: controller parity and hardware test build

## Objective

Deliver a single-backend Grizzly build suitable for testing on a real Z-Wave
controller and representative devices. Complete the first four remaining
parity areas: controller application capabilities, operation lifecycle,
inclusion/SmartStart and controller management. Preserve the accepted inventory
and upstream mailbox implementation. This is a **hardware test candidate**, not
an authorization to deploy to customer networks or remove ZIPGateway.

### Starting point

| Repository | Starting revision |
|---|---|
| Grizzly | `18d3e59` |
| Zwrap Rust | `c362f2a` |
| Core | `5742386` |

The core must continue to descend from the actual upstream EU/LR revision
`d08e72187629b7fc1c640e6fc00078ae79438d2f`. The latest inventory matrix is accepted
at implementation revision `0d564d7`; see `PARITY_INVENTORY_SLICE_REPORT.md`.
Previous application, receive, provisioning and mailbox slice reports contain
reusable work; they are not instructions to reimplement it.

### Scope and sequencing

Implement in dependency order, rather than the numerical order of the four
areas. In particular, learn mode, failed replacement and autonomous inclusion
need trustworthy operation ownership first.

| Milestone | Delivers | Task IDs |
|---|---|---|
| M0 | Reproducible target baseline and safe lab bring-up | L09, bounded L01/L02 |
| M1 | Management lifecycle, identity, reset, cancellation and correlation | P07/P09/P10, bounded L01/L02 |
| M2 | Effective controller application profile and shared handlers | C15/C17/P13, C03/C04 |
| M3 | Manual inclusion/exclusion and autonomous SmartStart | P04–P06/P11, relevant P08/P12 |
| M4 | Learn, replacement, update and secondary-controller workflows | C01/C02/C05/C06/C18 |
| M5 | Integrated target candidate and hardware acceptance runbook | All above |

M0 should happen early: it is wasteful to complete the protocol tasks before
finding that the real target cannot run the native helper. Each subsequent
milestone produces a repeatable build from committed revisions. A baseline or
intermediate build may be used in a lab before M5, with its capability limitations
explicitly documented. Separate host/build gates from physical acceptance: the
implementation work produces an image for the hardware owner to test, rather
than requiring those physical tests to have passed before producing the image.

Out of scope: full diagnostics/health policy, general raw CC API, OTA/OTW,
general-purpose recovery/backup product features, all metadata editing, full
certification, production backend migration and ZIPGateway retirement. Include
only the lifecycle, target packaging, provisioning and diagnostic pieces needed
for safe completion and observation of these four areas. If a prerequisite
reveals a serious defect (e.g. destructive reset behavior), fix it rather than
waiving it at the gate.

## Non-negotiable architecture

- Compile exactly one backend. No automatic fallback, shared serial ownership,
  or conversion of a ZIPGateway network store into a native store.
- Keep the actual upstream Contiki mailbox as the only scheduler, including
  awake sessions and automatic WUNMI. Do not reintroduce the old Elixir queue,
  classification TTL or wake policy. Preserve original logical deadlines.
- C owns NM/S0/S2/transport, RF operations, NIF publication and native state;
  Rust owns copied FFI lifetimes, helper-local request tracking and watchdogs;
  Elixir owns application execution, report matching, task intent and storage
  presentation. Only the isolated native owner thread calls C.
- Metadata reads/edits use existing coordinated SQLite maintenance. No direct
  database access during native ownership and no new family of native CRUD APIs.
- Keep request acceptance, RF admission, TX completion, application completion,
  timeout, cancellation intent and confirmed retirement distinct.
- Derive command versions, role facts, status meanings and supported options
  from the selected SDK/NCP, existing reference implementation and authoritative
  specifications. Record exact references/revisions in each slice report. If a
  required fact cannot be obtained, do not invent it or advertise that feature.
- Bound callbacks, queues and report data. Do not log private or network keys,
  DSK user-input secrets, unredacted security exchanges or production databases.
- Preserve user mise files, meaningful local commits, backup refs and validation
  evidence. No push without authorization.

## M0 — Establish the hardware build lane

**Inputs needed from the hardware owner**

- The consuming application/firmware repository and deployment command (not
  present in these three worktrees).
- Host/target CPU architecture, OS and libc; for Nerves, the exact `MIX_TARGET`,
  system/toolchain revision and OTP version. Do not infer the Rust target from
  an architecture name alone.
- Controller module, SDK/firmware version, serial path, intended RF region,
  supported classic/LR modes, and configured product/hardware identity.
- A spare controller or authorized disposable test network, a known compatible
  legacy test build, representative devices, and a second controller for
  learn/secondary-controller scenarios. Use the intended test region only.

**Implementation/build work**

1. Pin all three repository revisions and consuming application dependencies.
   Check that the consuming app does not force legacy backend configuration or
   call ZIPGateway-only APIs during ordinary startup/inclusion.
2. Audit `build_support/backend_profile.exs`, `scripts/check_backend_builds.sh`,
   `../zwrap-rust/mix.exs` and `../zwrap-rust/native/zwrap_port/build.rs` against
   the actual target. Host release assembly is already automated. Non-host Mix
   requires explicit `CARGO_BUILD_TARGET`; that check alone does not establish
   cross-compilation correctness.
3. For cross-builds, configure the matching Rust target, C compiler, linker,
   archiver, sysroot and bindgen target/include arguments using the actual
   firmware toolchain. Verify C/bindgen agree on layout and defines (including
   configured node limits), and that deployment packaging selects the correct
   `priv/zwrap_port`, manifest and same-target BEAM/native dependencies. Fix
   dependency/target cache isolation as needed in the existing build path.
4. Add a repeatable target build/test smoke command and artifact manifest. Check
   executable architecture, loader/shared-library dependencies, executable mode,
   core ABI, compiled backend and dependency isolation. Include source hashes,
   target/toolchain and firmware/release/helper hashes. Do not include secrets.
5. Start the existing native profile with explicit test data paths and actual
   identity settings. Confirm one serial owner, startup, inventory, local
   application info, a known-device GET/SET and genuine completion. Check
   controlled stop/restart releases the serial port and preserves native stores.
   If planned-stop behavior is insufficient for this, pull only that part of M1
   forward; don't use unclean shutdown as the normal procedure.

**Build gate M0:** a reproducible baseline artifact for the selected target passes
architecture, packaging and dependency checks. Hand it to the hardware owner.
**Physical gate M0:** a real target can boot the native helper, communicate
with a known lab device, stop it and reboot with the same native identity.
Capture startup failure and recovery evidence if any step fails. Do not attempt
factory reset, learn or replacement yet. A fake-NCP/host smoke run alone does
not close the physical gate. Implementation may proceed in parallel with lab
feedback, but target failures block integrated physical acceptance.

## M1 — Complete lifecycle ownership before destructive management

**Current gaps:** `lib/grizzly/backends/zwrap/management.ex` retires some stop
requests on abort acceptance; `Grizzly.Network.reset_controller/1` clears
storage on any completed command report; context-free native operations have
partial guards and no uniform identity/status contract. Existing inventory
queries correctly reserve their slot through terminal result, and managed
mailbox sends already retain wire ownership past logical timeout. Reuse those
patterns.

**Work**

1. Define a common management-operation contract across
   `zipato_zwave_core_runtime.c`, `zipato_zwave_core_response_handler.h`,
   `pal/CC_NetworkManagement_custom.c`, the Rust `command/core/pending/events`
   modules, and Grizzly `Management`, `Connection`, `Inventory`, `InclusionServer`
   and `Inclusions.ZWaveAdapter`.
   - Opaque helper-scoped operation ID, kind, target, origin, phase, acceptance
     and terminal outcome. Define legal native transitions and preserve raw
     status separately from interpreted result.
   - One authoritative NM reservation; reject conflicts explicitly. No new task
     queue required. Include autonomous starts in the same ownership model.
   - Correlate progress, terminal event and cancel/status observation to the
     accepted operation. IDs must be assigned before any synchronous callback.
     If a native callback family has no context, prove retirement before reuse;
     adding an ID at the host after an ambiguous callback is insufficient.
   - Keep v4 mailbox ownership intact. Version the public ABI/schema if layouts
     or callback contracts change; update bindings, API docs and coverage guards.
2. Audit the callback families used by these milestones: inclusion/exclusion,
   reset, learn, failed removal/replacement, network and neighbor updates,
   return-route/SUC steps used by NM and security progress/completion. Record
   whether a callback is progress or terminal, ownership/reuse rules, timer
   lifetimes and synchronous completion behavior. Retain bounded copies.
3. Replace synthetic stop completion with native-confirmed retirement. A client
   may time out while cancellation is pending; it may not start a conflicting
   operation until the native owner is safe. Preserve success if it won the race
   with cancel. For unresolvable callback loss, mark a recovery state and retire
   the helper rather than replaying destructive work. Do not reset the radio as
   a generic timeout recovery strategy.
4. Fix reset and identity handling. Validate genuine successful set-default
   outcome before clearing Grizzly storage/associations. Re-read native Home ID,
   local node ID, role and capabilities after reset/learn/role change. Freeze
   new dispatch during transition; invalidate stale request/session/receiver
   state and connections at the appropriate confirmed identity boundary. Preserve
   unresolved ownership until callbacks/retirement. A failed or busy reset does
   not erase state. Reconcile persisted records after confirmed transitions and
   require explicit recovery on inconsistent readback.
5. Implement the minimal planned stop/restart path needed for the lab and identity
   transitions: ingress closed, accepted operations drained/retired, maintenance
   quiesced, helper exit confirmed, serial descriptor released, new helper
   initialized and identity revalidated. No overlapping process or endless rapid
   restart loop. Keep existing maintenance journal fail-closed.
6. Complete host report correlation for these operations and application request
   matching: original deadline, attempt, actual admission, node/endpoint/security
   context and protocol IDs where available; ambiguous GETs remain serialized by
   native/host response ownership. Define multipart completion and unsolicited
   fallthrough. Don't claim perfect provenance where the wire lacks an ID.

**Regressions/gate M1**

- Deterministic synchronous/deferred callback tests, progress versus terminal,
  duplicate/late status and unrelated ID, caller death/timeout and busy overlap.
- Stop/start races, success before abort, missing callback/recovery, reset while
  busy, failed reset preserving storage, genuine reset and coherent new identity.
- Helper stop/restart while idle and while work is pending; no lost ownership or
  serial reuse before exit. Existing inventory, SQL maintenance, mailbox and
  receive integration continue to pass. No application-level retry replays an
  accepted destructive operation.
- Lab checkpoint: can cancel manual listening modes, query state, safely restart
  the native helper and perform a confirmed reset on a disposable network.

## M2 — Finish controller application capabilities

**Reuse:** ABI-4 live `:application_info`, fixed `:grizzly_v1` publication, Version
v1, conditional Manufacturer Specific v1, bounded association mutations/reports,
RF context replies and Multi Command validation. These are already implemented;
see `PARITY_APPLICATION_SLICE_REPORT.md` for the historical implementation.

**Work**

1. Define a versioned effective capability descriptor for the host profile:
   native handlers and actually implemented host handlers, class versions,
   public/secure placement, node/device role and effective identity. Reuse the
   existing NIF builder and live snapshot in `pal/ZW_ZIPApplication_fake.c`,
   with explicit configuration/model facts passed through initialization. Choose
   a deliberate new profile/version rather than claiming new support silently.
   Verify NCP publication acceptance, local RD root and live descriptor agree;
   invalidate and republish on the lifecycle boundaries established in M1. Keep
   standalone Zwrap consumers from advertising unprovided Grizzly services.
2. Implement Z-Wave Plus and Version v2/v3 in `Capabilities` and `Application`,
   reusing existing codecs (`zwaveplus_info_report`, `version_report`,
   `version_capabilities_report`, `version_zwave_software_report`). Audit which
   fields can come from actual NCP SDK/firmware, configured product information
   and host release metadata. Validate role/icon and version mappings. Keep
   unavailable optional features unadvertised; do not synthesize mandatory facts.
3. Complete local and RF Association/Multi Channel Association/AGI for supported
   groups, actual capacity, unsupported group behavior, valid destination forms
   and bounded fragments. Align advertised versions with handlers. Implement the
   real lifeline notification workflow for required controller events, including
   reset preparation, with genuine outcome tracking; no invented command list.
   Preserve existing all-or-nothing mutation and context-specific RF replies.
4. Route supported `:gateway` and actual-local-ID application requests to the
   same Grizzly service as authorized RF requests. Retain root-only behavior
   unless actual local endpoints are configured and modeled. Audit legacy
   unsolicited-response callers so no native service silently forwards to ZIP.
5. Finish Multi Command/Supervision semantics for genuinely asynchronous work.
   Keep full-container validation and authorization. Return Working/duration/
   status-update behavior only for real asynchronous handlers and only as
   supported by the specified session contract. Track bounded session lifetime,
   task completion, duplicate handling, multicast follow-up and epoch invalidation.
   Never turn a decoder success, queued send or lost worker into actuator success.
   If all exposed app mutations are synchronous, do not invent a delayed one;
   implement/test async lifecycle with a genuine supported task or leave the
   corresponding optional capability unadvertised.
6. Complete scheme-dependent profile coverage, including S0-only if supported by
   the selected hardware/role. Revalidate DSK selector display and NIF send after
   role/identity changes. Do not weaken security or make arbitrary NM commands
   into RF application services.

**Gate M2:** compare published NIF against actual Version CC responses and the
local descriptor, including absent capability behavior, S0/S2/unsecure profile
cases, context-correct replies, associations/group bounds and real execution
outcomes under Multi Command/Supervision. Exercise prior regression cases and
build an M2 candidate for physical NIF/interview and lifeline testing. Any
unimplemented required class remains an explicit M5 blocker, not a claimed
capability.

## M3 — Manual inclusion, exclusion and autonomous SmartStart

**Reuse:** existing native NM inclusion FSM, copied bounded NIF list, SmartStart
provisioning store and full-width LR Network Status TLV codec. The current
Grizzly facade maps only a subset of options and leaves unsolicited SmartStart
completion as a native event without application adoption.

**Work**

1. Create an explicit option/eligibility table from the ZIPGateway facade and
   selected native NM implementation. Map supported inclusion/exclusion modes,
   range/power/explore options and security choices through typed native inputs.
   Keep compatibility conveniences but return precise unsupported-capability
   errors for genuine role/NCP/protocol restrictions. Validate before starting
   an operation; report effective choices. No raw Serial API shortcut.
2. Extend `Grizzly.ZWave.Security`, relevant command codecs and wrapper mapping
   for classic/LR key classes. Keep wire key masks, native RD security flags and
   keystore slot flags separate. Preserve existing correct mappings and opaque
   unknown metadata. Bind key/DSK prompts and user accept/reject responses to the
   actual operation. Only support challenge lengths and options verified against
   the protocol and selected SDK; reject stale/mismatched responses without
   changing another operation. Do not silently fall back to weaker security.
3. Extend bounded native progress/outcome events at their owning FSM transition:
   actual operation/node identity, origin, raw result, protocol progress, granted
   classes and failure reason when available. Distinguish added-but-security-
   failed from successful completion, cancellation and later interview completion.
   Use semantic full-width IDs, not truncated legacy packet fields. Obtain durable
   node facts through the coordinated directory when ready; do not make up
   missing metadata or store key material in application reports.
4. Use M1 operation ownership in `Management`, `InclusionServer`, status server
   and adapter. Match every prompt and terminal event; avoid treating all status
   events as completion. Store completed inclusion metadata exactly once for the
   confirmed identity and nonzero valid node. Preserve/report partial and failed
   outcomes without presenting them as a successful secure device. Removal
   cleanup only follows confirmed removal, never a stop or timeout.
5. Adopt autonomous SmartStart. Publish the actual native start/terminal facts
   from the SmartStart branch, create a Grizzly lifecycle without a fabricated
   explicit request, and reconcile provisioning status, membership and completed
   directory metadata with the same handler/storage path as manual inclusion.
   Deduplicate events, including subscriber reconnect and restart reconciliation;
   no claim of durable exactly-once across arbitrary crashes unless proven.
   Preserve upstream inclusion WUNMI suppression and native scheduler behavior.
6. Complete provisioning concurrency/iteration behavior necessary for this
   workflow: mutation vs active inclusion, reset/restart persistence, opaque TLV
   preservation and stable or explicitly invalidated iteration. Do not duplicate
   the native provisioning store in Elixir. General provisioning enhancements not
   required for these workflows remain a later slice.

**Gate M3:** deterministic and actual-helper tests for supported manual modes,
classic/S0/S2 and classic/LR SmartStart cases available on the reference hardware,
reject/cancel/timeout, overlapping autonomous/manual requests, non-1 controller,
node IDs above 255, persisted DSK/security facts and inclusion/exclusion/restart.
Test sleeping-device inclusion, interview completion and ordinary delivery using
actual mailbox admission. Confirm application handlers and storage receive the
correct outcomes, not only native debug events. Produce a lab inclusion candidate.

## M4 — Controller management and role changes

**Current facts:** native control operations 3 (network update), 5 (classic failed
replacement) and 6 (classic neighbor update) exist. Learn/stop controls 1/2
explicitly reject requests because the inherited security/reset FSM is disabled.
There are response variants for learn and replacement, but they currently lose
important operation/status details. Do not bypass these restrictions by invoking
raw Serial API functions from Elixir.

Implement in this order:

| Work package | Implementation | Acceptance |
|---|---|---|
| M4a: network and neighbor update | Audit existing NM/serial callbacks, preserve progress/terminal status, requested node, role/capability result, timeout and cancellation under M1. Reconcile membership/RD after confirmed network update via native facilities. Expose typed wrapper operations/public Grizzly reports; retain primary no-op where appropriate. | Primary no-op, supported secondary update, changed membership, unsupported/no SUC, successful classic neighbor update, offline/timeout, no premature slot reuse; precise LR mesh-only capability rejection. |
| M4b: failed replacement | Connect the existing native replacement FSM to typed start/stop options and M3 security workflow. Preserve original node ID; validate failed/role/eligible state; distinguish still-working node, progress, bootstrap failure and terminal replacement. Refresh affected RD/application storage after confirmed outcome. | Replace a failed lab device with a compatible one at the same ID, verify updated interview and valid association handling; reject a working node, cancellation, failure/restart; no fake success or silent narrowing of LR ID. |
| M4c: learn mode | Audit disabled branches in `pal/CC_NetworkManagement_custom.c`, `src-gen/Secure_learn.c` and native security/reset/initialization paths against the selected SDK/reference. Restore only complete verified FSM transitions, with bounded typed start/stop and progress, proper probe/transport ownership, actual join/leave outcomes and M1 identity/capability refresh. Connect to `Grizzly.Inclusions.learn_mode/1` and stop. | Join and leave a disposable second-controller network, including supported authenticated join and learn modes; stop/failure/timeout, correct new identity and restart, optional interview status; no stuck busy or guessed success. |
| M4d: secondary roles and NIF/DSK integration | Verify real SUC/SIS/inclusion-controller role and supported remote procedures; finish required native role/return-route/security transitions. Map local identity consistently across public facades, local NIF/DSK and application profile. | Two-controller membership update and supported role workflows with actual non-1 local ID, role-dependent NIF, appropriate unsupported-role errors; no routing local administration to node 1 or arbitrary RF peers. |

For C18, distinguish remote Z-Wave procedures supported by the protocol from
administration of an independently hosted controller. The latter requires its
own authenticated service and is not a radio command emulation; include it in
this milestone only if the consuming application's existing 1–4 task callers
actually require it. Log the capability boundary explicitly. If full secondary
or learn support cannot be proven on the target's firmware, keep it disabled and
record the gap; don't call M4 complete for unsupported software paths.

**Build gate M4:** actual-helper regressions for all enabled pathways, including
simulated role changes. Review any new native callback family, bounds, ownership,
maintenance interaction, role/identity transitions and recovery separately.
Two-controller hardware acceptance follows the build handoff (H9 below); it
cannot be substituted with fixture evidence.

## Validation and checkpoint discipline

For each milestone:

1. Record source revisions and implement failing-before regressions for identified
   gaps before fixing them. Save traces/logs of failures outside source trees.
2. Run strict targeted C harnesses for touched native ownership/state paths,
   normal and ASan fake NCP tests, Rust tests and callback/API coverage guards,
   wrapper actual-helper and Grizzly integration tests. Add scripted deterministic
   cases rather than masking intermittents with sleeps or longer timeouts.
3. Keep both compile profiles working. Use formatting, Clippy, strict Credo,
   production warnings-as-errors and assembled artifact checks. Re-run applicable
   target smoke tests. Commit responsibilities together, with ABI-dependent
   companion revision requirements recorded in a milestone manifest/report.
4. For the integrated candidate, run the full, unchanged-source matrix:

```sh
# From Grizzly, after committing the candidate sources in all three repos.
export ZWAVE_CORE_ROOT="$(realpath ../zipato-zwave-core)"
export GRIZZLY_ZWRAP_PATH="$(realpath ../zwrap-rust)"
# Use the validated Python environment with cryptography installed.
ARTIFACT_DIR=/tmp/zwrap-hardware-candidate-validation \
  PARITY_FULL_ASAN=1 MAKEFLAGS=-j8 bash scripts/validate_parity.sh
```

Retain all source manifests and failed runs, inspect logs for unexpected
sanitizer reports, assertions, callback loss, crashes and recovery. Resolve the
existing whole-stack UBSan startup issue before claiming whole-stack UBSan
acceptance; this matrix currently uses strict targeted checks and address-only
whole integration. Review pre-existing reset SQLite diagnostics for impact on
new learn/reset flows. A successful retry is not proof of intermittent repair.

## M5 — Package and test the real-device build

### Build recipe

For a native Linux host with matching architecture/toolchain this existing
recipe builds a Grizzly host release. The consuming application normally needs
its **own** release/firmware built with the same pinned dependency sources.

```sh
export GRIZZLY_BACKEND=zwrap
export GRIZZLY_ZWRAP_PATH="$(realpath ../zwrap-rust)"
export ZWAVE_CORE_ROOT="$(realpath ../zipato-zwave-core)"
export MIX_ENV=prod
mix deps.get
mix compile --warnings-as-errors
mix grizzly.check_build
mix release --overwrite
```

The Grizzly host artifact is `_build/zwrap/prod/rel/grizzly`. It is not an ARM or
Nerves image. From the consuming application, use absolute dependency paths (or
pinned published revisions), the exact target toolchain selected in M0, the
same `GRIZZLY_BACKEND=zwrap` build input **before** dependency resolution, and the
product's normal packaging process. Set `CARGO_BUILD_TARGET` explicitly for a
non-host Mix target. For Nerves, resolve `MIX_TARGET` and toolchain variables in
the actual firmware project before running its normal `mix firmware` workflow.
Do not substitute a host-built executable into the firmware image or guess the
sysroot. Verify the actual installed artifact and compiled backend on target.

Startup uses the product's existing `Grizzly.Supervisor` configuration. Set the
actual serial path, calibrated region/power settings and explicit manufacturer,
product and hardware information; put `zwrap_options[:data_dir]`, association
storage and application storage in separate persistent lab locations. Keep
native default traffic/key logging restrictions. Include documented startup,
controlled stop and recovery steps in the build handoff.

### Physical acceptance checklist

Use only authorized test devices and a disposable controller network. Do not
run another stack against the same serial port. Do not attach the first image
to an existing production network or reuse ZIPGateway persistence. For resets,
exclusion, replacement, learn and role changes, explicitly identify which lab
network will change and obtain the tester's confirmation. Keep a known-good
same-backend candidate and separate legacy build available; recovery does not
mean switching a deployed native store to the legacy backend.

| Test | Physical procedure | Pass evidence |
|---|---|---|
| H0: boot/restart | Start native stack, inspect effective configuration/identity, stop and restart without reset. | Ready state, correct backend/ABI/region/identity, serial release, persisted membership. |
| H1: baseline application | Include a known compatible device; ordinary GET/SET/report and listening-mode inspection; query classic/LR inventory. | Correct results and genuine TX callbacks, no ZIP process, no phantom membership. |
| H2: controller capabilities | Use a compatible peer/controller or protocol test tool to query NIF, Plus, Version, Manufacturer and supported CC versions. Exercise lifeline associations. | Actual observed NIF agrees with local descriptor and responses; valid group capacity, security context and unsupported behavior. |
| H3: application envelopes | Exercise supported single/root/multi-endpoint requests, Multi Command and actual supervised operations. | Correct contextual replies, final execution outcomes, duplicate handling; no false supervised success. |
| H4: lifecycle | Cancel pending inclusion/exclusion, start again only after confirmed terminal outcome. Test busy and timeout behavior, then planned restart. | Truthful state transitions, no wrong-owner completion, no stuck operation, no unintended storage loss. |
| H5: manual security | On representative supported classic devices, exercise unsecure/S0/S2 inclusion, rejection and authenticated workflow. | Agreed security classes, correct prompt ownership and metadata, no downgrade, usable interview/communication. |
| H6: SmartStart | Provision and power up a supported classic device and supported LR device; restart the app/helper after completion. | Autonomous start/progress/final adoption in Grizzly, correct full-width IDs and provisioning state. |
| H7: sleeping/endpoint | Include a sleeping device and multi-endpoint device; inspect cached topology and schedule normal delivery at wakes. | No second scheduler, expected admitted delivery/WUNMI, accurate cached-only facts, no failure just from sleep. |
| H8: management | Perform supported neighbor/network update, failed-node removal and failed replacement on lab devices. | Detailed terminal result, correct membership and replacement ID; failure paths preserve explainable state. |
| H9: controller roles | Use a second controller for learn/join/leave and supported role/update scenarios. | Correct persistent Home/local ID and role, capabilities republished, no stale callbacks or connections from previous identity. |
| H10: reset/recovery | On the disposable lab network only, exercise reset after valid drain, then rebuild/reinclude. Test rejected reset and controlled helper loss separately. | Confirmed reset governs storage clearing; rejected reset leaves it intact; recovery returns coherent identity and serial ownership. |

Record each row as passed, failed, or not tested, with hardware/firmware details,
source/artifact hashes, operation IDs/statuses, redacted logs and observed state.
Do not force unsupported radio modes. If LR, S0 or a second controller is not
available, mark that coverage untested and retain the corresponding acceptance
gate; it does not block unrelated lab tests. Prefer tests that verify actual RF
outcomes over merely receiving a native acceptance status. Stop a destructive
scenario on identity/readback mismatch, unexpected security result, persistent
maintenance fault or unreconciled operation; preserve evidence before recovery.

### Candidate handoff and done criteria

Provide a cross-repository revision manifest, target build instructions and
artifact hashes, effective supported-task matrix, startup configuration example
without secrets, redacted diagnostic collection and the above test checklist.
Keep known unsupported operations explicit. M1–M4 implementation and host gates
must pass before the integrated candidate is designated ready for hardware
acceptance. M0 must produce and verify the actual target artifact. Physical
results may still be pending at image handoff. The user can begin
physical testing with earlier milestone candidates, but final 1–4 acceptance
requires physical evidence for the applicable workflows.

Do not conflate this result with OTA/OTW, broad recovery/health policy, full
certification or production retirement acceptance. ZIPGateway stays available.
