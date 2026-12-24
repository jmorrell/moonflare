///|
test "TestEnv run preserves external mock host (wasm)" {
  let env = TestEnv::new()
  let external_handler = fn(
    op,
    meta,
    body,
  ) -> Result[@transport.TransportResponse, String] {
    let _ = (op, meta)
    Ok({ meta: "{\"ext\":true}", body })
  }
  @transport.set_mock_host(Some(external_handler))
  env.run(async fn(env, _ctx) {
    let _ = env.var_opt("X") catch { _ => None }
  })
  let seen : Ref[String] = { val: "" }
  @transport.run_async(async fn() noraise {
    let resp = @transport.host_call("probe.op", Json::empty_object()) catch {
      _ => { meta: "ERR", body: b"" }
    }
    seen.val = resp.meta
  })
  assert_eq(seen.val, "{\"ext\":true}")
  @transport.set_mock_host(None)
}

///|
async fn wb_suspend_wasm(
  f : ((Unit) -> Unit, (Error) -> Unit) -> Unit,
) -> Unit raise Error = "%async.suspend"

///|
test "TestEnv run detects suspended wait_until and isolates stale continuations on Wasm/WasmGC" {
  let env = TestEnv::new()
  let saved_resume : Ref[((Unit) -> Unit)?] = { val: None }
  let stale_ctx : Ref[@runtime.ExecutionContext?] = { val: None }
  let post_resume_host_err : Ref[Bool] = { val: false }
  let raised : Ref[Bool] = { val: false }
  let _ = env.run(async fn(e, ctx) {
    let _ = e.var_opt("_") catch { _ => None }
    stale_ctx.val = Some(ctx)
    ctx.wait_until(async fn() noraise {
      wb_suspend_wasm(fn(ok, _err) { saved_resume.val = Some(ok) }) catch {
        _ => ()
      }
      let _ = e.var_opt("AFTER_EXIT") catch {
        @runtime.HostError(msg) => {
          if msg.contains("No platform host transport installed") {
            post_resume_host_err.val = true
          }
          None
        }
      }
    })
  }) catch {
    @runtime.HostError(msg) => {
      assert_true(msg.contains("wait_until"))
      raised.val = true
    }
    _ => ()
  }
  assert_eq(raised.val, true)
  match saved_resume.val {
    Some(resume_fn) => resume_fn(())
    None => assert_true(false)
  }
  assert_eq(post_resume_host_err.val, true)

  // Now open Scope 2 and verify stale ctx from Scope 1 cannot pollute Scope 2's
  // pending_wait_until or pass_through_on_exception tracking.
  let env2 = TestEnv::new().with_do_storage("do2")
  let saved_resume2 : Ref[((Unit) -> Unit)?] = { val: None }
  let _ = env.run(async fn(e, ctx) {
    let _ = e.var_opt("_") catch { _ => None }
    ctx.wait_until(async fn() noraise {
      wb_suspend_wasm(fn(ok, _err) { saved_resume2.val = Some(ok) }) catch {
        _ => ()
      }
    })
  }) catch {
    _ => ()
  }
  let stale_body_ran : Ref[Bool] = { val: false }
  env2.run(async fn(e2, ctx2) {
    // Invoking Scope 1's cancelled continuation while Scope 2 is active must
    // be rejected as stale and leave Scope 2 cleanly passing.
    match saved_resume2.val {
      Some(resume_fn) => resume_fn(())
      None => assert_true(false)
    }
    // A suspended stale wait_until on old_ctx called BEFORE live Scope 2 ops
    // must return early at ctx.wait_until_start without running its body or
    // breaking subsequent Scope 2 operations.
    match stale_ctx.val {
      Some(old_ctx) => {
        old_ctx.pass_through_on_exception()
        old_ctx.wait_until(async fn() noraise {
          stale_body_ran.val = true
          wb_suspend_wasm(fn(_ok, _err) { () }) catch { _ => () }
        })
        old_ctx.wait_until(async fn() noraise {
          stale_body_ran.val = true
          let do_ctx_stale = env2.do_context(e2, "do2")
          do_ctx_stale.storage.put("leaked", Json::string("bad")) catch {
            _ => ()
          }
        })
      }
      None => assert_true(false)
    }
    // Scope 2's own ctx and DO storage operations still work normally AFTER stale calls.
    ctx2.pass_through_on_exception()
    let do_ctx2 = env2.do_context(e2, "do2")
    do_ctx2.storage.put("ok", Json::string("scope2")) catch { _ => () }
  })
  assert_eq(stale_body_ran.val, false)
  assert_eq(env2.do_storage_get("do2", "leaked"), None)
  assert_eq(env2.do_storage_get("do2", "ok"), Some(Json::string("scope2")))

  // Verify a stale suspending wait_until BEFORE a legitimate suspended Scope 2
  // wait_until still causes Scope 2 to detect the live unresolved task.
  let env3 = TestEnv::new()
  let live_susp_detected : Ref[Bool] = { val: false }
  let _ = env3.run(async fn(e3, ctx3) {
    let _ = e3.var_opt("_") catch { _ => None }
    match stale_ctx.val {
      Some(old_ctx) =>
        old_ctx.wait_until(async fn() noraise {
          wb_suspend_wasm(fn(_ok, _err) { () }) catch { _ => () }
        })
      None => assert_true(false)
    }
    ctx3.wait_until(async fn() noraise {
      wb_suspend_wasm(fn(_ok, _err) { () }) catch { _ => () }
    })
  }) catch {
    @runtime.HostError(msg) =>
      if msg.contains("wait_until") {
        live_susp_detected.val = true
      }
    _ => ()
  }
  assert_eq(live_susp_detected.val, true)
}

