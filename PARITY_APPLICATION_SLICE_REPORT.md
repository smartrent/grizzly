# Controller application capability implementation report

Scope: `PARITY_APPLICATION_SLICE_PLAN.md`, a bounded C15/C17/P13 follow-on.
Starting companion heads on `zwrap-experimental`: Grizzly `84217a6`, wrapper
`70fc643`, core `6f4a3ec`. Before starting this slice, seven focused commits
checkpointed the preceding reliability work, with identical file hashes before
and after committing. This slice remains uncommitted.

## Actual native NIF publication and inspection

The previously selected native runtime constructed `MyNIF` and `SecureClasses`
in memory; normal startup did not call the Serial API NIF publication function.
The Serial API init callback was null, and the directory's own-node record used
inherited IP lists containing ZIP classes instead of the PAN lists. The native
Version responder guessed versions from a fixed map while the public Grizzly
`:gateway` shortcut returned legacy extra-class versions.

- `ApplicationInitNIF` now publishes its normal PAN NIF using a checked
  Serial API node-information setter. Both Serial API translation units share
  this bounded contract: valid input, available command, complete frame within
  the actual native buffer and serial ACK. Startup fails if publication fails.
  ACK is serial acceptance, not physical on-air readback or certification.
- The new control operation 15 (`:application_info`) returns a copied,
  versioned, bounded snapshot: effective scheme, generic/specific classes,
  NCP version facts, configured manufacturer/product identity, counted public
  and secure CC lists. It does not read SQLite, expose keys or return borrowed
  memory. Unpublished/invalidated snapshots fail rather than invent a NIF.
- The own-node cached endpoint now uses PAN public/secure lists, not the old
  IP/ZIP inventory. Legacy pre-inclusion/serial restart paths invalidate the
  snapshot; full unexpected-reset/learn reconfiguration remains open.
- Raw SAPI cannot overwrite the owned application NIF via command 0x03 (either
  raw mode). This is narrow ownership enforcement, not a complete raw-SAPI audit.

## Fixed host application profile and local/RF query parity

Grizzly selects the opt-in `:grizzly_v1` profile at helper initialization. Standalone
core/wrapper initialization does not select it. The existing initialization
present-mask bit 6 and control operation extension carry it without changing
ABI-3 struct layout, callback variants or persistence format. Older cores reject
this unsupported init bit; there is no runtime fallback.

The fixed profile advertises Version v1 when actual NCP library/protocol/firmware
facts exist, and Manufacturer Specific v1 only when all three identity settings
are explicit. S2 networks place them in the existing highest-scheme supported
list; a nonsecure network uses the public list. S0-only profile support is not
claimed in this slice. Version facts come from the actual NCP startup response
and firmware target-0 application version, not the Grizzly package version.

`Capabilities` reads the live snapshot through the isolated helper. The native
RF Version and Manufacturer Specific handlers and privileged `:gateway` queries
share it. Version CC Get reports zero for unadvertised/unknown class codes;
unknown raw codes do not need a registered decoder. Known requests still pass
through request/session correlation and the normal authorized receiver. Native
GET replies retain endpoint/security context, and group replies remain suppressed.
`Grizzly.send_command(:gateway, :application_node_info_get)` returns the semantic
public/secure CC groups. The legacy Version shortcut remains unchanged in the
ZIPGateway profile. No arbitrary local command is redirected to a RF node.

Source evidence: the selected core's Serial API/NIF functions and Silicon Labs'
public `src/CC_Version.c` establish the library/protocol and NCP firmware-target-0
mapping: https://github.com/SiliconLabs/zipgateway/blob/master/src/CC_Version.c .
The official specification PDF was not independently verified; this is bounded
reference-implementation consistency, not a normative audit. Z-Wave Plus, higher
Version revisions, unimplemented association versions and asynchronous Supervision
features remain unadvertised. No fabricated role/icon/software version is used.

## Existing association handlers

- Return actual configured group capacity and a coherent store snapshot from
  the existing Elixir association server. Classic reports project root-node
  destinations; Multi Channel reports carry explicit endpoint pairs. Reports
  are split into bounded fragments with correct remaining count, at most 64
  destinations each, within the 160-byte native application payload bound.
