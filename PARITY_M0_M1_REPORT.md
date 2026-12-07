# M0/M1: native build lane and management lifecycle

Implementation follows `PARITY_HARDWARE_BRINGUP_PLAN.md`. The host build and
M1 lifecycle slice have passed host validation. The first consuming firmware
project is now identified as `../smartrent_hub/smartrent_hub_fw`, target `macaw`.
The AArch64 helper cross-build is verified; full firmware assembly and physical
acceptance remain open. Do not flash the host OTP release as a firmware image.

## M0

- `scripts/build_native_candidate.sh` builds a clean pinned native host release,
  verifies the compiled backend and installed helper, records source manifests,
  toolchain, ELF/loader/dependencies, offline ABI/target info and archive hash.
  It neither opens a serial port nor programs a controller.
- `scripts/verify_native_artifact.py` checks an extracted production helper and
  its Mix manifest against an explicit Rust target, Mix target, ABI and loader.
  Negative tests cover incompatible architecture, loader and manifest. The
  tool does not prove that every firmware library is installed.
- Non-host build paths are separated. Cargo requires a matching configured
  target/sysroot; bindgen and C receive matching target/sysroot settings.
  Wrapper `priv/zwrap_port.manifest` includes target, ABI and SHA-256. The
  compiler and linker must still be configured by the consuming firmware
  project. No cross-toolchain/hardware compatibility claim is made.
- Physical serial locking is nonblocking and exclusive; `--build-info` on
  the helper reports its compiled ABI/target without any radio initialization.

## M1

- **ABI 5:** native NM FSM assigns monotonic helper-scoped operation IDs before
  real submission, including autonomous inclusion. Additive control operations
  17/18/19 provide managed start, ID-specific cancel and active/last reservation
  observation. Result callbacks preserve operation ID, actual status and target
  where available; `management_event` distinguishes active/retired ownership.
  Existing mailbox ABI-4 behavior and scheduling are unchanged. Learn remains
  disabled; no incomplete security/role workflow was enabled by this slice.
- Track serial callbacks for add/remove, set-default, neighbor, network update,
  failed removal/replacement, and remaining return routes with actual echo
  IDs. Progress is not terminal, one-shot pointers clear before dispatch,
  wrong ID cannot release work, and missing callbacks remain busy until safety
  watchdog/definitive helper loss. Stops while seeking a device wait for real
  callback, preserving progress that wins the race. S2 cancellation uses the
  existing abort transition and genuine security outcome. S0 or committed
  radio/probe phases without a verified cancellation contract return busy.
  No claim that the SDK's eight-bit echo is unbounded generation provenance.
- Reset/neighbor timeouts no longer manufacture callbacks or reset the radio
  to clear unresolved ownership. Conflicting NM requests return busy. Raw
  SAPI mutation of owned NM/route/learn/reset callbacks is rejected. Security
  terminal callback observers are one-shot. Native query/NM watchdogs bound
  accepted waits; logical timeout is not native cancellation.
- Grizzly uses managed starts/cancel IDs. It holds a validated terminal result
  through the matching native retirement observation, maps both original and
  stop waiters to that outcome, and preserves raw status/operation facts.
  A stale ID, malformed terminal or missing retirement cannot create success.
  Prompt phases guard key/DSK replies; complete public challenge-option/ID
  contracts and autonomous adoption remain M3 work. The inclusion adapter
  retains original native timeout ownership through prompt acknowledgements.
- Durable `.host-transition` markers protect explicit reset, inclusion,
  exclusion, failed removal and planned shutdown. An uncertain destructive
  operation faults the backend without automatic replay/reopen. Do not delete
  the marker merely to resume; reconcile actual NCP/native/application state.
  Memory-only operation status is helper-scoped; no durable exactly-once claim.
- Successful reset is reconciled by the backend even if its original caller
  timed out: verify reported Home ID against current native identity, refresh
  local ID/capability/role facts, clear application storage/associations only
  on confirmed success, invalidate connection/receiver epochs, then retire.
  Busy/failed reset preserves storage. Directory pauses at reset/shutdown
  boundaries; maintenance is never bypassed. User-defined alternate association
  servers remain caller-owned. Role facts are observed at startup/reset/restart;
  learn/handover identity transition implementation remains M4 work.
- `Grizzly.Backends.Zwrap.stop_native/0`, `start_native/0`, `restart_native/0`
  provide the quiet planned lifecycle: refuse busy or leased work, close
  ingress/SQL, freeze native scheduling, stop helper and observe actual process
  exit before replacement; restart checks the same identity/role and resets
  the helper epoch. Pending requests are not silently purged to make stop ready.
  For unconfirmed shutdown/identity mismatch, fail closed. Normal supervisor
  termination is still an OS process boundary, not a general native shutdown
  API. OTW/programmer/recovery and backups are later milestones.

## Validation so far and limits

Focused strict C serial, node-add and maintenance harnesses passed. Existing
55-case fake-NCP suite passed (1 reduced-build skip) at an intermediate source
checkpoint. Focused actual-helper tests covered managed cancel/retirement,
wrong cancel ID, shutdown busy and actual exit; native Grizzly tests covered
failed reset storage preservation, late successful reset, stale terminal ID,
uncertain destructive-operation fault and planned restart with identity readback.
All intermediate failures are retained in `/tmp/zwrap-lifecycle-validation.M68PZt`.
The final matrix and artifact evidence are recorded below.

Remaining within M1: physical stop/cancellation callback behavior on target SDK,
complete callback audits of currently disabled learn/remote role paths, stronger
wire provenance where the protocol lacks an ID, durable reconciliation of
unknown autonomous results and complete recovery workflows. Current C code
still uses upstream serial protocol retry behavior and bounded echoes; these
are not physical timing/certification guarantees. No new mailbox policy or
runtime fallback. Per the plan, M2–M4 functionality is not implemented here.

## Host acceptance

The final `PARITY_FULL_ASAN=1` matrix completed with exit status 0 at
`/tmp/zwrap-lifecycle-validation.M68PZt/full-matrix-03`. Exact tested revisions:

| Repository | Revision |
| --- | --- |
| Grizzly | `e5392af8559a5fc301b43fbe03bd175e8568ea5e` |
| Zwrap | `be94014d5b270c46d8d3cf2c920143b71dd6b651` |
| Core | `91621724eb402bdd2cf46d4f20b26a5ebd25e0bd` |

Before/after source manifests match, with clean trees. The pinned upstream
`d08e72187629b7fc1c640e6fc00078ae79438d2f` remains a real core ancestor.
The first matrix failed because legacy association reset fixtures did not
supply a confirmed reset outcome; `73cf905` corrected the fixtures and added
failed-reset preservation. The second passed both simulator suites, wrapper
and legacy tests, but strict Credo rejected a nested module reference.
`e5392af` corrected that alias, and the complete third matrix passed:

- Eleven strict C sanitizer/unit/reduced-build checks and legacy serial compile.
- 55 normal and 55 address-sanitized fake-NCP cases, one skip in each;
  two additional reduced-capacity integration cases.
- 37 Rust tests and Clippy with warnings denied; 63 wrapper tests.
- 81 native Grizzly tests; 1,196 ZIPGateway tests and 53 doctests (six excluded).
- Source/artifact verifier tests, formatting, strict Credo, both production
  build profiles with warnings as errors, stale-artifact checks and assembled
  host release isolation.

A scan of 214 retained logs found no sanitizer finding or unexpected panic or
crash. The intentional fatal-assertion fixture at `tests/unit/test_serial_tx.c:429`
was exercised. The 300 `SQL Error: Unknown` reset-initialization diagnostics
in 60 logs match the pre-existing inventory matrix pattern; this is not a
SQLite recovery acceptance claim. SUC rejection, malformed frame and failed
probe fixture diagnostics remain. Evidence includes `diagnostic-audit.json`.