///|
test "TestEnv tracks and cancels suspended do_ctx.wait_until on Wasm/WasmGC" {
  // 1. Synchronous do_ctx.wait_until completes cleanly and mutates DO storage.
  let env_ok = TestEnv::new().with_do_storage("do-ok")
  env_ok.run(async fn(e, _ctx) {
    let _ = e.var_opt("_") catch { _ => None }
    let do_ctx = env_ok.do_context(e, "do-ok")
    do_ctx.wait_until(async fn() noraise {
      do_ctx.storage.put("bg", Json::string("done")) catch { _ => () }
    })
  })
  assert_eq(env_ok.do_storage_get("do-ok", "bg"), Some(Json::string("done")))

  // 2. Suspended do_ctx.wait_until raises HostError and cancels bg_id on teardown.
  let env_susp = TestEnv::new().with_do_storage("do-susp")
  let saved_resume : Ref[((Unit) -> Unit)?] = { val: None }
  let post_resume_err : Ref[Bool] = { val: false }
  let raised : Ref[Bool] = { val: false }
  let _ = env_susp.run(async fn(e, _ctx) {
    let _ = e.var_opt("_") catch { _ => None }
    let do_ctx = env_susp.do_context(e, "do-susp")
    do_ctx.wait_until(async fn() noraise {
      wb_suspend_wasm(fn(ok, _err) { saved_resume.val = Some(ok) }) catch {
        _ => ()
      }
      let _ = do_ctx.storage.get("after") catch {
        @runtime.HostError(msg) => {
          if msg.contains("No platform host transport installed") {
            post_resume_err.val = true
          }
          None
        }
      }
    })
  }) catch {
    @runtime.HostError(msg) => {
      assert_true(msg.contains("wait_until"))
      raised.val = true
    }
    _ => ()
  }
  assert_eq(raised.val, true)
  match saved_resume.val {
    Some(resume_fn) => resume_fn(())
    None => assert_true(false)
  }
  assert_eq(post_resume_err.val, true)

  // 3. Stale Scope 1 do_ctx retained into Scope 2 must NOT run wait_until work.
  let stale_do : Ref[@bindings.DurableObjectContext?] = { val: None }
  let env_s1 = TestEnv::new().with_do_storage("do-iso")
  env_s1.run(async fn(e, _ctx) {
    let _ = e.var_opt("_") catch { _ => None }
    stale_do.val = Some(env_s1.do_context(e, "do-iso"))
  })
  let env_s2 = TestEnv::new().with_do_storage("do-iso")
  let stale_do_ran : Ref[Bool] = { val: false }
  env_s2.run(async fn(e2, _ctx2) {
    let _ = e2.var_opt("_") catch { _ => None }
    match stale_do.val {
      Some(old_do) =>
        old_do.wait_until(async fn() noraise {
          stale_do_ran.val = true
          old_do.storage.put("leaked", Json::string("bad")) catch { _ => () }
        })
      None => assert_true(false)
    }
  })
  assert_eq(stale_do_ran.val, false)
  assert_eq(env_s2.do_storage_get("do-iso", "leaked"), None)

  // 4. Reused DO bg_id after reset_runtime_for_test: reset immediately before
  //    Scope 1 as well so Scope 1 and Scope 2 BOTH allocate bg_id = 0x40000000,
  //    proving per-task monotonic tokens prevent Scope 1's resumed continuation
  //    from clearing Scope 2's pending DO task.
  @transport.reset_for_test()
  let saved_do_resume : Ref[((Unit) -> Unit)?] = { val: None }
  let env_d1 = TestEnv::new().with_do_storage("do-reuse")
  let _ = env_d1.run(async fn(e, _ctx) {
    let _ = e.var_opt("_") catch { _ => None }
    let d1 = @bindings.DurableObjectContext::from_id("TestDO", "do-reuse")
    d1.wait_until(async fn() noraise {
      wb_suspend_wasm(fn(ok, _err) { saved_do_resume.val = Some(ok) }) catch {
        _ => ()
      }
    })
  }) catch {
    _ => ()
  }
  @transport.reset_for_test()
  let env_d2 = TestEnv::new().with_do_storage("do-reuse")
  let d2_still_pending : Ref[Bool] = { val: false }
  let _ = env_d2.run(async fn(e, _ctx) {
    let _ = e.var_opt("_") catch { _ => None }
    let d2 = @bindings.DurableObjectContext::from_id("TestDO", "do-reuse")
    d2.wait_until(async fn() noraise {
      wb_suspend_wasm(fn(_ok, _err) { () }) catch { _ => () }
    })
    // Resume Scope 1's continuation which sends ctx.wait_until_end with Scope 1's token.
    match saved_do_resume.val {
      Some(resume_fn) => resume_fn(())
      None => assert_true(false)
    }
  }) catch {
    @runtime.HostError(msg) =>
      if msg.contains("wait_until") {
        d2_still_pending.val = true
      }
    _ => ()
  }
  assert_eq(d2_still_pending.val, true)
}

