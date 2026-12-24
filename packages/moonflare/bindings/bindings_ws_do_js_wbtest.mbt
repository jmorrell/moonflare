///|
test "bindings: from_http preserves streaming body on js" {
  let bytes = @runtime.encode_utf8("streamed-chunk")
  let resp = @http.Response::stream(@http.ReadableStream::from_bytes(bytes))
  let do_resp = DurableObjectResponse::from_http(resp)
  match do_resp.stream_js {
    Some(_) => ()
    None => fail("streaming body must be preserved")
  }
}
