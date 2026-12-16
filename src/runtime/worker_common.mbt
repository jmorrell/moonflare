///|
pub const KIND_FETCH : Int32 = 0

///|
pub const KIND_SCHEDULED : Int32 = 1

///|
pub const KIND_QUEUE : Int32 = 2

///|
pub const KIND_DO_FETCH : Int32 = 3

///|
pub const KIND_DO_ALARM : Int32 = 4

///|
pub const KIND_DO_RPC : Int32 = 5

///|
pub(all) struct EventPayload {
  meta : String
  body : Bytes
}

///|
pub(all) struct EventResult {
  meta : String
  body : Bytes
}
