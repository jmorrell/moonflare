///|
fn make_actor(
  tenant_id : Int32,
  role : @policy.Role,
  revoked? : Bool = false,
  read_only? : Bool = false,
  delegated_tenant_id? : Int32? = None,
) -> @policy.Actor {
  { tenant_id, role, revoked, read_only, delegated_tenant_id }
}

///|
fn make_resource(
  tenant_id : Int32,
  public_read? : Bool = false,
  archived? : Bool = false,
  locked? : Bool = false,
) -> @policy.Resource {
  { tenant_id, public_read, archived, locked }
}

///|
test "revoked actor is denied even for SuperAdmin and public reads" {
  let super_admin = make_actor(1, SuperAdmin, revoked=true)
  let public_doc = make_resource(2, public_read=true)
  inspect(
    @policy.evaluate(super_admin, Read, public_doc) == Deny(RevokedActor),
    content="true",
  )
  inspect(
    @policy.evaluate(super_admin, Delete, public_doc) == Deny(RevokedActor),
    content="true",
  )
  inspect(@policy.authorize(super_admin, Read, public_doc), content="false")
}

///|
test "read-only token allows reads but blocks all mutations" {
  let admin_ro = make_actor(1, Admin, read_only=true)
  let doc = make_resource(1)
  inspect(@policy.evaluate(admin_ro, Read, doc) == Allow, content="true")
  inspect(
    @policy.evaluate(admin_ro, Write, doc) == Deny(ReadOnlyToken),
    content="true",
  )
  inspect(
    @policy.evaluate(admin_ro, Delete, doc) == Deny(ReadOnlyToken),
    content="true",
  )
  inspect(
    @policy.evaluate(admin_ro, ManageBilling, doc) == Deny(ReadOnlyToken),
    content="true",
  )
}

///|
test "tenant isolation blocks cross-tenant mutations and ungranted reads" {
  let admin = make_actor(100, Admin)
  let other_doc = make_resource(200)
  inspect(
    @policy.evaluate(admin, Read, other_doc) == Deny(CrossTenantDenied),
    content="true",
  )
  inspect(
    @policy.evaluate(admin, Write, other_doc) == Deny(CrossTenantDenied),
    content="true",
  )
  inspect(
    @policy.evaluate(admin, Delete, other_doc) == Deny(CrossTenantDenied),
    content="true",
  )
  inspect(
    @policy.evaluate(admin, ManageBilling, other_doc) == Deny(CrossTenantDenied),
    content="true",
  )
}

///|
test "cross-tenant reads succeed for public docs or matching delegation" {
  let viewer_public = make_actor(100, Viewer)
  let public_doc = make_resource(200, public_read=true)
  inspect(@policy.evaluate(viewer_public, Read, public_doc) == Allow, content="true")
  inspect(
    @policy.evaluate(viewer_public, Write, public_doc) == Deny(CrossTenantDenied),
    content="true",
  )

  let delegated = make_actor(100, Editor, delegated_tenant_id=Some(200))
  let private_doc = make_resource(200)
  inspect(@policy.evaluate(delegated, Read, private_doc) == Allow, content="true")
  inspect(
    @policy.evaluate(delegated, Write, private_doc) == Deny(CrossTenantDenied),
    content="true",
  )

  let wrong_delegation = make_actor(100, Editor, delegated_tenant_id=Some(300))
  inspect(
    @policy.evaluate(wrong_delegation, Read, private_doc) ==
    Deny(CrossTenantDenied),
    content="true",
  )
}

///|
test "locked and archived resources block non-SuperAdmin mutations" {
  let admin = make_actor(100, Admin)
  let editor = make_actor(100, Editor)
  let super_admin = make_actor(999, SuperAdmin)
  let locked_doc = make_resource(100, locked=true)
  let archived_doc = make_resource(100, archived=true)

  inspect(@policy.evaluate(admin, Read, locked_doc) == Allow, content="true")
  inspect(
    @policy.evaluate(admin, Write, locked_doc) == Deny(ResourceLocked),
    content="true",
  )
  inspect(
    @policy.evaluate(admin, Delete, locked_doc) == Deny(ResourceLocked),
    content="true",
  )
  inspect(@policy.evaluate(super_admin, Delete, locked_doc) == Allow, content="true")

  inspect(
    @policy.evaluate(editor, Write, archived_doc) == Deny(ResourceArchived),
    content="true",
  )
  inspect(@policy.evaluate(admin, Delete, archived_doc) == Allow, content="true")
}

///|
test "same-tenant role matrix" {
  let viewer = make_actor(100, Viewer)
  let editor = make_actor(100, Editor)
  let admin = make_actor(100, Admin)
  let doc = make_resource(100)

  inspect(@policy.evaluate(viewer, Read, doc) == Allow, content="true")
  inspect(
    @policy.evaluate(viewer, Write, doc) == Deny(InsufficientRole),
    content="true",
  )
  inspect(
    @policy.evaluate(viewer, Delete, doc) == Deny(InsufficientRole),
    content="true",
  )
  inspect(
    @policy.evaluate(viewer, ManageBilling, doc) == Deny(BillingRequiresAdmin),
    content="true",
  )

  inspect(@policy.evaluate(editor, Write, doc) == Allow, content="true")
  inspect(
    @policy.evaluate(editor, Delete, doc) == Deny(InsufficientRole),
    content="true",
  )
  inspect(
    @policy.evaluate(editor, ManageBilling, doc) == Deny(BillingRequiresAdmin),
    content="true",
  )

  inspect(@policy.evaluate(admin, Delete, doc) == Allow, content="true")
  inspect(@policy.evaluate(admin, ManageBilling, doc) == Allow, content="true")
  inspect(@policy.authorize(admin, ManageBilling, doc), content="true")
}
