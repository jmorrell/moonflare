///|
async fn host_call(
  op : String,
  meta : Json,
  body~ : Bytes = b"",
) -> @transport.TransportResponse raise @runtime.HostError {
  @host.host_call(op, meta, body~)
}

///|
fn host_call_sync(
  op : String,
  meta : Json,
  body~ : Bytes = b"",
) -> @transport.TransportResponse raise @runtime.HostError {
  @host.host_call_sync(op, meta, body~)
}

///|
fn opt_string_json(v : String?) -> Json {
  match v {
    Some(s) => Json::string(s)
    None => Json::null()
  }
}

///|
fn opt_int_json(v : Int?) -> Json {
  match v {
    Some(n) => ToJson::to_json(n)
    None => Json::null()
  }
}

///|
fn opt_bool_json(v : Bool?) -> Json {
  match v {
    Some(b) => Json::boolean(b)
    None => Json::null()
  }
}

///|
fn opt_json(v : Json?) -> Json {
  v.unwrap_or(Json::null())
}

///|
fn obj_get_string(obj : Map[String, Json], key : String) -> String? {
  match obj.get(key) {
    Some(String(s)) => Some(s)
    _ => None
  }
}

///|
fn obj_get_string_or(
  obj : Map[String, Json],
  key : String,
  default : String,
) -> String {
  obj_get_string(obj, key).unwrap_or(default)
}

///|
fn obj_get_bool_or(
  obj : Map[String, Json],
  key : String,
  default : Bool,
) -> Bool {
  match obj.get(key) {
    Some(True) => true
    Some(False) => false
    _ => default
  }
}

///|
fn obj_get_int_or(
  obj : Map[String, Json],
  key : String,
  default : Int,
) -> Int {
  match obj.get(key) {
    Some(Number(n, ..)) => n.to_int()
    _ => default
  }
}

///|
fn obj_get_int64_or(
  obj : Map[String, Json],
  key : String,
  default : Int64,
) -> Int64 {
  match obj.get(key) {
    Some(Number(n, ..)) => n.to_int64()
    _ => default
  }
}

///|
fn parse_meta_object(
  raw : String,
) -> Map[String, Json] raise @runtime.HostError {
  match @runtime.parse_json(raw) {
    Object(m) => m
    _ => Map([])
  }
}

///|
fn string_array_to_json(items : Array[String]) -> Json {
  let arr : Array[Json] = []
  for item in items {
    arr.push(Json::string(item))
  }
  Json::array(arr)
}

///|
fn string_array_from_json(j : Json) -> Array[String] {
  let out : Array[String] = []
  match j {
    Array(arr) =>
      for item in arr {
        match item {
          String(s) => out.push(s)
          _ => ()
        }
      }
    _ => ()
  }
  out
}

///|
fn pairs_to_json(pairs : Array[(String, String)]) -> Json {
  let arr : Array[Json] = []
  for pair in pairs {
    let (k, v) = pair
    arr.push(Json::array([Json::string(k), Json::string(v)]))
  }
  Json::array(arr)
}

///|
fn pairs_from_json(j : Json) -> Array[(String, String)] {
  let out : Array[(String, String)] = []
  match j {
    Array(arr) =>
      for item in arr {
        match item {
          Array(pair) =>
            if pair.length() >= 2 {
              match (pair[0], pair[1]) {
                (String(k), String(v)) => out.push((k, v))
                _ => ()
              }
            }
          Object(obj) =>
            obj.each(fn(k, v) {
              match v {
                String(s) => out.push((k, s))
                _ => ()
              }
            })
          _ => ()
        }
      }
    _ => ()
  }
  out
}

