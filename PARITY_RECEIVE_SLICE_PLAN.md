# Receive-context and dispatch slice (R3/R4/R8)

> Commit checkpoint: This is a historical planning/validation record. The
> implementation is now committed; see [PARITY_COMMIT_CHECKPOINT.md](PARITY_COMMIT_CHECKPOINT.md)
> for commit order, companion ABI dependencies and evidence limits. Base HEADs,
> dirty-tree manifests and "no commits" statements below describe their capture
> time, not the current checkout.

This follows the accepted R1/R2/R5/R7 repair; that plan and its evidence are retained.
All three checkouts are dirty on `zwrap-experimental`; preserve prior work and the
user's Grizzly `mise.*` changes. No commits or backend retirement are authorized.

## Design

- Copy actual source/destination IDs, endpoints, RX flags, security scheme and
  native node/controller security flags across the C callback and Rust owner.
  Treat absent/invalid context as inadmissible, never as insecure singlecast.
- Add an explicit endpoint/security-preserving application send option. Keep the
  existing automatic device-send API. Native acceptance is not TX completion.
- A single supervised Elixir receive worker handles bounded admissions outside
  the backend mailbox. The backend must never synchronously wait for this worker.
- Validate/split bounded Multi Command framing before decoding/routing children.
  Normalize supported Supervision before matching requests, sessions, wakes and
  local handlers. No wrapper may bypass RF management-class authorization.
- Use explicit request correlation, including unchanged-state aggregate reports;
  do not infer consumption from handler-state inequality. Keep ZIPGateway's
  handler behavior unchanged.
- Local execution produces Success, Fail or No Support explicitly. Notifications
  alone do not establish actuator execution. Suppress responses to group/foreign
  traffic; retain full IDs and endpoint/security context in replies. Deduplicate
  Supervision sessions before mutations; multicast follow-up must not execute a
  command twice. State is bounded and volatile, not durable exactly-once delivery.
- Do not expand advertised local capabilities to match decoder breadth. Audit
  native NIF/Version declarations against the implemented local handlers and
  record unresolved capability ownership instead of claiming protocol parity.

## Acceptance

Add deterministic regressions for malformed/count/length/nesting bounds, mixed
Multi Command report/session/wake delivery, unchanged aggregate consumption,
management commands nested under wrappers, insufficient security, unsupported
SET, mutation success/failure, duplicate and multicast follow-up handling, reply
scheme/endpoints and controller IDs other than 1. Exercise metadata through the
real helper/fake NCP, Rust bounds/copy tests, both compile-time backend profiles
and existing sanitizer/build guards. Record actual commands/results; host-green
is not physical-radio, certification or target acceptance.

## Outcome

The bounded receive repair is implemented and its complete unchanged-source host
matrix passed. See `PARITY_RECEIVE_SLICE_REPORT.md` for evidence, initial failed
attempts and explicit remaining contracts. R3/R4/R8 are addressed in the native
receive path; this is not complete application-NIF negotiation, intermediate
Supervision Working behavior, protocol certification or overall feature parity.
