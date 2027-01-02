# Verified Auth Example (`moon prove` + Moonflare)

Demonstrates a **Moonflare Cloudflare Worker** whose core RBAC and multi-tenant isolation engine is **formally verified at proof time** with `moon prove` (Why3 + Z3).

## Architecture

- **`policy/` (`proof_enabled = true`)** — Pure, dependency-free authorization core:
  - `policy.mbt` — Domain types (`Role`, `Action`, `Actor`, `Resource`, `DenyReason`, `Decision`), `evaluate()`, and `authorize()`.
  - `policy.mbtp` — Logic-side predicates stating the security invariants enforced on every `Allow` result.
  - `reasons.mbt` — Machine-readable denial codes and HTTP 403 messages.
  - `policy_test.mbt` — Concrete unit tests covering revocation, read-only tokens, tenant isolation, cross-tenant delegation, locks, archiving, and role permissions.
- **`src/worker.mbt`** — Moonflare Worker using `@router`, `@http`, and `@workers`:
  - Middleware parses demo auth headers (`x-tenant-id`, `x-role`, `x-revoked`, `x-read-only`, `x-delegated-tenant`) into `@policy.Actor`.
  - Routes enforce `@policy.evaluate(...)` and return structured `403` JSON on deny:
    - `GET /health`
    - `GET /api/tenants/:tenant/docs/:id`
    - `PUT /api/tenants/:tenant/docs/:id`
    - `DELETE /api/tenants/:tenant/docs/:id`
    - `POST /api/tenants/:tenant/billing`

> Tenant IDs are modeled as `Int32` in `policy/` because MoonBit's default Why3 prelude (`moonbit_builtin_prelude.mlw`) does not currently model `String` equality. The HTTP layer maps slugs (`acme`, `globex`, `initech`) or positive integers to `Int32` IDs.

## Proved Security Invariants

For **all** possible `(Actor, Action, Resource)` inputs, whenever `evaluate` returns `Allow` (or `authorize` returns `true`), `moon prove` proves:

1. **Revocation invariant:** A revoked actor is *never* authorized (even `SuperAdmin`, even `public_read`).
2. **Read-only token invariant:** A `read_only` API key can *never* perform `Write`, `Delete`, or `ManageBilling`.
3. **Tenant isolation invariant:** A non-`SuperAdmin` can *never* mutate another tenant's resource.
4. **Cross-tenant read invariant:** A non-`SuperAdmin` cross-tenant `Read` requires either `public_read` or a matching `delegated_tenant_id`.
5. **Billing guard:** `ManageBilling` requires `Admin` or `SuperAdmin`.
6. **Locked resource guard:** A non-`SuperAdmin` cannot `Write` or `Delete` a `locked` resource.
7. **Archived resource guard:** A non-`SuperAdmin` cannot `Write` an `archived` resource.
8. **Viewer least privilege:** `Viewer` can never mutate.
9. **Editor least privilege:** `Editor` can never `Delete`.

## Commands

```bash
# Run formal verification on the policy package
moon prove examples/verified-auth/policy

# Type-check and run unit tests (JS target)
moon check --deny-warn --target js
moon test --target js --deny-warn -p jmorrell/moonflare_examples/verified-auth/policy

# Build the Cloudflare Worker bundle with Vite + Moonflare
npx vite build --config examples/verified-auth/vite.config.ts examples/verified-auth
```

## Catching a Real Bug with `moon prove`

If you introduce an authorization bug in `policy/policy.mbt` — for example, putting a `SuperAdmin` fast-path *before* the `if actor.revoked` check — `moon prove` rejects the package:

```text
jmorrell/moonflare_examples/verified-auth/policy
  Failed: 4 goals proved, 1 timeout
  WhyML: _build/verif/jmorrell/moonflare_examples/verified-auth/policy/pkg_8_jmorrell_19_moonflare_uexamples_16_verified_x2dauth_6_policy.mlw
  Report: _build/verif/jmorrell/moonflare_examples/verified-auth/policy/policy.proof.json
  Failed goals: 1

Summary:
  0 of 1 packages proved
  4 goals proved, 1 timeout
```

Restoring the revocation gate before the `SuperAdmin` branch returns `moon prove` to green in under a second:

```text
jmorrell/moonflare_examples/verified-auth/policy
  Succeeded: 2 goals proved

Summary:
  1 of 1 packages proved
  2 goals proved
```