The separate host candidate assembly succeeded at the previous Grizzly test
checkpoint `73cf905` (the subsequent change was a test-only alias):
`/tmp/zwrap-lifecycle-validation.M68PZt/host-candidate/grizzly-host.tar.gz`.
Archive SHA-256:
`e919d73d9c83c7e4291605061ad58908ffd8dc8256b5769badf57e46e9b06f1c`.
The installed helper is ABI 5, `x86_64-unknown-linux-gnu`, with loader
`/lib64/ld-linux-x86-64.so.2`. Host artifact assembly is not firmware acceptance.

## First hardware target: Macaw

The SmartRent Hub checkout was based on `48125943` (firmware 1.38.3).
The target integration is on local branch `zwrap-macaw-bringup`, commit
`a82c1464146b84f929ad5f3256e7908fbad2a76d`. It adds an opt-in compiled native
profile, separate dependency/build/lock paths and Z-Wave-related stores,
backend-aware startup and health presentation, an omitted legacy bridge,
OTW and unqualified PTI integration, and a build-only artifact verification
script. Legacy profile defaults and original firmware lock are preserved.
See `../smartrent_hub/smartrent_hub_fw/ZWAVE_MACAW_BRINGUP.md` and
`scripts/build_zwrap_macaw.sh` in that firmware project. Both dependency-free
configuration preflights passed; the entire HubCore/Piston runtime has not
been compiled or exercised under this profile.

The installed Nerves AArch64 GCC 13.2.0 toolchain cross-built the wrapper with
warnings as errors, `MIX_TARGET=macaw`, `MIX_ENV=prod`, Rust target
`aarch64-unknown-linux-gnu`, explicit matching linker/archiver/sysroot and
ABI 5. Fresh verified evidence, with identical before/after manifests at
all three tested revisions above:

`/tmp/zwrap-lifecycle-validation.M68PZt/macaw-cross-verified`

- Helper: `mix/lib/zwrap/priv/zwrap_port`.
- ELF machine 183, class 2 (64-bit AArch64), loader `/lib/ld-linux-aarch64.so.1`.
- Required libraries: `libgcc_s.so.1`, `libm.so.6`, `libc.so.6`.
- Observed GLIBC symbol requirements through 2.34; actual Macaw system library
  compatibility remains to be checked against the assembled firmware.
- SHA-256: `6dced4da4a613a34749e8404a9d9672eebdeaeb89bbaf19dd8ca565192f6b4ae`.

The firmware lock specifies `nerves_system_macaw` 0.20.0, while the original
firmware tool configuration requests OTP 28.5.0.9 and Elixir 1.18.4.
Use matching system OTP and an explicit Elixir 1.19+ override (required by
Zwrap); the standalone cross-build used the available host Elixir 1.19.5 /
OTP 28 toolchain, not a matching assembled Macaw BEAM system. The selected
Nerves system artifact is not installed locally. The configured UART is
`/dev/ttyZwave` (ttyS3) and the board advertises an 800-series radio; actual
module firmware, RF region and calibration are unobserved.

Full firmware preflight (`macaw-firmware-preflight-04`, exit 1) reached Mix
private package retrieval but failed with HTTP 401 from `hexpm:smartrent`,
including an unknown private package in the lockfile. Its source manifests
remain unchanged. Earlier detached-worktree preflights exposed and addressed
Mix target dependency divergence; an intermediate invocation also encountered
an untrusted Hub mise configuration, avoided by explicit tool paths. No
private dependency was bypassed or replaced. No `.fw` image or device boot
was accepted. Finish with normal authorized dependency/system retrieval,
complete target build/assembly verification, and H0/H1 physical smoke on a
fresh disposable radio/network. M2–M4 and production retirement remain open.

## Macaw configuration/toolchain follow-up

The firmware now takes its backend choice exclusively from `config/macaw.exs`
(`zwave_backend = :zwrap` on the lab branch). Mix reads the target configuration
before dependency convergence to choose the local dependency and build/lock
paths. Grizzly as a dependency uses the consuming compile-time application
configuration; standalone Grizzly test builds still support `GRIZZLY_BACKEND`.
Other firmware targets and an explicit Macaw `:zipgateway` config retain the
legacy graph. A later config mismatch is rejected. Neither an environment
variable nor runtime configuration can override the Macaw choice.

Zwrap also uses the Nerves-selected AArch64 compiler, archiver and staging
sysroot, including the final Rust link. The normal firmware build no longer
requires a separate toolchain path or explicit Cargo target export. Unknown
automatic architectures and conflicting Rust targets fail rather than silently
using host tools. Use the normal `MIX_TARGET=macaw MIX_ENV=prod mix deps.get`
and `mix firmware` workflow with the separate native lock, or the recorded
candidate script. The setup in the earlier Macaw preflight section is historical.

Build-focused revalidation (not a repeat of the unchanged C simulator matrix)
passed at `/tmp/macaw-config-validation.1hOWqy/final-build-validation`, exit 0,
with identical before/after manifests for:

| Repository | Revision |
| --- | --- |
| Grizzly | `2588f0ec7b3377cbe2116eeea2cda62393d0f915` |
| Zwrap | `cfdc8c98e8fe66dde62c2db094e3b85cb5531597` |
| Core | `91621724eb402bdd2cf46d4f20b26a5ebd25e0bd` |
| SmartRent Hub | `ada5e6690100f487430005c65214306416310e03` |

63 wrapper tests, 82 native Grizzly tests, 1,196 legacy tests and 53 doctests
(six excluded), strict Credo, both production profiles and assembled releases
passed. New consumer-build regression compiles both dependency graphs with
intentionally conflicting standalone environment selectors. Macaw's native
configuration/dependency preflight passed without any selector and with the
opposite selector; a copied configuration changed to `:zipgateway` passed
and an invalid selector failed. Other target configuration remained legacy.

The first follow-up native test run exposed an existing scripted API ordering
race: the fixture could expose a management start to the driver before
publishing its active event, allowing retirement to be observed first. The
failing-before fixture test is retained in `fixture-order-failing-before.log`.
`2588f0e` serializes the fixture notifications on the Agent, matching the
real wrapper's single-sender notification ordering. No runtime ownership
rule was weakened; the focused 65-test run and final build validation passed.

The new automatic cross-build path passed with the installed Nerves AArch64
compiler and toolchain sysroot provided through the Nerves environment fields;
`auto-cross-final-helper.json` records the same verified helper hash as the
original explicit build. A conflicting host Rust target was rejected. A
separate compilation using the installed RPi5 Nerves system staging sysroot
also passed static ELF/ABI verification (`real-staging-helper.json`); this
exercises the staging-sysroot plumbing, not Macaw system compatibility.

The revised Macaw candidate script reached dependency retrieval with no
backend, toolchain-root or Cargo-target override. It remains blocked by private
Hex HTTP 401 (`macaw-firmware-preflight`, exit 1). Complete Macaw firmware
assembly and hardware acceptance are still pending. All follow-up evidence
is under `/tmp/macaw-config-validation.1hOWqy`.

## Macaw early dependency discovery repair

A subsequent actual firmware build reported `Compiling 281 files (.ex)` and
rejected the discrepancy between the compiled ZIPGateway source selection and
`:zwrap` application config. The failure was reproduced using the now-fetched
Hub dependencies: converge before `loadconfig`, load the target config, clear
the dependency cache and reopen Grizzly. The cached MixProject module still
held the original `:zipgateway` attribute, even after config became `:zwrap`.

The firmware project now publishes the backend obtained from `config/macaw.exs`
before dependency discovery can occur. Grizzly recomputes its build configuration
when Mix reopens the project, rather than caching an early backend module
attribute. The compiled backend/config consistency guard remains intact. Tests
cover early and cached dependency discovery, including the conflicting standalone
environment selector. No manual selector or runtime backend switching was added.

