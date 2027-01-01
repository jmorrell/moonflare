///|
let next_typed_key_id : Ref[Int] = Ref(0)

///|
/// Typed key for reading and writing values in `@http.Request` locals.
struct TypedKey[T] {
  id : Int
  name : String
  slot : Ref[T?]
}

///|
/// Create a new uniquely-identified `TypedKey[T]`.
pub fn[T] TypedKey::new(name : String) -> TypedKey[T] {
  let id = next_typed_key_id.val
  next_typed_key_id.val = id + 1
  { id, name, slot: Ref(None) }
}

///|
/// Return the diagnostic name of this key.
pub fn[T] TypedKey::name(self : TypedKey[T]) -> String {
  self.name
}