///|
test "TestEnv wait_until tracking remains accurate after reset_runtime_for_test on Wasm/WasmGC" {
  // Scope 1: suspend a wait_until task so its bg_id (e.g. 0x40000000) is recorded
  // as cancelled when Scope 1 exits.
  let env1 = TestEnv::new()
  let raised1 : Ref[Bool] = { val: false }
  let _ = env1.run(async fn(e, ctx) {
    let _ = e.var_opt("_") catch { _ => None }
    ctx.wait_until(async fn() noraise {
      wb_suspend_wasm(fn(_ok, _err) { () }) catch { _ => () }
    })
  }) catch {
    @runtime.HostError(msg) =>
      if msg.contains("wait_until") {
        raised1.val = true
      }
    _ => ()
  }
  assert_eq(raised1.val, true)

  // Reset runtime counters so the next wait_until reuses bg_id = 0x40000000.
  @transport.reset_for_test()

  // Scope 2: a fresh suspended wait_until reusing bg_id = 0x40000000 MUST still
  // be tracked and fail with unresolved wait_until.
  let env2 = TestEnv::new()
  let raised2 : Ref[Bool] = { val: false }
  let _ = env2.run(async fn(e, ctx) {
    let _ = e.var_opt("_") catch { _ => None }
    ctx.wait_until(async fn() noraise {
      wb_suspend_wasm(fn(_ok, _err) { () }) catch { _ => () }
    })
  }) catch {
    @runtime.HostError(msg) =>
      if msg.contains("wait_until") {
        raised2.val = true
      }
    _ => ()
  }
  assert_eq(raised2.val, true)

  // Reset again and verify a fresh non-suspending wait_until + do_ctx.wait_until
  // both complete cleanly.
  @transport.reset_for_test()
  let env3 = TestEnv::new().with_do_storage("do-reset")
  env3.run(async fn(e, ctx) {
    let _ = e.var_opt("_") catch { _ => None }
    let do_ctx = env3.do_context(e, "do-reset")
    ctx.wait_until(async fn() noraise {
      do_ctx.storage.put("after_reset", Json::string("ok")) catch { _ => () }
    })
    do_ctx.wait_until(async fn() noraise {
      do_ctx.storage.put("k", Json::string("ok")) catch { _ => () }
    })
  })
  assert_eq(
    env3.do_storage_get("do-reset", "after_reset"),
    Some(Json::string("ok")),
  )
  assert_eq(env3.do_storage_get("do-reset", "k"), Some(Json::string("ok")))
}

///|
async test "TestEnv run_async detects suspended wait_until and isolates stale continuations on Wasm" {
  let env = TestEnv::new()
  let saved_resume : Ref[((Unit) -> Unit)?] = { val: None }
  let post_resume_host_err : Ref[Bool] = { val: false }
  let raised : Ref[Bool] = { val: false }
  env.run_async(async fn(e, ctx) {
    let _ = e.var_opt("_") catch { _ => None }
    ctx.wait_until(async fn() noraise {
      wb_suspend_wasm(fn(ok, _err) { saved_resume.val = Some(ok) }) catch {
        _ => ()
      }
      let _ = e.var_opt("AFTER_EXIT") catch {
        @runtime.HostError(msg) => {
          if msg.contains("No platform host transport installed") {
            post_resume_host_err.val = true
          }
          None
        }
      }
    })
  }) catch {
    @runtime.HostError(msg) => {
      assert_true(msg.contains("wait_until"))
      raised.val = true
    }
    _ => ()
  }
  assert_eq(raised.val, true)
  match saved_resume.val {
    Some(resume_fn) => resume_fn(())
    None => assert_true(false)
  }
  assert_eq(post_resume_host_err.val, true)
}