Evidence: `/tmp/macaw-build-fix.tQuu31`. Actual Hub dependency convergence
before/after config loading now selects `:zwrap` and its dependency. Using a
separate copy of the existing build dependencies and the locally installed
AArch64 Nerves compiler/toolchain sysroot, the actual Grizzly/Zwrap dependency
projects compiled successfully for `MIX_TARGET=macaw` after early convergence:
271 Grizzly files, native backend BEAM, absent ZIPGateway controller BEAM and
verified ABI-5 AArch64 helper. This targeted compile is not full Macaw firmware
assembly; the normal targeted Nerves build remains blocked locally by the missing
`nerves_system_macaw` system artifact.

The final build-focused matrix (`final`, exit 0) passed 82 native tests,
1,196 legacy tests plus 53 doctests (six excluded), formatting, both production
releases, consumer builds and the early/cached Macaw preflight. Before/after
source manifests match. The initial follow-up run failed nine real-helper tests
because the command omitted the Python virtualenv and the fake NCP could not
import `cryptography`; the environment correction is documented in the retained
logs, not treated as an unexplained retry. Strict Credo passed separately.
Grizzly's fix is `148f93c`, firmware's is `a17438e2`; wrapper/core runtime bytes
are unchanged. The firmware's preceding mise update `c76b0c3f` pins Elixir
1.19.5-otp-28 with OTP 28.5.0.9 and a regenerated lockfile. Complete target boot
and physical acceptance remain pending.

## First Macaw boot: Piston readiness compatibility

The user assembled and booted the native firmware on Macaw. The reported
logs show native HubCore startup followed by repeated Flutter gRPC
`UNAVAILABLE: Piston not ready`, even after Piston time synchronization.
This is a real consuming-application compatibility gap, not evidence of a
Flutter transport failure. Piston 2.5.3's `Controller.init/1` queries
`Grizzly.zipgateway_ready?/0`, which remains deliberately false in a native
build. Native initialization precedes Piston subscription, so Piston can
miss the one-time readiness event and never begin device recovery.

Simply replaying that event or aliasing the old readiness function would
also activate the old connected path's empty-network ZIPGateway reset
workaround and Version-v3 SDK query. The fix belongs in Piston. The available
Piston checkout is older (2.4.4) and retrieving the required source remotely
was not possible in this environment. The Hub native profile temporarily pins
2.5.3 and applies the tracked, exact-source readiness overlay at build time:
SmartRent Hub commit `99cfc784c30a2aadfc87c6e4958a95f09c92ace7`.
The helper validates original/patched SHA-256, applies only to the native
fetched dependency, rejects unexpected source edits, and invalidates old
compiled artifacts. The legacy dependency tree is unmodified.

The patched Piston startup observes real `Grizzly.ready?/0`, waits for its
required recovery services, verifies key metadata availability and controller
identity, waits for the completed own-node description and latest NCP
membership, and initiates normal device-service recovery. It does not perform
the legacy automatic reset or fabricate recovery or SDK version facts.
Piston 2.5.3's existing node-1 identity assumption is explicitly guarded;
non-1 controller support and general reconnect/recovery remain open.
The Macaw gRPC readiness gate still requires actual Piston and thermostat
recovery; no bypass or fabricated ready event is used.

Accepted focused evidence: `/tmp/macaw-piston-ready.OTRoTO/final-validation`.
The initial regression against the unpatched actual Piston source reproduced
the missing readiness transition. Five final fixture tests pass (late
subscription/service startup order, outdated membership, incomplete local
interview, unavailable key metadata, wrong controller identity), with exact
patch application/idempotence/invalid-source checks. The copied legacy
configuration leaves original Piston source unchanged. The actual native
Mix dependency check marks prior Piston BEAMs stale.

A separate host integration smoke compiled the patched Piston modules with
zero warnings against the downloaded firmware dependency BEAMs. It started
the actual Piston Controller, Hub, worklist, registries, network healer and
controller device services using the host Grizzly release libraries and the
real native helper connected to a controller-only fake NCP. Only the platform
clock service was simulated (unsynchronized); no real hardware, cloud
management or scheduled healing services were exercised. Native identity
remained unchanged, no automatic reset event was observed, and both
`Piston.Hub.hub_ready?()` and local `DeviceRegistry.ready?(1)` became true.
The smoke recipe, logs, source manifests and exact fetched-source/lock hashes
are retained in the accepted directory; earlier fixture/harness setup failures
remain in its parent. The core/wrapper/Grizzly runtime was unchanged by this
firmware-only repair; this is not a new full matrix or physical acceptance.

The user must rebuild the normal Macaw firmware and verify actual Piston and
virtual thermostat readiness. See the updated firmware `ZWAVE_MACAW_BRINGUP.md`
for boot messages and read-only IEx checks. Do not reset the network, bypass
readiness, or remove a recovery journal to force the UI to start. Move the
readiness changes into the authoritative Piston repository and remove the
temporary overlay when the corresponding release is available.

## Macaw second boot: interrupted read-only maintenance recovery

The user reported successful first boot, then `:directory_recovery_required`
on reboot. On-device read-only inspection identified exactly:

```
/data/zwrap-lab/resource_directory.db.host-maintenance
v1 acquiring read
read-or-rollback
```

The original journal gate treated every interrupted lease like a possibly
committed host write. Here the SQL reader had closed the connection and
recorded the no-write outcome, but the native lease release/marker retirement
had not completed. No actual destructive transition was reported. The
missing PropertyTable file warnings are not the startup failure.

Implemented bounded recovery for the two exact v1 interrupted-read journal
states. Native reads use actual SQLite read-only open flags, not just
`query_only`. A new helper holds a persistent, exclusive OS advisory owner
lock for its database, separately from the physical serial lock. It rechecks
journals after acquiring the lock; conflicting live persistence owners are
refused. The lock file is not itself a journal and must not be unlinked.
The additive ABI-5 initialization setting `recover_read_only: true` (bit 7)
requires the existing current NVM magic/version and prevents recreating the
configuration. After reading actual NCP identity, the native core reopens
the existing resource directory without creating/clearing it, checks identity,
schema, required tables and SQLite `quick_check`. Only then does ordinary
startup continue. Grizzly checks successful initial identity/role readback
and removes the unchanged read marker before publishing readiness.
The strict option is one-shot, not retained for later explicit reset.

Write journals, malformed/unknown read markers, any transition journals,
missing/corrupt/mismatching persistence, and a failed recovery remain
fail-closed. No automatic resumption of an old active lease or destructive
management replay is introduced. This is not broad power-loss or NVM/
provisioning store repair; ordinary native initialization remains responsible
for the other stores and application/radio settings. Existing installations
must not mix old and new helper ownership or share persistence with another
backend. No on-device journal was deleted by the assistant.

Accepted host validation: `/tmp/zwrap-read-recovery.wnNfY2/full-matrix-02`,
exit 0, matching before/after clean source manifests:

| Repository | Revision |
| --- | --- |
| Grizzly | `71411ccd9630f21a204866d8b0219de7e5831e69` |
| Zwrap | `1aa92875b04ca1625a728177f682b4fd5c1911eb` |
| Core | `6ee65afd6e35c6e2cce13aeaac979fa60721d5cf` |

The first matrix rejected the newly assigned initialization mask bit in a
historical unknown-bit fixture. `6ee65af` updates that fixture to the next
unknown bit; strict C settings tests still reject unknown bits. All eleven
strict C checks, legacy serial compile, 55 normal/55 address-sanitized fake
NCP cases (one skip each), two reduced cases, 38 Rust, 63 wrapper, 85 native
Grizzly and 1,196 legacy tests plus 53 doctests (six excluded) passed.
Formatting, Credo, Clippy, both production releases and consumer-configured
builds passed. Scan of 215 logs found no sanitizer finding or unexpected
crash; the deliberate serial assertion remains, as do the 300 known reset SQL
initialization diagnostics in 60 simulator logs. Five further occurrences of
the same diagnostic are in wrapper initialization logging. No SQL recovery
or certification claim is inferred from them.

