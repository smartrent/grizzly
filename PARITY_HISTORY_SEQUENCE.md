# Reviewable upstream-based parity commit sequence

This replaces the intermediate local checkpoint sequence without changing the accepted implementation. The core branch starts directly from the actual `origin/SRDC-6988-EU_LR` revision `d08e72187629b7fc1c640e6fc00078ae79438d2f`. The companion repositories have independent Git ancestry and retain their own published `origin/zwrap-experimental` bases. No upstream commit was rewritten.

The accepted host matrix is recorded in `PARITY_NATIVE_MAILBOX_MIGRATION_REPORT.md`. The tested implementation bytes are unchanged; the final documentation commit adds only this sequence record. Prior reports cite validation-time commit IDs and remain historical. Do not reinterpret them as a fresh run at the reorganized HEADs.

## Sequence

### zipato-zwave-core

- Base: `d08e72187629b7fc1c640e6fc00078ae79438d2f`
- Previous tip: `20dd5d1a37db17fec57fc211d11f681430fd98e6`
- Local backup: `backup/zwrap-experimental-before-history-polish-20261203-130602`
- Final implementation tip: `f2019c50fc8ee8b215f8e54479f0113aca4a592f`

| Commit | Responsibility |
|---|---|
| `eaf6975` | security: make native traffic and key logging opt-in |
| `c5b80f1` | fix: bound application frames and support safe one-byte NOPs |
| `d094eef` | fix: bound provisioning builders and preserve complete TLVs |
| `613da11` | feat: add ABI-2 radio controls and exclusive host SQL leases |
| `8a326b1` | feat: observe native TX lifecycle and retire queue ownership safely |
| `1564b83` | feat: verify typed initialization settings before stack work |
| `768c9e9` | fix: guard maintenance against protocol waits and stale timers |
| `58eb38f` | fix: retain serial and Transport Service callback ownership |
| `206ac2e` | fix: retain SUC callback ownership through propagation and NM reset |
| `1b92b17` | fix: preserve SmartStart and EU LR behavior across parity integration |
| `19e14c9` | fix: accept empty-NIF removal callbacks with full node identity |
| `5ac03d2` | fix: validate Application Update and bound node information reports |
| `fc1fea9` | feat: preserve RF frame context and explicit application replies in ABI 3 |
| `0d13898` | fix(test): retain fake NCP sequence, timer and connection ownership |
| `9334e13` | fix: reject reset while native work is outstanding |
| `14319ed` | feat: publish controller application NIF and expose live capability facts |
| `36114c9` | feat: integrate upstream native mailbox with host request ownership in ABI 4 |
| `f2019c5` | fix: preserve full NCP inventory on node-limited builds |

A consolidated documentation/validation-evidence commit follows this sequence.

### zwrap-rust

- Base: `523de1a96453ccfe6d1beab6c0cf3128b31d58c7`
- Previous tip: `d75b59fc9a28ae338527d62fef7f30e022eeaa69`
- Local backup: `backup/zwrap-experimental-before-history-polish-20261203-130602`
- Final implementation tip: `716221ebb7fb0303485b0d916adbce6aa387958d`

| Commit | Responsibility |
|---|---|
| `0697f4c` | feat: expose bounded cached and refreshed node information |
| `a1d9385` | feat: carry native RF context and explicit application replies |
| `63290b0` | test: distinguish reset admission from abort acceptance and TX completion |
| `f4ad0e7` | feat: expose validated controller application profile and live capabilities |
| `716221e` | feat: bind upstream native mailbox lifecycle and inventory in ABI 4 |

A consolidated documentation/validation-evidence commit follows this sequence.

### grizzly

- Base: `a40edde7d150345bcf79c432b160ccfca4848ea8`
- Previous tip: `1a9af6a6d7065d1c91fa17d5f347d1f2ea47370f`
- Local backup: `backup/zwrap-experimental-before-history-polish-20261203-130602`
- Final implementation tip: `ad530089e3715c207f3a955b98f8293463f2991b`

| Commit | Responsibility |
|---|---|
| `141570c` | chore: refresh Erlang toolchain resolution and lock entries |
| `1c55a10` | build: validate paired backend artifacts and retain exact test provenance |
| `538283d` | fix: consume native inclusion byte lists without synthetic frames |
| `e605511` | fix: preserve LR provisioning identities and complete metadata |
| `e8050dc` | feat: delegate scheduling and request ownership to the upstream native mailbox |
| `ad53008` | feat: use live controller capabilities and bounded association handlers |

A consolidated documentation/validation-evidence commit follows this sequence.

## Companion integration order

Build the core first, then the matching Zwrap wrapper and Grizzly. The native mailbox cutover requires ABI 4 in all three components; intermediate historical ABI commits must be paired with the relevant companion revision. The final three tips are the accepted combination. No promise is made that every intermediate commit passes the final cross-repository matrix.

The old Grizzly host-mailbox refinements are not replayed; the published baseline already contains that implementation, and the new local cutover deletes it directly. The upstream Contiki scheduler is the only mailbox authority. The standalone application-capability changes remain a separate review unit in each repository. The original user-provided mise changes are preserved as their own commit.

All earlier source snapshots and failed validation attempts remain preserved. See the accepted manifest for the exact validated source set. Physical-radio, OTA/OTW, recovery, certification, target deployment and remaining task parity are not claimed complete. No pushes have been performed.
