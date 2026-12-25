///|
/// Open extensible sum type for storing typed per-request values inside
/// `@http.Request` locals without unsafe casts.
///
/// Packages define their own variants using:
/// ```moonbit
/// extenum @http.TypedBox += {
///   UserId(Int)
/// }
/// ```
pub extenum TypedBox

///|
let next_typed_key_id : Ref[Int] = Ref(0)

///|
/// Typed key for reading and writing values in `@http.Request` locals.
pub struct TypedKey[T] {
  priv id : Int
  priv name : String
  priv box : (T) -> TypedBox
  priv unbox : (TypedBox) -> T?
}

///|
/// Create a new uniquely-identified `TypedKey[T]`.
pub fn[T] TypedKey::new(
  name~ : String = "unnamed",
  box~ : (T) -> TypedBox,
  unbox~ : (TypedBox) -> T?,
) -> TypedKey[T] {
  let id = next_typed_key_id.val
  next_typed_key_id.val = id + 1
  { id, name, box, unbox }
}

///|
/// Return the diagnostic name of this key.
pub fn[T] TypedKey::name(self : TypedKey[T]) -> String {
  self.name
}
