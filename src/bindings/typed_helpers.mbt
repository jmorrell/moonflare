///|
pub async fn[T : @json.FromJson] KvNamespace::get_as(
  self : KvNamespace,
  key : String,
) -> T? raise Error {
  match self.get_json(key) {
    Some(j) => Some(@json.from_json(j))
    None => None
  }
}

///|
pub async fn[T : ToJson] KvNamespace::put_value(
  self : KvNamespace,
  key : String,
  value : T,
  expiration_ttl? : Int32,
  expiration? : Int64,
  metadata? : Json,
) -> Unit raise Error {
  let j : Json = ToJson::to_json(value)
  self.put(key, @runtime.stringify_json(j), expiration_ttl?, expiration?, metadata?)
}

///|
pub fn[T : @json.FromJson] D1Result::rows_as(
  self : D1Result,
) -> Array[T] raise Error {
  let out : Array[T] = []
  for row in self.results {
    out.push(@json.from_json(row))
  }
  out
}

///|
pub async fn[T : @json.FromJson] D1PreparedStatement::first_as(
  self : D1PreparedStatement,
) -> T? raise Error {
  match self.first() {
    Some(j) => Some(@json.from_json(j))
    None => None
  }
}

///|
pub async fn[T : ToJson] QueueProducer::send_value(
  self : QueueProducer,
  value : T,
  delay_seconds? : Int32,
) -> Unit raise Error {
  let j : Json = ToJson::to_json(value)
  self.send(j, delay_seconds?)
}

///|
pub fn[T : @json.FromJson] QueueMessage::body_as(
  self : QueueMessage,
) -> T raise Error {
  @json.from_json(self.body)
}