Actual-helper regressions kill a reader while a directory lease is held,
replace the helper, and recover both acquiring and completed-read markers.
They check unchanged controller identity, node/endpoint cache, full NCP
membership, provisioning identity and key fingerprint (without outputting
keys). A second live helper cannot acquire the same persistence. Strict
startup rejects altered identity/schema, corrupt/missing DB or missing
configuration without creating/clearing those files or deleting the journal.

Piston startup smoke with the actual host Piston/Hub device recovery services
and real native helper passed twice against the same simulator stores. The
inter-boot marker was exactly the one found on Macaw; the second boot logged
`Recovered interrupted read-only native directory maintenance` and
`Inclusions fully recovered`. Evidence: `piston-reboot-smoke/` under the same
validation root. No actual RF or deployed application was used.

A fresh Macaw AArch64 helper cross-build passed target/ABI/loader verification
at `macaw-cross`, SHA-256
`46604a77b60cd1736614d55924455428f7b6cee2ea69d0efafe9f3c7b7faadc9`.
The cross-build preceded the one-line test-only `6ee65af` change; manifest
comparison confirms implementation bytes unchanged. The Hub bringup doc
(`e5eb55ef`) describes the new recovery contract. Rebuild the normal Macaw
firmware retaining the observed journal and native data. Actual repeated
physical reboot acceptance of this fix remains pending.

### Physical reboot follow-up and exclusion diagnostics

The user subsequently confirmed that the hub reboots successfully. This
confirms the reported startup regression is repaired on that hub, not general
power-loss recovery. A physical exclusion attempt was accepted by Piston at
12:26:05, and reported failed about 3.25 seconds later after the device was
placed in exclusion mode. No raw NCP callback evidence was available yet.
The UI wording "Exclusion canceled" does not establish cancellation intent.

At the user's request, development firmware now automatically compiles a
narrow exclusion metadata trace, independent of broad native diagnostics.
Core `f41cdac` records removal modes, serial ACKs, callback IDs/status/length,
decoder rejection, decoded node IDs and NM outcome mapping/retirement.
Zwrap `2ed0d65` forwards complete prefixed lines at info level without enabling
raw log storage. Hub `63f50427` derives the trace choice from the native Macaw
config and publishes it before dependency compilation (which ordinarily uses
`:prod` even in a dev build). No exclusion behavior or ABI changed. Logs are
best-effort and contain no NIF contents, application payloads, DSKs or keys.

Focused evidence: `/tmp/zwrap-exclusion-trace.Dx4VkO`. The final trace-enabled
actual-helper logging test, 64 trace-disabled wrapper tests, four trace-enabled
fake-NCP exclusion cases (cancel, local, classic empty NIF and LR empty NIF),
strict ASan/UBSan serial tests, Clippy and both Macaw profile preflights passed.
Both Macaw AArch64 helper variants passed offline ABI/ELF/loader verification,
and inspection confirmed that the production binary contains no trace prefix.
The initial mistyped simulator test name and incompatible extra manifest atom
were retained in the earlier logs; the final build retains the existing
manifest format. Working-tree and committed source manifests are retained.
This is focused logging validation, not a new complete parity matrix or full
firmware/physical acceptance.

Rebuild in `MIX_ENV=dev` with the ordinary Macaw workflow. The next physical
attempt should supply `RingLogger.grep(~r/\[Zwrap exclusion\]/)` and
`Grizzly.Backends.Zwrap.management_status()`. In particular distinguish an
NCP failure from a rejected removal-progress callback or `DONE` mapped to
failure because no local node ID was recorded. The hardware exclusion cause
remains open pending those observations.

### Confirmed foreign exclusion completion defect and repair

The user's next physical trace established the root cause, rather than a
possible timeout or controller rejection. Operation 1 received matching
Serial API callbacks `READY` (1, len 8), `NODE_FOUND` (2, len 8),
`REMOVING_END_NODE` (3, len 29, two-byte node ID zero, NIF length 21),
and `DONE` (6, len 29) after 4,815 ms. There was no pending cancellation.
The native code then logged `mapping DONE to FAILED: no local node recorded`
and emitted status 7, node zero, cancelled false. The operation retired
normally; Grizzly recorded `outcome: :failed`, `fault: nil`.

M1's cancellation guard incorrectly used a nonzero local node ID as proof
that removal had begun. The real NCP callback sequence demonstrates general
exclusion without a local node ID. Piston already has a successful node-zero
exclusion path and does not call local device cleanup for that result.
Core `926b7f6` separates the operation-scoped removal-progress flag from the
local ID. Matching REMOVING_END_NODE/REMOVING_CONTROLLER followed by DONE
reports success for zero with no RD deletion or mailbox purge. DONE without
removal progress remains failure, including a confirmed stop; a genuine
FAILED remains failure. Explicit stop is refused after removal progress,
including zero, and a success racing earlier stop intent remains success.
Invalid nonzero IDs are not interpreted as successful foreign removal.
No new API, ABI, host scheduler, or Piston patch is needed.

Focused validation `/tmp/zwrap-foreign-exclusion.3FMgiv`:

- `failing-before-unit-03.log` fails the success assertion for the actual
  observed callback shape, using synthetic NIF bytes. Earlier test-harness
  setup failures (missing include and mock zero-length capability read) are
  retained separately. The corrected strict serial ASan/UBSan/leak unit test
  passes, covering zero-ID completion, stale progress, found without removal,
  cancellation, racing stop intent, busy after removal, genuine failure,
  and invalid IDs. Only the deliberate fatal-assertion self-check remains.
- Grizzly regression `1d28652` replays the observed metadata through the real
  helper and public inclusion coordinator, proves exactly one successful
  node-zero report and matching retirement, stable identity, unchanged local
  membership and node record, cleared transition journal and subsequent
  genuine cancellation. An initial test raced delivery against InclusionServer
  status update; the new test explicitly synchronizes with that server turn.
- Six selected real-helper fake-NCP exclusion flows pass normal and address-
  sanitized builds (classic, S2, US/EU LR, empty NIF and cancellation).
- 38 Rust tests, 64 wrapper tests, trace-enabled forwarding regression, 86
  native Grizzly tests, 1,196 legacy tests plus 53 doctests (six excluded),
  strict Credo, Clippy, both production releases and both consumer builds pass.
  The first wrapper trace invocation used old dev BEAMs; the correct test
  environment passes. The initial legacy S2 test raced report delivery
  against persistence despite a 10ms sleep. Test-only `320eae6` replaces that
  sleep with an InclusionServer barrier in both S2 persistence tests; no
  legacy runtime change or assertion relaxation. The legacy suite and builds
  were rerun after this change. Manifests confirm that only that legacy test
  changed after the other gates. These are focused regressions, not a new
  complete host matrix.
- Both Macaw dev/prod AArch64 cross-helpers pass ABI/ELF/loader checks. Dev
  hash `c8b3ef53974e06cfa12ff0e600e415cb9c9433bb87412678724512c80654352f`;
  prod hash `323ddcd8ceb6208604d4a0e1d9dc44e553b03a89dc4e259d73f375f8ded793b8`.
  Dev includes the foreign completion trace; prod does not. Source manifests
  `source-before.json`/`source-after-first-validation.json` and
  `final-source-before.json`/`final-source-after.json` match within each run.

