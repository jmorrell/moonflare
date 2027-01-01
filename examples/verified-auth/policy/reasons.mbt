///|
/// Machine-readable denial reason code for JSON API responses.
pub fn DenyReason::code(self : DenyReason) -> String {
  match self {
    RevokedActor => "revoked_actor"
    ReadOnlyToken => "read_only_token"
    CrossTenantDenied => "cross_tenant_denied"
    BillingRequiresAdmin => "billing_requires_admin"
    ResourceLocked => "resource_locked"
    ResourceArchived => "resource_archived"
    InsufficientRole => "insufficient_role"
  }
}

///|
/// Human-readable explanation returned in 403 JSON responses.
pub fn DenyReason::message(self : DenyReason) -> String {
  match self {
    RevokedActor => "Actor credentials have been revoked"
    ReadOnlyToken => "Read-only token cannot perform mutating actions"
    CrossTenantDenied => "Cross-tenant access denied"
    BillingRequiresAdmin => "Billing management requires Admin or SuperAdmin"
    ResourceLocked => "Resource is locked and cannot be modified"
    ResourceArchived => "Resource is archived and read-only"
    InsufficientRole => "Role lacks permission for this action"
  }
}
