///|
/// Streaming R2 object returned by `R2Bucket::get_stream`, exposing metadata
/// alongside an unbuffered `ReadableStream` body.
pub(all) struct R2StreamObject {
  key : String
  size : Int64
  etag : String
  content_type : String?
  custom_metadata : Array[(String, String)]
  body : @http.ReadableStream
}

///|
/// Metadata returned by `R2Bucket::put_stream`.
pub(all) struct R2ObjectMeta {
  key : String
  size : Int64
  etag : String
  content_type : String?
  custom_metadata : Array[(String, String)]
}