- Reject invalid classic IDs, unsupported endpoint bit addressing and truncated
  mutation framing before mutation. Do not silently narrow LR identities. Native
  Set uses a capacity-checked all-or-nothing update, rather than the legacy
  truncate-and-return-error behavior. This is not a new durable file-journal
  guarantee. Existing legacy behavior is not modified.
- Do not advertise a device-reset notification in AGI command-list reports
  while the actual outbound lifeline workflow is absent. Association class
  advertisement/full lifeline and unsupported-group semantics remain open.
- Existing synchronous Supervision results remain explicit. No artificial
  Working status or delayed success is introduced for a synchronous mutation.

## Discovered simulator defect and retained failed checks

Actual helper/fake-NCP capability testing exposed another test-device dispatch
bug. After the native host correctly returned Manufacturer Specific Report,
its fake S2 peer treated command byte 5 as a KEX Report without checking the CC.
The retained trace showed a spurious key request followed by an unrelated nonce/
KEX exchange; the subsequent Version CC Get was never delivered. This is a
simulator implementation defect, not evidence of a production security flaw.
Only actual Security 2 plaintext commands now enter those fixture branches.
A nonce response without an outstanding inclusion wait no longer invents a KEX
response. Two deterministic regressions failed before and passed after that
repair. Native security/duplicate acceptance was not changed.

Other retained development failures: reversed tuple order in a new association
regression, raw SAPI test using an empty NIF setter (previously a simulator
placeholder, now explicitly rejected), expected NIF option-mask test typo,
misplaced global idle wait after SmartStart completion (middleware guard remains
live; application queries do not require a maintenance window), and a strict
serial assertion detecting the actual 180-byte buffer limit. The final checked
publication uses the smaller of wire and actual buffer capacity; test exercises
its exact end. No timeout increases were used to hide those failures.

The actual-helper test with controller 7 compares simulator Serial API NIF
publication against the snapshot, checks configured identity and real Version
v1 bytes locally, then completes simulated classic S2 inclusion and checks
secure Version/Manufacturer/Version CC GET replies and genuine TX callbacks.
The test-only traces retained for failures are synthetic local fixture evidence.
Wrapper tests cover standalone profile absence, full/partial identity settings,
reset persistence of the selected profile, and raw NIF ownership. Deterministic
Grizzly tests cover unknown CC version zero, endpoint preservation, security
placement, malformed snapshot rejection, report fragmentation, invalid/over-
capacity mutations and no false lifeline command claims.

## Validation

Focused wrapper: 61 tests, zero failures. Native Grizzly preflight: 100 tests,
zero failures. Strict serial harness and strict Credo passed after correction.
The first full matrix passed native normal/address-only-ASan integration (46
tests each, one reduced-node skip), strict C harnesses, Rust/Clippy, wrapper
61 tests and legacy 1,192 tests + 53 doctests. It stopped at the formatting gate:
the native-profile formatter had left one multiline test helper layout that the
legacy-profile formatter rejected. Both profile formatting checks now pass.
The failed run remains retained under `full-matrix-01`. The final unchanged-source
full matrix and post-run evidence audit are pending.

Artifact root: `/tmp/zwrap-application-validation.zuFgST`. Source checkpoint,
crypto/toolchain setup, development failures and matrix evidence are retained
there. The prior reliability report and failure histories remain historical;
new successful runs do not retrospectively attribute unavailable older logs.

## Still open

C15/C17/P13 remain partial. Complete Z-Wave Plus role/identity, Version v2/v3,
S0-only/learn/reset capability lifecycle, advertised association/lifeline behavior,
and Supervision Working/status-updates/timing for genuinely asynchronous handlers.
Broader controller roles, directory/inventory, provisioning/inclusion, OTA/OTW,
operation identity and recovery remain open. Full-stack UBSan, physical RF,
certification, ARM/Nerves and deployment acceptance are separate gates. Retain
ZIPGateway; there is no runtime fallback, native CRUD or cross-store migration.
