///|
/// Body consumption state tracked on `Request` to prevent double-consumption
/// and to make `bytes()` → `body_stream()` replay consistent across targets.
#derive(Eq, Debug)
pub(all) enum BodyState {
  Unread
  Reading
  Buffered
  Streaming
  Failed
}
