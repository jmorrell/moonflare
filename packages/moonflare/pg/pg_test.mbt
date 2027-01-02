///|
#derive(ToJson, FromJson, Eq, Debug)
struct AccountRow {
  id : Int32
  email : String
  nickname : String?
}

///|
test "PgResult::rows_as, first_as, and to_json_rows work through public @pg API" {
  let result : @pg.PgResult = {
    columns: [
      {
        name: "id",
        table_oid: 0,
        column_attr: 1,
        type_oid: 23,
        type_size: 4,
        type_modifier: -1,
        format_code: 0,
      },
      {
        name: "email",
        table_oid: 0,
        column_attr: 2,
        type_oid: 25,
        type_size: -1,
        type_modifier: -1,
        format_code: 0,
      },
      {
        name: "nickname",
        table_oid: 0,
        column_attr: 3,
        type_oid: 25,
        type_size: -1,
        type_modifier: -1,
        format_code: 0,
      },
    ],
    rows: [
      [Json::number(1.0), Json::string("a@example.com"), Json::null()],
      [Json::number(2.0), Json::string("b@example.com"), Json::string("bee")],
    ],
    row_count: 2,
    command_tag: "SELECT 2",
  }

  let accounts : Array[AccountRow] = result.rows_as()
  assert_eq(accounts.length(), 2)
  assert_eq(accounts[0], { id: 1, email: "a@example.com", nickname: None, })
  assert_eq(accounts[1], {
    id: 2,
    email: "b@example.com",
    nickname: Some("bee"),
  })

  let first : AccountRow? = result.first_as()
  assert_eq(first, Some(accounts[0]))

  let json_rows = result.to_json_rows()
  assert_eq(json_rows.length(), 2)
  assert_eq(json_rows[0], {
    "id": 1,
    "email": "a@example.com",
    "nickname": null,
  })

  let empty : @pg.PgResult = {
    columns: result.columns,
    rows: [],
    row_count: 0,
    command_tag: "SELECT 0",
  }
  let none_row : AccountRow? = empty.first_as()
  assert_eq(none_row, None)
}

///|
#derive(ToJson, FromJson, Eq, Debug)
struct Int64WidthRow {
  small_id : Int64
  int_id : Int64
  big_id : Int64
}

///|
test "PgResult::rows_as coerces INT2 and INT4 columns into Int64 fields" {
  let result : @pg.PgResult = {
    columns: [
      {
        name: "small_id",
        table_oid: 0,
        column_attr: 1,
        type_oid: 21,
        type_size: 2,
        type_modifier: -1,
        format_code: 0,
      },
      {
        name: "int_id",
        table_oid: 0,
        column_attr: 2,
        type_oid: 23,
        type_size: 4,
        type_modifier: -1,
        format_code: 0,
      },
      {
        name: "big_id",
        table_oid: 0,
        column_attr: 3,
        type_oid: 20,
        type_size: 8,
        type_modifier: -1,
        format_code: 0,
      },
    ],
    rows: [
      [Json::number(7.0), Json::number(42.0), Json::number(1000.0)],
      [Json::number(-3.0), Json::number(2147483647.0), Json::number(-99.0)],
    ],
    row_count: 2,
    command_tag: "SELECT 2",
  }
  let decoded : Array[Int64WidthRow] = result.rows_as()
  assert_eq(decoded, [
    { small_id: 7L, int_id: 42L, big_id: 1000L, },
    { small_id: -3L, int_id: 2147483647L, big_id: -99L, },
  ])
}

///|
test "PgError and SslMode public helpers format cleanly" {
  let err : @pg.PgError = @pg.PgError::PgError(
    message="duplicate key",
    code="23505",
    severity="ERROR",
    detail=Some("Key (id)=(1) already exists."),
    hint=None,
    constraint=Some("items_pkey"),
    schema=Some("public"),
    table=Some("items"),
    column=Some("id"),
    datatype=Some("int4"),
  )
  assert_eq(err.code(), "23505")
  assert_eq(err.kind(), @pg.PgErrorKind::UniqueViolation)
  assert_eq(err.message(), "duplicate key")
  assert_eq(err.schema(), Some("public"))
  assert_eq(err.table(), Some("items"))
  assert_eq(err.column(), Some("id"))
  assert_eq(err.datatype(), Some("int4"))
  assert_eq(err.to_string().contains("23505"), true)
  assert_eq(err.to_string().contains("items_pkey"), true)

  let mk = fn(code : String) {
    @pg.PgError::PgError(
      message="m",
      code~,
      severity="ERROR",
      detail=None,
      hint=None,
      constraint=None,
      schema=None,
      table=None,
      column=None,
      datatype=None,
    ).kind()
  }
  assert_eq(mk("23505"), @pg.PgErrorKind::UniqueViolation)
  assert_eq(mk("23514"), @pg.PgErrorKind::CheckViolation)
  assert_eq(mk("23503"), @pg.PgErrorKind::ForeignKeyViolation)
  assert_eq(mk("23502"), @pg.PgErrorKind::NotNullViolation)
  assert_eq(mk("40001"), @pg.PgErrorKind::SerializationFailure)
  assert_eq(mk("40P01"), @pg.PgErrorKind::DeadlockDetected)
  assert_eq(mk("22P02"), @pg.PgErrorKind::InvalidTextRepresentation)
  assert_eq(mk("P0002"), @pg.PgErrorKind::Other("P0002"))
  assert_eq(mk(""), @pg.PgErrorKind::Other(""))

  assert_eq(@pg.SslMode::Off.to_string(), "off")
  assert_eq(@pg.SslMode::On.to_string(), "on")
  assert_eq(@pg.SslMode::StartTls.to_string(), "starttls")
}
