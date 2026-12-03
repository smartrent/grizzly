# SmartStart/S2 reliability slice

## Scope and starting point

Follow the provisioning-identity slice with a bounded investigation of the
previously observed fake-NCP/actual-helper reliability failures:

- ignored-to-enabled SmartStart provisioning;
- classic/US-LR/EU-LR inclusion and removal/re-inclusion;
- authenticated S2 leak-sensor interview/report/reset;
- the Grizzly autonomous LR workflow with controller ID 7.

Start from the committed companion set on `zwrap-experimental`: Grizzly
`14059f4`, wrapper `099ef55`, core `5b77719`. Preserve all existing work. Earlier
reports retain failed-run descriptions, but their `/tmp` artifacts are absent
in this environment; do not claim to have inspected those missing logs.

## Investigation and implementation sequence

1. Record exact starting sources/toolchains outside the repositories. Establish
   a Python crypto environment and retain every reproduction attempt separately.
2. Run the named workflows unchanged with native stderr, simulator Serial API
   traffic, application events and HTTP state captured. Distinguish simulator,
   fixture/precondition and native-FSM failures; no attribution from a timeout
   alone. Add bounded, opt-in test evidence collection if the existing harness
   discards necessary evidence.
3. Establish a deterministic reproducer for each cause addressed in this slice.
   Prefer controlled callback/delivery order or a fake clock to random stress.
   Show the regression fails on the original implementation before fixing it.
4. Fix only established causes at the owning boundary. Keep crypto/wire order,
   operation/connection identity and native completion ownership truthful. Do not
   replace application policy in Elixir or add production test-control APIs.
5. Add focused unit/fixture regressions and real-core/fake-NCP workflow coverage.
   Repeat the original targets with unchanged timeout budgets and retain failures.
6. Run the cross-repository host matrix with before/after source manifests, plus
   relevant deterministic and repeated reliability checks. Report any remaining
   unexplained failures explicitly, even if later attempts pass.

## Acceptance and boundaries

- A fixed failure needs an established cause and a failing-before/passing-after
  regression, not merely a longer timeout, added sleep or green retry.
- Capture enough chronological evidence to separate native admission, protocol
  progress, callbacks, interview traffic and terminal observations. Test traces
  can contain synthetic fixture keys; never enable secret logging in production
  or present test observations as exact physical RF timestamps.
- Keep the existing ABI/store formats unless an established cause requires a
  separately justified change. Compile-time backend isolation and coordinated
  SQLite maintenance remain unchanged; there is no fallback or store conversion.
- Logical timeout/cancellation does not release accepted native ownership.
- Do not claim all earlier intermittent failures share a cause without evidence.
- Host/simulator reliability is not complete SmartStart/task parity, physical
  radio/certification, full-stack UBSan or ARM/Nerves acceptance. ZIPGateway is
  retained. No commits or deployment changes are part of this implementation
  request.

## Required report

Record reproduced symptoms, causal trace/order, exact fixes, deterministic
regressions, validation counts/manifests and unresolved failures. Update the
canonical implementation ledger and copy this plan/report to both companion
repositories after validation; keep earlier reports historical.
