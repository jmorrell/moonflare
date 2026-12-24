///|
pub fn[T : @json.FromJson] QueueMessage::body_as(
  self : QueueMessage,
) -> T raise @json.JsonDecodeError {
  @json.from_json(self.body)
}