Validated implementation revisions: core `926b7f692e8985627dc298f515a190244a6f42cd`,
Zwrap `2e3f880e838c238a101012bcfc18651ed8962fd4`, Grizzly
`320eae6d82fb3f66c7b1c08b214abcfa006fd4fe` (native tests on parent `1d28652`),
Hub `816a72c32bb8338f5821cd279fa4e0eaa9ef1d57`. Normal dev firmware rebuild
is sufficient. Physical acceptance of the corrected result remains pending.
The device from the reported trace may already be unpaired; do not reset the
controller or expect another exclusion of that device to reproduce the same
successful removal sequence.

### Completed-inclusion power-off failure; mandatory recovery milestone

Exclusion and subsequent sensor inclusion/configuration succeeded physically.
The user powered off the Macaw about one minute after the web interface
showed configuration complete. Next boot failed with
`{:error, :directory_recovery_required}`. On-device inspection found both:

```
resource_directory.db.host-maintenance: v1 acquiring read\nread-or-rollback\n
resource_directory.db.host-transition: v1 inclusion pending\n
```

The user explicitly requires every interrupted state to have a path to a
fully booting hub rather than permanent `Piston not ready`. This is now a
mandatory recovery milestone, `PARITY_RECOVERY_PLAN.md`, not an optional
post-parity diagnostic feature. It distinguishes recoverable automatic
normal readiness from usable, explicitly degraded boot when essential
hardware or persisted security material is unavailable. The entire state
matrix, including recovery interrupted again, and the Hub/Piston availability
refactor remain open. The current repair is R0, not completion of that gate.

Two deterministic Grizzly regressions demonstrate defects in the previous
journal protocol: a reserved directory worker can be overtaken before its
marker exists; a definite wrapper `:maintenance_active` non-submission then
leaves a pending inclusion marker. Both fail before and pass after the fix.
They are possible explanations, not proof of the physical marker's origin.
File sync alone also did not sync directory metadata across power loss.
`ffe7dbd` serializes journaled NM admission against directory reservations,
retains cancelled worker ownership until monitored death, handles known
non-submission, syncs marker file and parent directory on creation and parent
on retirement, and logs management record/rejection/retirement.

Existing markers require more than prevention. Internal additive ABI-5 bit 8
`recover_inclusion: true` is mutually exclusive with interrupted-read bit 7.
The wrapper checks exact inclusion and optional read marker under exclusive
persistence ownership. Native strict startup checks existing config (including
last key slot presence), matching actual identity/schema, SQLite integrity and
required tables. Before normal datastore initialization it compares complete
classic/LR NCP membership (excluding actual classic virtual nodes) against
settled existing directory records with root endpoints. Missing, deleted,
nonmatching or in-progress records fail validation. Settled failed-interview
states are not promoted to healthy devices. Grizzly retires unchanged markers
only after successful initialization and identity/role readback, read marker
first. No old inclusion success is synthesized. Invalid identity/bitmap reads
no longer permit implicit NCP factory reset or empty membership cleanup.
Actual interrupted security exchange, write/reset/exclusion and other markers,
provisioning/NVM corruption repair, durable application metadata, full
reconciliation and independent degraded hub startup are still unqualified.

Focused validation `/tmp/zwrap-journal-durability.IHUvAp`:

- Retained both failing-before journal race/rejection tests. Actual-helper
  regression includes a node, retains a provisioning entry and key fingerprint,
  reboots with the exact two observed markers, preserves membership, identity,
  local node record and provisioning identity, and can subsequently exclude.
  Missing/incomplete/deleted node, missing root endpoint and identity mismatch
  are rejected without clearing the DB or either marker. Truncated config
  with a valid header is also rejected. Early test harness shutdown was caused
  by a test Registry subscription and corrected using explicit unregistration.
- Strict serial unit checks valid classic/LR identity and invalid/short ID
  responses; any automatic set-default request would fail the fixture.
  Eleven strict C gates pass, including reduced mailbox/node-list. Six selected
  normal and six address-sanitized fake NCP flows pass (membership, local/LR
  exclusion, S2/reset). 43 strict/simulator logs audited, no sanitizer finding,
  deliberate `tests/unit/test_serial_tx.c:580` assertion only.
- 38 Rust, 64 wrapper, 89 native Grizzly, 1,196 legacy tests and 53 doctests
  (six excluded) pass. Formatting, Clippy, strict Credo, both assembled host
  releases and consumer builds pass. Initial Credo-only parentheses issue
  fixed by `ced0621`; earlier runtime results apply to unchanged behavior,
  and the seven directory tests and build gates reran afterward.
- Existing controller-only actual Piston smoke ran two successive boots with
  the exact marker pair before the second. Observed `Reconciled pending inclusion
  against existing controller membership`, `Inclusions fully recovered`,
  actual Hub and controller device readiness, both markers gone. This is not
  a physical sensor or full thermostat/UI acceptance; the enrolled-node
  recovery is covered separately by the actual-helper Grizzly regression.
- Macaw AArch64 dev/prod helper cross builds verified ABI/ELF/loader. Dev hash
  `55ca2f2213f334edea6d16ecdffa81d13fcb2625c4c02e801b16527ace22c2ab`;
  prod `4212e95d0da214b8d07dfcf1d1e49495b1cfad8e4d74a58724af79d9561654fc`.
  Before/after source manifests match for each validation interval. Only
  syntax-only Grizzly lint fix differs between those intervals. No full
  firmware build or complete fake-NCP matrix claimed in this follow-up.

Revisions: core `992a21c642385d1e948721592227e9285419b9fe`, Zwrap
`15b8f50dc36b31e4f3e393682781a7cfaea8baae`, Grizzly
`ced06216c135f386bbe02a7ed67522198a19e408`, Hub
`83ca10b2b877f1c113e65c94fd7ae70972e11f62`. User should rebuild normal dev
firmware, preserve both existing journals and data, and verify actual
reconciliation and Piston/device readiness. Physical R0 acceptance remains
pending; comprehensive recovery R1–R5 is a deployment blocker.

### Physical strict-recovery rejection: console diagnostics

The user clarified that IEx is sufficient for every operator recovery path;
no dedicated recovery UI is required (`cb927a5`). On the next physical boot,
startup passed the legacy journal gate but failed with the generic native
`:initialization_verification_failed`. This is not yet evidence of a specific
failed check or permission to weaken the membership guard.

Core `92f3e5f` retains the first nonsecret strict-recovery issue, distinguishing
config, database, inventory, role, incomplete/deleted node and membership
rejections. Zwrap `e9b4286` returns it via the reliable initialization response
as `{:recovery_verification_failed, %{reason: ..., node_id: ..., expected: ...,
actual: ...}}`. Existing non-recovery error reasons are unchanged. Grizzly
`d5ab11f` provides `Grizzly.Backends.Zwrap.Recovery.status("/data/zwrap-lab")`,
which reports the last startup response and bounded file/marker metadata even
after backend startup failure. It never opens raw stores or the radio and
is not yet the independent audit/repair facade. No recovery eligibility rule
was intentionally relaxed. An actual on-device rejection reason is required
before the next reconciliation repair.

Focused evidence `/tmp/zwrap-recovery-diagnostics.aViAYw`: 90 native Grizzly,
64 wrapper and 38 Rust tests, strict serial/init-settings C checks, Clippy,
Credo (test alias follow-up) and Macaw dev AArch64 helper verification pass.
The actual-helper mismatch tests assert the specific reason for missing,
incomplete/deleted and missing-root rows, mismatched identity and truncated
configuration; failed ordinary startup retains a console-readable reason.
The successful marker-pair reconciliation still passes. This is a diagnostic
slice, not new complete parity/recovery acceptance. The observed physical
failure remains open pending the additional evidence.

### Missing persisted root endpoint after physical inclusion

The next Macaw diagnostic confirmed `:root_endpoint`, node 6, with both
existing journals, 40,960-byte directory, 197-byte config and 15-byte
provisioning store. The earlier settled-membership gate rejected this missing
cache row. The native directory writer also has a concrete torn-write window:
it deletes the node and endpoints and inserts their replacements in separate
autocommit statements, with several callers pre-deleting the old rows. A
power cut after inserting the node but before the root insert can create the
reported shape. The exact physical timing of that write is not known.

