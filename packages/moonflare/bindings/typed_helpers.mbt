///|
pub fn[T : @json.FromJson] QueueMessage::body_as(
  self : QueueMessage,
) -> T raise Error {
  @json.from_json(self.body)
}
