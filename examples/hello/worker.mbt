///|
#export_name("mf_init")
pub fn mf_init() -> Unit {
  @host_ffi.install()
  @http.on_fetch(async fn(req, _env, _ctx) {
    match req.http_method {
      @http.Method::Get =>
        match req.url.pathname {
          "/" => @http.Response::text("Hello from MoonFlare!")
          "/json" => {
            let body : Map[String, Json] = Map([])
            body.set("framework", Json::string("moonflare"))
            body.set("ok", Json::boolean(true))
            @http.Response::json(Json::object(body))
          }
          _ => @http.Response::not_found()
        }
      @http.Method::Post =>
        if req.url.pathname == "/echo" {
          @http.Response::new(req.bytes()).with_header("x-moonflare", "true")
        } else {
          @http.Response::not_found()
        }
      _ => @http.Response::not_found()
    }
  })
}

///|
#export_name("mf_dispatch")
pub fn mf_dispatch(task_id : Int32, kind : Int32) -> Unit {
  @runtime.dispatch(task_id, kind)
}

///|
#export_name("mf_resolve")
pub fn mf_resolve(call_id : Int32, ok : Int32) -> Unit {
  @runtime.resolve(call_id, ok)
}
