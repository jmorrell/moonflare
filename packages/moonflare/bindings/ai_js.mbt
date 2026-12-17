///|
extern "js" fn js_ai_run(
  ai : @runtime.JsAny,
  model : String,
  input : @runtime.JsAny,
) -> @runtime.JsAny =
  #| (aiBinding, model, input) => {
  #|   return Promise.resolve().then(() => aiBinding.run(model, input));
  #| }

///|
pub async fn Ai::run(
  self : Ai,
  model : String,
  input : Json,
) -> Json raise @runtime.HostError {
  let ai_binding = self.env.js_binding(self.binding)
  let res = @runtime.await_js(
    js_ai_run(ai_binding, model, @runtime.json_to_js_val(input)),
  )
  if @runtime.js_is_nullish(res) {
    Json::null()
  } else {
    @runtime.js_val_to_json(res)
  }
}
