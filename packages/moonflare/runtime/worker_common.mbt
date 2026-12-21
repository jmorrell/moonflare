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
pub const KIND_DO_WS_MESSAGE : Int32 = 6

///|
pub const KIND_DO_WS_CLOSE : Int32 = 7

///|
pub const KIND_DO_WS_ERROR : Int32 = 8

///|
pub const KIND_TAIL : Int32 = 9

///|
pub const KIND_EMAIL : Int32 = 10

///|
pub const KIND_SERVICE_RPC : Int32 = 11

///|
pub const KIND_SERVICE_FETCH : Int32 = 12

///|
pub const KIND_WORKFLOW_RUN : Int32 = 13

///|
pub const KIND_WORKFLOW_STEP_CALLBACK : Int32 = 14

///|
pub const KIND_PIPELINE_TRANSFORM : Int32 = 15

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