Core `a2d4ee5` makes node/endpoint replacement and deletion single SQLite
savepoint transactions with checked SQL outcomes and FULL synchronous mode;
callers no longer pre-delete before rewriting. Failure rolls back and faults
the helper instead of reporting completed persistence. Strict reconciliation
now verifies the complete live inventory and all existing settled node rows
before repairing missing roots in a transaction. It creates empty incomplete
root records, marks interview incomplete, clears stale just-added probe
intent (no replay of inclusion settings), preserves node ID, DSK, security,
mode, WUI and other existing metadata. Listening nodes re-probe normally;
mailbox nodes use their actual native awake session for at most one incomplete
root interview attempt per wake. RD retains the sole interview engine and
native mailbox retains scheduling ownership. Import orders endpoints by ID
and reuses existing endpoints on rediscovery. Empty SQLite blobs are handled
without null-pointer memcpy; failed reads/allocations do not masquerade as
absent nodes. No new RF membership, security or capability facts are invented.
`6999e25` forwards the bounded root-repair log without broad traffic logging.

Focused evidence `/tmp/zwrap-root-recovery.NMjxWC`:

- `failing-before.log` reproduces the exact root-endpoint startup failure with
  the prior helper and an enrolled simulated sleeping node. The new
  actual-helper regression restores the node, same identity, key fingerprint,
  DSK metadata and 600-second wake interval, reports incomplete cached info,
  reboots again before a wake (reinserted exact marker pair), then completes a
  genuine RD interview after actual simulated root WUN. Listener recovery also
  completes; a membership mismatch with another missing root still leaves
  the original DB/markers unchanged. Initial fixture setup blocked its own
  controller interview; unblocking it established the expected settled local
  record before constructing the interrupted-state test.
- New strict C `test-host-directory-persistence`, added to validation matrix,
  injects an endpoint insertion failure and a real child-process exit between
  inserts on a file-backed SQLite DB: previous complete rows survive. A
  triggered root repair failure rolls back; repeated repair is idempotent and
  preserves security/DSK/mode/WUI. Reading the blank root initially exposed
  UBSan null-source zero-length memcpy; corrected and retained the failure
  evidence, strict test then passes. This is process-crash simulation, not
  physical storage power-cut certification.
- All twelve strict C gates, including reduced mailbox/node-list, pass. The
  first multi-gate invocation reached its wall-time budget after ten gates;
  the unchanged-source reduced build checks completed separately. Six
  selected normal and six address-sanitized fake NCP flows pass (classic,
  LR, SmartStart, S2 and reset). Audit of 44 strict/simulator logs found no
  sanitizer findings; deliberate assertion self-checks at
  `tests/unit/test_directory_persistence.c:35` and `test_serial_tx.c:580`.
- 91 native Grizzly, 64 wrapper, 38 Rust, 1,196 legacy plus 53 doctests
  (six excluded), strict Credo/Clippy, both production releases and consumer
  builds pass. Macaw dev/prod AArch64 helpers pass ABI/ELF/loader validation:
  dev `558966298c29df00e97f1efca0f4a74011008ae0a4ed3cb2fd79a29cc4c64551`,
  prod `b5daca12c0d950dedf857f04a00a674ac80b978cf37ec1e3e305bb832393c15e`.
  Before/after four-source manifests match. These are focused regressions,
  not a new full fake-NCP matrix or physical acceptance.

Validated revisions: core `a2d4ee541ef2c3a1f2afbcebf8092681e97ff2ca`,
Zwrap `6999e25922ab8d4bbdf97b971aead55951887681`, Grizzly
`9897a4c69e3f422972841c18c523705414583c1a`, Hub
`b65e936e38a02ce69f6df0fbf66efb6e4f4ae3f2`. Rebuild with the existing data
and journals, expect root repair and reconciliation logs, wake the actual
sensor if needed and observe Piston readiness. Physical sensor recovery and
general IEx audit/repair/resume remain open.

### Physical root recovery and Piston local-device startup follow-up

Macaw subsequently reported `Recovery.status` with `last_startup: :ready`,
`backend_running?: true`, and both journals absent. Node 6's actual cached
report was `:ok` after wake, including its secure Manufacturer Specific and
Wake Up command classes. Native membership/directory recovery is physically
confirmed for this case. Piston initially built the sensor's description from
the incomplete placeholder (incorrect unsupported-CC warnings). After wake,
node 6 was individually ready but Hub readiness was still false. Controller
inventory was `[1, 6, {:virtual, 1}, {:virtual, 2}]`, ready IDs `[1, 6]`.
The two registered local devices, not missing RF membership, blocked that
readiness gate. The existing Hub recovery loop deliberately skipped virtual
IDs, assuming registration notification always initialized their services.
The exact physical ordering/loss of that notification was not captured.

An IEx recovery invocation of `Piston.Hub.new_device_included/2` using actual
registered local reports (not a fabricated ready event) was accepted for
both missing services. User subsequently confirmed both DeviceRegistry ready
checks and HVAC thermostat ID `{:virtual, 1}`. Later logs showed actual
thermostat/occupancy GET values after an initial request backlog and timeouts.
Full physical Hub/gRPC readiness after that invocation has not yet been
reported. See Macaw bringup guide for the older-firmware console procedure.

- Core `ebf0201` reports `interviewComplete` from the same RD owner turn as
  the cached description, using a completed probe, valid root and settled
  state, not simply an RF-health status. A previously interviewed failing
  node can remain describable with `:not_responding`. Non-inclusion incomplete
  interviews retry at a real wake even after a failed attempt stored a partial
  NIF; no host RF scheduler or inclusion replay. `04a54fb` copies the boolean
  into wrapper events. `882836d` preserves it in Grizzly reports; only `:ok`
  plus complete data updates application storage. Native virtual registration
  rolls back the registry entry if its application handler raises, so the
  caller's normal retry can succeed.
- Hub `e9bbe9ac` adds an exact upgrade to the existing native-only Piston
  overlay. Both pristine and readiness-only dependency revisions upgrade
  through verified intermediate/result hashes. Hub recovery reads registered
  virtual descriptions instead of skipping them, and preserves local device
  metadata. Physical recovery waits for complete native descriptions; it
  observes the cache with one tagged five-second retry per pending node and
  does not initiate an RF interview. Existing service completion handling
  retains genuine readiness, includes endpoint IDs and deduplicates them;
  late virtual completion is tracked in Controller inventory. The normal
  HVAC and Piston readiness checks remain intact.

Focused validation `/tmp/zwrap-piston-devices.HnCW1v`:

- Actual host Piston services with two pre-registered local test devices and
  a live helper/controller-only simulator: readiness-only overlay failed the
  full Hub-ready assertion (`smoke-prior-02`); final overlay recovered both,
  reached genuine Hub/DeviceRegistry readiness, and recovered a third device
  via the ordinary late registration handler (`smoke-final`). No RF reset or
  controller identity change. Host test uses simulated local-device behavior
  and clock, not physical HVAC. Earlier smoke fixture incorrectly assumed
  registry iteration order; corrected to compare actual sorted membership.
  Checked-in `scripts/test_native_piston_device_recovery.exs` is the smoke
  input; runner/compiled module evidence retained in artifact directory.
- Six isolated controller/overlay tests pass from each of the three supported
  source revisions; unknown edits rejected and cached compilation invalidated.
