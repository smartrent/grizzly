# Controller application capability slice

Scope: C15/C17/P13 bounded follow-on, based on committed reliability checkpoint
(Grizzly `84217a6`, wrapper `70fc643`, core `6f4a3ec`). The reliability source
bytes were preserved in seven focused commits. Old validation manifests are
historical, not rerun on these new HEADs.

## Contracts

- Publish the built native PAN NIF via the existing Serial API node-information
  command at normal initialization/reset; distinguish serial acceptance from
  physical on-air proof. Expose a bounded owner-thread snapshot of the published
  public/secure CC lists and actual controller version/identity facts. Do not
  use the inherited IP NIF as the actual RF NIF.
- Add an explicit, fixed pre-init host profile, selected by Grizzly and absent
  for standalone wrapper/core consumers. Advertise only implemented Version v1
  (when real version facts exist) and Manufacturer Specific v1 (when all identity
  settings are explicit). Use existing initialization present-mask and control
  extension points, no mutable runtime backend or arbitrary CC list injection.
  Preserve security placement; do not broaden native security acceptance.
- Use the same live snapshot for RF Version/identity answers and privileged
  local queries. No hard-coded legacy Version answers in native mode, no fake
  firmware/role/identity values. Preserve actual endpoint and reply context.
- Correct local association report capacity and classic-vs-endpoint projection;
  do not silently narrow LR IDs or bit-addressed endpoints. Preserve shared
  legacy behavior, and leave incomplete association/NIF/version/role contracts
  unadvertised. Do not claim a reset-notification lifeline that is not implemented.
- Existing synchronous Supervision outcomes remain truthful; no invented Working
  or completion updates for synchronous handlers. Full long-running operation
  support, Z-Wave Plus role/identity, association advertisement and on-air
  certification are follow-on work.

## Evidence and validation

Use the current core and public Silicon Labs `src/CC_Version.c` implementation
for NCP library/protocol/firmware target-0 facts. Official command-class PDF
retrieval has been unavailable in earlier slices; do not label implementation
consistency a normative audit. Capture baseline failures and actual Serial API
payloads in fake-NCP integration. Add strict wrapper/core and Grizzly tests for
profile isolation, snapshot bounds, real GET/reply data, no unsupported claims,
local/RF parity and association behavior. Run the unchanged-source host matrix
with retained artifacts; report failures and remaining gates explicitly.

No ZIPGateway retirement, runtime fallback, store migration or hardware claim.
