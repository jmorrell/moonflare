///|
/// Role assigned to an authenticated actor within their home tenant.
/// `SuperAdmin` represents platform-level operators who may bypass tenant
/// boundaries and resource locks (unless revoked or using a read-only token).
#derive(Eq)
pub(all) enum Role {
  Viewer
  Editor
  Admin
  SuperAdmin
}

///|
/// Operation attempted against a tenant-scoped resource.
#derive(Eq)
pub(all) enum Action {
  Read
  Write
  Delete
  ManageBilling
}

///|
/// Authenticated caller context decoded by the Worker middleware.
///
/// Tenant IDs are represented as `Int32` so the policy core stays within the
/// subset currently supported by `moon prove` (the default Why3 prelude models
/// integers, booleans, options, and algebraic types, but not `String` equality).
/// The HTTP layer maps external tenant slugs/headers to canonical `Int32` IDs.
pub(all) struct Actor {
  tenant_id : Int32
  role : Role
  revoked : Bool
  read_only : Bool
  delegated_tenant_id : Int32?
}

///|
/// Target resource metadata evaluated by the authorization engine.
pub(all) struct Resource {
  tenant_id : Int32
  public_read : Bool
  archived : Bool
  locked : Bool
}

///|
/// Structured denial reason returned to the HTTP layer for 403 responses.
#derive(Eq)
pub(all) enum DenyReason {
  RevokedActor
  ReadOnlyToken
  CrossTenantDenied
  BillingRequiresAdmin
  ResourceLocked
  ResourceArchived
  InsufficientRole
}

///|
/// Structured authorization decision with an explicit denial reason.
#derive(Eq)
pub(all) enum Decision {
  Allow
  Deny(DenyReason)
}

///|
/// Pure, formally verified authorization evaluation.
///
/// Every `Decision::Allow` returned by this function is statically proved by
/// `moon prove` (Why3 + Z3) to satisfy all security invariants in `policy.mbtp`
/// for ALL possible `(Actor, Action, Resource)` inputs.
pub fn evaluate(
  actor : Actor,
  action : Action,
  resource : Resource,
) -> Decision where {
  proof_ensure: result => auth_decision_ok(actor, action, resource, result),
} {
  // 1. Revocation gate: revoked actors are unconditionally denied.
  if actor.revoked {
    Deny(RevokedActor)
  } else {
    // 2. Read-only token gate: read-only API keys may never mutate state.
    let read_only_denied = if actor.read_only {
      match action {
        Read => false
        Write => true
        Delete => true
        ManageBilling => true
      }
    } else {
      false
    }
    if read_only_denied {
      Deny(ReadOnlyToken)
    } else {
      // 3. Platform super-admin bypasses tenant boundaries and resource locks.
      match actor.role {
        SuperAdmin => Allow
        Viewer | Editor | Admin =>
          // 4. Tenant isolation gate for non-SuperAdmin actors.
          if actor.tenant_id != resource.tenant_id {
            match action {
              Read =>
                if resource.public_read {
                  Allow
                } else {
                  match actor.delegated_tenant_id {
                    Some(delegated_id) =>
                      if delegated_id == resource.tenant_id {
                        Allow
                      } else {
                        Deny(CrossTenantDenied)
                      }
                    None => Deny(CrossTenantDenied)
                  }
                }
              Write => Deny(CrossTenantDenied)
              Delete => Deny(CrossTenantDenied)
              ManageBilling => Deny(CrossTenantDenied)
            }
          } else {
            // 5. Same-tenant action, resource-state, and role checks.
            match action {
              Read => Allow
              ManageBilling =>
                match actor.role {
                  Admin => Allow
                  SuperAdmin => Allow
                  Viewer => Deny(BillingRequiresAdmin)
                  Editor => Deny(BillingRequiresAdmin)
                }
              Write =>
                if resource.locked {
                  Deny(ResourceLocked)
                } else if resource.archived {
                  Deny(ResourceArchived)
                } else {
                  match actor.role {
                    Editor => Allow
                    Admin => Allow
                    SuperAdmin => Allow
                    Viewer => Deny(InsufficientRole)
                  }
                }
              Delete =>
                if resource.locked {
                  Deny(ResourceLocked)
                } else {
                  match actor.role {
                    Admin => Allow
                    SuperAdmin => Allow
                    Viewer => Deny(InsufficientRole)
                    Editor => Deny(InsufficientRole)
                  }
                }
            }
          }
      }
    }
  }
}

///|
/// Boolean convenience wrapper over `evaluate`, proved to satisfy the exact
/// same security invariants in `policy.mbtp`.
pub fn authorize(
  actor : Actor,
  action : Action,
  resource : Resource,
) -> Bool where {
  proof_ensure: result => auth_ok(actor, action, resource, result),
} {
  match evaluate(actor, action, resource) {
    Allow => true
    Deny(_) => false
  }
}