- Native suite 92 tests, wrapper 64, Rust 38, strict Clippy/Credo, legacy 1,196
  plus 53 doctests (six excluded), strict C TX/mailbox/directory-persistence
  gates pass. Sleeping-node actual-helper case includes a partial nonblank
  cache after a second interruption, current-helper successful interview on
  wake, and a reboot with a simulated settled failing member whose complete
  command-class description survives. An intermediate regression matched an
  unqualified probe event across helper replacement and observed incomplete
  status too early; completion assertion now pins the actual helper PID.
  Focused and full native tests pass with this stronger correlation. Initial
  final validation exhausted tmpfs (compiler/filesystem failures); retained
  logs and relocated earlier evidence directories to workspace filesystem
  with original paths preserved via symlinks. Subsequent build/test runs pass.
- Macaw dev AArch64 helper verified ABI 5, ELF 183/class 2, and loader,
  SHA-256 `9d714096aae1ef8b5f849bf501c02c48f38c91649bb25174459c9e734457e199`.
  Native/core/helper sources remain unchanged after this cross build; later
  Grizzly storage guard and test assertions were validated in the final
  native/legacy suites. No firmware assembly or new full matrix claim.

Validated core `ebf02018ec6663ee78dd0ff8d56568e6ab37e2cd`, wrapper
`04a54fb5b38cc4888c49d31bc72a5ad1aa86411e`, Grizzly
`882836dd69d1b157c8901d42b8faf7242bb89fd6`, Hub
`e9bbe9ac03f649467f6de8e17f658526623c3f43`. Rebuild normal Macaw dev firmware
with existing lab stores. Verify automatic recovery of all four real/local
nodes, complete sensor description and communication, actual Piston and
Macaw gRPC readiness. General independent IEx audit/repair/resume and the
remaining R1–R5 deployment gate are still open.

### Physical lock descriptor granted-key metadata gap

Macaw node 8 communicated successfully (including genuine Supervision success
and later reports). Configuration requests returned genuine Supervision
`:fail`, not radio timeouts; no configuration values, grant/receive rules or
Supervision handling were changed. All three manufacturer sources (existing
RD, direct Manufacturer Specific RF report and Piston store) agreed:
manufacturer 912, product type 4104, product 4433. Native interview was
complete and FLiRS, not failing; the actual 29-byte class list fit within the
old inclusion CC bound. Configuration and Door Lock appeared in secure
supported classes. The actual cached granted-key mask was 132 (`0x84`),
while Piston's `:granted_keys` lookup was `:not_found` and its descriptor
reported `network_key: :unknown`, despite `security: :secure`. The fetched
Piston model definitions do not have a matching product-specific entry; the
external model catalogue and exact product configuration requirements have
not been verified. Correct descriptor propagation is necessary but not proof
of model recognition or configuration success.

Core `9195a47` copies the actual key/KEX report trailer after the declared
node-info length (including classic and LR forms), with complete trailer
bounds, independent of the legacy 35-byte command class copy. The existing
callback struct tail fields preserve key metadata presence, mask and KEX
code, rather than copying requested/approved grants or DSK bytes. `0d9fc2c`
forwards optional mask/code via Rust events, nil when absent. `bfac1fa`
decodes valid actual masks to the public Grizzly node-add status grant list
and known KEX result, preserving unknown raw KEX code. Actual accepted
public S2 inclusion stores the reported grant list. The old inclusion class
copy cap remains a separate item, not implicated by the observed lock list.
Hub `47619152` adds an exact third overlay stage. During normal recovery of
complete native node descriptions it reconciles missing/different Piston
granted-key metadata from the actual mask, skips virtual devices, rejects
unavailable/invalid masks without fabricating grants, and avoids duplicate
writes for identical metadata. It does not change the network's security
state or require re-inclusion/manual store edits. Previously cached
application descriptors for sleeping devices may need separate refresh work;
FLiRS descriptions are obtained live by Piston.

Focused evidence `/tmp/zwrap-granted-keys.T1gKPA`:

- Strict `test-node-add-reports` passes for classic/LR trailers, a complete
  mask 132 after more than 35 declared CC bytes, zero grants with nonzero KEX
  code, and incomplete trailer absence. No sanitizer findings. Actual helper
  autonomous classic/LR completion tests verify masks 4/2. New explicit
  simulated S2 lifecycle verifies the public grant list, KEX result,
  inclusion storage and subsequent cached mask. Scripted example reproduces
  the observed 132 metadata handoff.
- Piston overlay integrity/idempotence/compilation tests pass for all four
  exact supported file pairs. Actual host startup smoke with prior overlay
  reaches device readiness but fails the missing-grants assertion
  (`piston-prior-02`); final overlay observes the real local controller
  cache and restores the missing metadata, with actual Piston/virtual
  readiness unchanged (`piston-final`). This specific smoke validates the
  recovery mechanism on the local controller, not a physical enrolled lock.
  Earlier smoke command had an incorrect source path; retained separately.
- 93 native, 64 wrapper, 38 Rust, 1,196 legacy plus 53 doctests (six excluded),
  strict Clippy and Credo pass. Macaw dev helper ABI/ELF/loader verified,
  SHA-256 `0185fe9c1c38dc37f0e1abf285bd3de6330a8c0cb725ddae84543c222cc46fde`.
  Validated and committed source manifests retained. Focused slice, no full
  matrix, complete firmware or physical lock acceptance claim.

Validated source core `9195a47317d703d74d7ea9cbb8055f61a761750b`, wrapper
`0d9fc2ccd5891b969c6d0165959fa623c06ad9dd`, Grizzly
`bfac1fa1a3b65251456d90bb3e0f1a2566dedb14`, Hub
`47619152da68c3f1e7acf8cc739fe8e9dd4ef209`. Rebuild normal Macaw firmware
with existing data, verify node 8's Piston key names and `network_key`
are now accurate, then check actual model recognition. Independently audit
model-specific configuration against authoritative product information if
Supervision failures remain; never override the device's failure result.

### Failed-security member blocking recovery and rejected removal

Macaw subsequently confirmed node 8's granted-key metadata repaired on
hardware (`[:s0, :s2_access_control]`, descriptor `:s2_access_control`). A
later boot had no journals, Grizzly ready, actual inventory
`[1, 6, 8, 9, {:virtual, 1}, {:virtual, 2}]`, and all except node 9 ready in
Piston. Node 9's native report had `:not_responding`, incomplete interview,
empty CCs and mask zero. Directory observation established `:flirs`,
`:probe_fail`, `:probe_started`, just-added flag retained, **known_bad true**,
no granted keys. This is native evidence of failed security, not an ordinary
interview backlog or authorization to treat the node as unsecured. User
identified it as the lock and requested removal of nodes 8 and 9. Three
normal exclusions showed READY followed by the 60s confirmed stop path,
without NODE_FOUND/removal progress. Targeted Piston failed-node removal of
9 returned `{:error, :failed}` and actual membership still included 9.
The underlying controller rejection code was not captured on that firmware.
No force removal or persistence deletion was performed/recommended.

Core `aa88e80` exposes persisted known-bad evidence independently of cached
interview completion. A known-bad member is never described as having a
usable complete interview. Ordinary application submissions, queued
pre-dispatch work and contextual sends are denied/retired for that member;
normal reboot/reinterview/forced node-info refresh does not replay its failed
security operation. Transport-owned work retains its existing retirement
semantics. Normal management exclusion and controller-confirmed failed-node
removal remain available, not bypassed. Dev exclusion tracing now includes
failed-remove admission raw result and terminal raw status (terminal can be
mapped from immediate rejection); no security material. Wrapper `099b9b1`
propagates `security_failed?`, Grizzly `67cadf9` checks it independently of
interview status. Hub `70e59498` adds an exact overlay stage that restores
Piston's existing failed-inclusion service for such members (real service,
empty capabilities, explicit `:security_failed`, stale app grant metadata
invalidated, actual membership/security unchanged). Piston's existing Hub
new-device cleanup also erased the InclusionHandler's newly written terminal
status; the overlay preserves that status across cleanup, and does not
populate normal capabilities for a failed inclusion. Controller re-evaluates
aggregate readiness after genuine inclusion/recovery and confirmed removal
of members, so removal of the last unresolved member need not require reboot.
This allows other actual services to operate while retaining an explicit
unusable failed member, not claiming the lock has recovered or been removed.

Focused evidence `/tmp/zwrap-failed-security.pcTIsQ`:

- Actual-helper regression extends the observed sleeping/root-repair fixture
  with an offline-constructed known-bad FLiRS record (probe-fail, started,
  retained just-added, no CCs/keys). Cached and forced info both report actual
  failure; membership preserved and ordinary GET rejected. Strict mailbox
  regression checks bad-node submission denial and pre-dispatch cancellation
  of already accepted queued work; strict bounds and serial tests pass.
  Earlier version used cache accessor that logged missing nodes repeatedly;
  final guard uses quiet RD observation. No sanitizer findings.
- Actual host Piston smoke with an offline-constructed known-bad member in a
  live simulator reproduces permanent pending recovery on the prior overlay
  (`piston-prior`); final `piston-guard-final` establishes normal Hub and
  actual virtual-device readiness while preserving the failed member, its
  explicit failed status and no normal capabilities. Ordinary GET rejected,
  live membership retained; test also exercises new-device cleanup status
  preservation using the simulator's report. Normal controller/virtual smoke
  passes (`piston-guard-normal`). No physical lock operation or factory reset.
  Seven isolated tests from each of five supported overlay source pairs pass,
  including aggregate readiness after actual removal events.
- Final native suite 93, wrapper 64, Rust 38, strict Clippy, strict C mailbox,
  bounds and serial checks pass. Legacy 1,196 tests + 53 doctests (six
  excluded) and Credo passed before final additional native-only guard/test
  refinements. Initial combined gate exceeded wall-time after native suite;
  legacy completed separately, interrupted overlay/smoke calls rerun.
- Macaw dev AArch64 helper verified ABI/ELF/loader, failed-remove trace
  present, SHA-256 `913a80248d987df9291cab51b0220f6eacf7d8b7029796e823aa33e809824f83`.
  Validated and committed source manifests retained. Focused regressions,
  not complete firmware assembly or full recovery deployment acceptance.

Validated core `aa88e80227a1e2e7a0b113df9ab19912580bc51a`, wrapper
`099b9b151d6408f825577002f4b4b1f28e981880`, Grizzly
`67cadf946a57e86189dbc8eaca80e928d8847a00`, Hub
`70e59498a7da4b9c80db47393460da7ddf94c827`. Rebuild normally, retain actual
membership and stores, observe failed-security service and normal Hub/gRPC
readiness. If an authorized failed-remove attempt is needed for an unavailable
node, collect the new trace and actual membership. Controller rejection still
requires physical/network reconciliation; independent IEx recovery audit and
comprehensive R1–R5 remain open.

### R1 increment: independent offline persistence audit

Continued the mandatory recovery work rather than attempting a new removal
without physical controller evidence. There is no new hardware result for
node 9; the previous failed-security recovery slice remains host-validated.
Added `Grizzly.Backends.Zwrap.Recovery.audit(data_dir)` for the failure case
where ordinary backend/Directory supervision is stopped or failed. The
facade refuses live supervision, including a faulted helper with a possibly
live host SQL worker. The separate wrapper session independently takes the
same canonical native owner lock. It has no serial port argument and never
initializes or polls the normal core. Audit consumes the session's sole
initialization opportunity; other controller commands cannot run there.
The only possible new file is the ordinary durable lock inode; no store or
journal is created, migrated, cleared, repaired or retired. Snapshot
ownership ends at completion; this is not a lasting recovery reservation.

Core `5307929` adds typed configuration format and private read-only SQLite
audit entry points independent of global datastore initialization. Magic,
version and minimum configuration length are checked without reading key
slots into the result or invoking normal NVM init. The DB audit checks a
regular rollback-mode file, rejects any rollback journal/WAL/shared-memory
sidecar before SQLite open, uses READONLY/query_only/trusted_schema OFF,
in-memory temporaries, transaction and a 20-million VM-instruction budget.
Quick-check, the expected tables/columns and current network schema/identity
are checked; invalid IDs/duplicate records/duplicate or orphan roots fail
without returning partial data. Stored identity and sorted cache record flags
are not live controller membership. Deleted, unsettled native state, missing
root and known-bad security facts are independent; settled probe-fail does
not mean a complete interview. Wrapper `7329b90` shares normal ownership,
bounds regular file reads, classifies recognized markers without echoing
unknown bytes, checks provisioning header only (nonempty records explicitly
unverified), copies 4,000 fixed record flags and decodes them into lists.
12-second port deadline plus caller margin, 2-second lock wait, fixed file
size/work limits. The existing reader EOF process retirement path also covers
a blocked audit. Grizzly `31c0f16` exposes the independent IEx operation;
Hub `132bc210` documents console use. No change to RF membership, security
state, ordinary application lifecycle or backend selection.

Evidence `/tmp/zwrap-offline-audit.FVIiuA` (retained at
`/workspace/smrt/zwrap-validation-evidence/zwrap-offline-audit.FVIiuA`):

- Actual-helper integration calls audit after a failed normal Grizzly startup
  with both recovery markers and mismatched persisted controller identity.
  Reports actual stored ID/records, intact marker pair, format/header facts;
  before/after file fingerprints identical. Detects truncated configuration,
  unresolved rollback sidecar, missing root and known-bad records; unchanged
  original strict startup path then reconciles and completes normal lifecycle.
  Also refuses live facade and a live standalone OS owner. Final focused
  two integration cases pass after adding the facade guard/known-bad audit
  assertion. No new real RF operations from the offline audit itself.
- Standalone `elixir -pa` smoke with neither Grizzly nor Zwrap application
  started returns actual missing-store results (`standalone.log`). Wrapper
  tests cover missing files/parent, corrupt stores/unknown markers, oversized
  marker and symlink rejection, WAL mode/sidecar preservation, and mutual
  exclusion of audit and mutable init in one session. Twelve focused port/
  audit tests pass. Strict C persistence regression covers missing root,
  separate deleted/known-bad/unsettled flags, duplicate root, schema failure,
  refusal of live DB and missing-file noncreation.
- Native 93, wrapper 69, Rust 38, legacy 1,196 + 53 doctests (six excluded),
  strict Clippy/Credo, C persistence/init-settings/serial sanitizer tests
  pass. Earlier Rust compile/API-coverage guard failures retained; fixed
  shared-lock test call sites and included the separate audit module in the
  existing public-core-header drift guard. No unexpected sanitizer finding
  in the selected strict harnesses. Final guard additions covered by focused
  tests and native Credo; this is not a fresh complete parity matrix.
- Macaw AArch64 helper ABI 5, ELF 183/class 2, loader
  `/lib/ld-linux-aarch64.so.1`, SHA-256
  `60e03f987c258f9afb92257aaa611b38c3ba2affd63d96bfcec789dbb0b0e538`;
  cross-helper verification, not assembled firmware or physical acceptance.
  Validated/committed manifests retained in the evidence directory.

Validated core `530792959b57fd082f7d8da9677b847b6ca24683`, wrapper
`7329b901dee3d444d177257b1e50dac794e40322`, Grizzly
`31c0f165f1d5b18cfc94432dc9f8f445347970a4`, Hub
`132bc2104bf77acf82304b5de593d71acdcc51bf`. Next R1 step is a genuine
independent live identity/role/classic+LR membership observation without
normal mutable startup, then full provisioning/key availability/application
and backup provenance, evidence-backed plans and bounded console repair/
resumption. Current `radio: :not_inspected` is deliberately explicit.
Stable console boot despite application failure/watchdog and R2–R5 remain
mandatory and unaccepted; do not use a successful audit to authorize journal
deletion, reset, or arbitrary changes to security/membership.
