-- Covers operation ownership, artifacts, project inspection, and device helpers.
return function(ctx)
  local actions = require("xcode.actions")
  local config = ctx.config
  local artifacts = require("xcode.artifacts")
  local device = require("xcode.device")
  local diagnostics = require("xcode.diagnostics")
  local equal = ctx.equal
  local test = require("xcode.testing.test")
  local quickfix = ctx.quickfix
  local state = ctx.state
  local targets = ctx.targets
  local wait_for = ctx.wait_for
  local xcode = ctx.xcode
  local mcp = ctx.mcp
  local scratch = ctx.scratch

  ctx.setup_transport()
  assert(ctx.build.success_of({}) == false, "malformed build outcomes fail closed")
  assert(ctx.build.success_of({ status = "cancelled" }) == false, "cancelled builds do not report success")
  assert(
    ctx.build.success_of({ status = "unexpected outcome" }) == false,
    "unknown build outcomes do not report success"
  )
  assert(ctx.build.success_of({ status = "unsuccessful" }) == false, "negative build statuses do not report success")
  assert(ctx.build.success_of({ result = { status = "succeeded" } }) == true, "nested build outcomes are parsed")
  assert(ctx.build.success_of({ success = true }) == true, "explicit successful build outcomes report success")
  state.reset()
  state.set_workspace({
    id = "workspace-test",
    path = ctx.workspace_path,
    scheme = "App",
    destination = "iPhone 17 Pro",
  })
  local source_buffer = vim.fn.bufnr(ctx.source)
  if source_buffer == -1 then
    vim.cmd("enew")
    vim.api.nvim_buf_set_name(0, ctx.source)
  else
    vim.api.nvim_set_current_buf(source_buffer)
  end

  local built
  ctx.build.build_for_testing(function(result, err)
    built = { result = result, error = err }
  end)
  wait_for(function()
    return built ~= nil
  end)
  assert(built.error == nil, vim.inspect(built.error))
  local build_call
  for index = #ctx.calls, 1, -1 do
    if ctx.calls[index].name == "BuildProject" then
      build_call = ctx.calls[index]
      break
    end
  end
  assert(build_call ~= nil, "build-for-testing calls BuildProject")
  assert(build_call.args.buildForTesting == true, "build-for-testing forwards buildForTesting")
  assert(state.get().last_build.build_for_testing == true, "build-for-testing is retained in state")

  do
    local plan_a = ctx.fixture .. "/Plans/PlanA.xctestplan"
    local plan_b = ctx.fixture .. "/Plans/PlanB.xctestplan"
    local build_request
    local build_log_request
    local run_request
    local race_transport = {
      call = function(name, _, callback)
        if name == "BuildProject" then
          build_request = callback
        elseif name == "GetBuildLog" then
          build_log_request = callback
        elseif name == "RunProject" then
          run_request = callback
        else
          callback({}, nil)
        end
      end,
    }
    xcode.set_mcp(race_transport)
    state.set_workspace({
      id = "workspace-test",
      path = ctx.workspace_path,
      scheme = "App",
      destination = "iPhone 17 Pro",
    })
    state.set_test_plan_cache({ active = "PlanA", active_item = { path = plan_a } })

    local raced_build
    ctx.build.build(function(result, err)
      raced_build = { result = result, error = err }
    end)
    assert(build_request ~= nil, "test-plan refresh race starts the build request")
    state.set_test_plan_cache({ active = "PlanB", active_item = { path = plan_b } })
    build_request({ success = true }, nil)
    wait_for(function()
      return build_log_request ~= nil
    end)
    build_log_request({ buildLogEntries = {} }, nil)
    wait_for(function()
      return raced_build ~= nil
    end)
    assert(raced_build.error == nil, vim.inspect(raced_build.error))
    assert(state.operation("build") == nil, "test-plan refresh race finishes the build operation")

    state.set_test_plan_cache({ active = "PlanA", active_item = { path = plan_a } })
    local raced_run
    xcode.run(function(result, err)
      raced_run = { result = result, error = err }
    end)
    assert(run_request ~= nil, "test-plan refresh race starts the run request")
    state.set_test_plan_cache({ active = "PlanB", active_item = { path = plan_b } })
    run_request({
      runResult = "Run succeeded",
      launchSessionReference = "race-session",
      processIdentifier = 9001,
    }, nil)
    wait_for(function()
      return raced_run ~= nil
    end)
    assert(raced_run.error == nil, vim.inspect(raced_run.error))
    assert(state.operation("run") == nil, "test-plan refresh race finishes the run operation")

    xcode.set_mcp(ctx.transport)
    state.set_workspace({ id = "workspace-test", path = ctx.workspace_path, scheme = "App" })
  end

  do
    local build_log_transport = {
      call = function(name, _, callback)
        if name == "BuildProject" then
          callback({ success = true }, nil)
        elseif name == "GetBuildLog" then
          callback(nil, { message = "diagnostics unavailable", code = "log_unavailable" })
        else
          callback({}, nil)
        end
      end,
    }
    xcode.set_mcp(build_log_transport)
    state.set_workspace({ id = "workspace-test", path = ctx.workspace_path, scheme = "App" })
    local build_with_log_error
    ctx.build.build(function(result, err)
      build_with_log_error = { result = result, error = err }
    end)
    wait_for(function()
      return build_with_log_error ~= nil
    end)
    assert(build_with_log_error.result.success == true, "build result remains successful when log retrieval fails")
    assert(
      build_with_log_error.result.diagnostics_error == "diagnostics unavailable",
      "build log failures are retained in the build result"
    )
    assert(build_with_log_error.error == nil, "build log failures do not fail a successful build callback")
    assert(state.operation("build") == nil, "build log failures do not leave the operation in flight")
    assert(
      state.get().last_build.diagnostics_error == "diagnostics unavailable",
      "build log failures are retained in state"
    )
    xcode.set_mcp(ctx.transport)
    state.set_workspace({ id = "workspace-test", path = ctx.workspace_path, scheme = "App" })
  end

  do
    local build_request
    local build_log_request
    local build_transport = {
      call = function(name, _, callback)
        if name == "BuildProject" then
          build_request = callback
        elseif name == "GetBuildLog" then
          build_log_request = callback
        else
          callback({}, nil)
        end
      end,
    }
    xcode.set_mcp(build_transport)
    state.set_workspace({ id = "workspace-test", path = ctx.workspace_path, scheme = "App" })
    local uncertain_build
    ctx.build.build(function(result, err)
      uncertain_build = { result = result, error = err }
    end)
    assert(build_request ~= nil, "uncertain_build_blocks_retry starts the build request")
    build_request(nil, {
      message = "BuildProject timed out",
      timeout = true,
      operation_may_still_be_running = true,
    })
    wait_for(function()
      return build_log_request ~= nil
    end)
    build_log_request({ buildLogEntries = {} }, nil)
    wait_for(function()
      return uncertain_build ~= nil
    end)
    assert(state.operation("build").uncertain == true, "uncertain_build_blocks_retry keeps its guard")
    local duplicate_error
    ctx.build.build(function(_, err)
      duplicate_error = err
    end)
    assert(duplicate_error.code == "operation_in_flight", "uncertain_build_blocks_retry rejects overlap")
    xcode.set_mcp(ctx.transport)
    state.set_workspace({ id = "workspace-test", path = ctx.workspace_path, scheme = "App" })
  end

  do
    local run_request
    local run_transport = {
      call = function(name, _, callback)
        if name == "RunProject" then
          run_request = callback
        else
          callback({}, nil)
        end
      end,
    }
    xcode.set_mcp(run_transport)
    state.set_workspace({ id = "workspace-test", path = ctx.workspace_path, scheme = "App" })
    local uncertain_run
    xcode.run(function(result, err)
      uncertain_run = { result = result, error = err }
    end)
    assert(run_request ~= nil, "uncertain_run_blocks_retry starts the run request")
    run_request(nil, {
      message = "RunProject timed out",
      timeout = true,
      operation_may_still_be_running = true,
    })
    wait_for(function()
      return uncertain_run ~= nil
    end)
    assert(state.operation("run").uncertain == true, "uncertain_run_blocks_retry keeps its guard")
    local duplicate_error
    xcode.run(function(_, err)
      duplicate_error = err
    end)
    assert(duplicate_error.code == "operation_in_flight", "uncertain_run_blocks_retry rejects overlap")
    xcode.set_mcp(ctx.transport)
    state.set_workspace({ id = "workspace-test", path = ctx.workspace_path, scheme = "App" })
  end

  do
    local test_request
    local test_log_request
    local test_transport = {
      call = function(name, _, callback)
        if name == "XcodeListTestPlans" then
          callback(ctx.response(name), nil)
        elseif name == "RunAllTests" then
          test_request = callback
        elseif name == "GetBuildLog" then
          test_log_request = callback
        else
          callback({}, nil)
        end
      end,
    }
    xcode.set_mcp(test_transport)
    state.set_workspace({ id = "workspace-test", path = ctx.workspace_path, scheme = "App" })
    local uncertain_test
    test.all(function(result, err)
      uncertain_test = { result = result, error = err }
    end)
    wait_for(function()
      return test_request ~= nil
    end)
    test_request(nil, {
      message = "RunAllTests timed out",
      timeout = true,
      operation_may_still_be_running = true,
    })
    wait_for(function()
      return test_log_request ~= nil
    end)
    test_log_request({ buildLogEntries = {} }, nil)
    wait_for(function()
      return uncertain_test ~= nil
    end)
    assert(state.operation("test").uncertain == true, "uncertain_test_blocks_retry keeps its guard")
    local duplicate_error
    test.all(function(_, err)
      duplicate_error = err
    end)
    assert(duplicate_error.code == "operation_in_flight", "uncertain_test_blocks_retry rejects overlap")
    xcode.set_mcp(ctx.transport)
    state.set_workspace({ id = "workspace-test", path = ctx.workspace_path, scheme = "App" })
  end

  do
    local first_path = vim.fs.normalize(vim.fn.fnamemodify(ctx.fixture .. "/First.xcodeproj", ":p"))
    local second_path = vim.fs.normalize(vim.fn.fnamemodify(ctx.fixture .. "/Second.xcodeproj", ":p"))
    vim.fn.mkdir(first_path, "p")
    vim.fn.mkdir(second_path, "p")
    local open_requests = {}
    local open_transport = {
      call = function(name, args, callback)
        if name == "XcodeListWorkspaces" then
          callback({ workspaces = {} }, nil)
        elseif name == "XcodeOpenWorkspace" then
          open_requests[args.path] = callback
        else
          callback({}, nil)
        end
      end,
    }
    xcode.set_mcp(open_transport)
    state.reset()
    local first_open
    local second_open
    ctx.workspace.open(first_path, function(result, err)
      first_open = { result = result, error = err }
    end)
    wait_for(function()
      return open_requests[first_path] ~= nil
    end)
    ctx.workspace.open(second_path, function(result, err)
      second_open = { result = result, error = err }
    end)
    wait_for(function()
      return open_requests[first_path] ~= nil and open_requests[second_path] ~= nil
    end)
    open_requests[second_path]({ workspaceIdentifier = "second", workspacePath = second_path }, nil)
    open_requests[first_path]({ workspaceIdentifier = "first", workspacePath = first_path }, nil)
    wait_for(function()
      return first_open ~= nil and second_open ~= nil
    end)
    assert(first_open.error.code == "stale_workspace_selection", "late_open_does_not_replace_newer_selection")
    assert(second_open.error == nil and state.get().workspace.id == "second", "newest workspace selection wins")

    local third_path = vim.fs.normalize(vim.fn.fnamemodify(ctx.fixture .. "/Third.xcodeproj", ":p"))
    vim.fn.mkdir(third_path, "p")
    local close_request
    local third_open_request
    local close_transport = {
      call = function(name, args, callback)
        if name == "XcodeCloseWorkspace" then
          close_request = callback
        elseif name == "XcodeListWorkspaces" then
          callback({ workspaces = {} }, nil)
        elseif name == "XcodeOpenWorkspace" then
          third_open_request = callback
        else
          callback({}, nil)
        end
      end,
    }
    xcode.set_mcp(close_transport)
    state.set_workspace({ id = "second", path = second_path, scheme = "App" })
    local closed
    ctx.workspace.close(function(result, err)
      closed = { result = result, error = err }
    end)
    local third_open
    ctx.workspace.open(third_path, function(result, err)
      third_open = { result = result, error = err }
    end)
    wait_for(function()
      return close_request ~= nil and third_open_request ~= nil
    end)
    close_request({}, nil)
    wait_for(function()
      return closed ~= nil
    end)
    assert(closed.error.code == "stale_workspace_selection", "late_close_does_not_clear_new_selection")
    assert(state.get().workspace.id == "second", "stale close leaves the selected workspace intact")
    third_open_request({ workspaceIdentifier = "third", workspacePath = third_path }, nil)
    wait_for(function()
      return third_open ~= nil
    end)
    assert(third_open.error == nil and state.get().workspace.id == "third", "new workspace opens after stale close")

    config.setup({
      notify = false,
      ui = {
        select = function()
          error("picker exploded")
        end,
      },
      build_server = { enabled = false },
    })
    xcode.set_mcp(open_transport)
    local original_discover_for_picker = ctx.workspace.discover
    ctx.workspace.discover = function()
      return { first_path, second_path }
    end
    state.reset()
    local queued_workspace_errors = {}
    ctx.workspace.require_selected(function(_, err)
      table.insert(queued_workspace_errors, err)
    end)
    ctx.workspace.require_selected(function(_, err)
      table.insert(queued_workspace_errors, err)
    end)
    wait_for(function()
      return #queued_workspace_errors == 2
    end)
    assert(
      queued_workspace_errors[1].code == "selection_failed" and queued_workspace_errors[2].code == "selection_failed",
      "picker failures drain the workspace discovery queue"
    )
    ctx.workspace.discover = original_discover_for_picker
    config.setup({ notify = false, build_server = { enabled = false } })
    xcode.set_mcp(ctx.transport)
    state.set_workspace({ id = "workspace-test", path = ctx.workspace_path, scheme = "App" })
  end

  do
    local console = require("xcode.runtime.console")
    local scratch = require("xcode.ui.scratch")
    local requests = {}
    local request_count = 0
    local console_transport = {
      call = function(name, _, callback)
        if name == "GetConsoleOutput" then
          request_count = request_count + 1
          requests[request_count] = callback
        else
          callback({}, nil)
        end
      end,
    }
    xcode.set_mcp(console_transport)
    state.set_workspace({ id = "workspace-test", path = ctx.workspace_path, scheme = "App" })
    state.set_run({ running = true, launch_session_reference = "console-session" })
    scratch.open("xcode.console", "Xcode Console", { "before" })

    assert(console.start_polling({ refresh_interval_sec = 0.01 }), "polling starts for timeout test")
    wait_for(function()
      return requests[1] ~= nil
    end)
    console.stop_polling()
    assert(not console.is_polling(), "polling_timeout_stops clears the timer")
    assert(
      not console.start_polling({ refresh_interval_sec = 0.01 }),
      "polling cannot restart before a late request completes"
    )
    local busy_show
    console.show(function(result, err)
      busy_show = { result = result, error = err }
    end)
    wait_for(function()
      return busy_show ~= nil
    end)
    assert(busy_show.error.code == "operation_in_flight", "manual console refresh reports a busy request")
    requests[1]({ units = { { content = "late refresh" } } }, nil)
    vim.wait(50)
    local console_lines = vim.api.nvim_buf_get_lines(scratch.find("xcode.console"), 0, -1, false)
    assert(console_lines[1] == "before", "stopping_polling_ignores_late_refresh")
    assert(request_count == 1, "stopping_polling_ignores_late_refresh makes no extra request")

    assert(console.start_polling({ refresh_interval_sec = 0.01 }), "explicit polling restart is allowed")
    wait_for(function()
      return requests[2] ~= nil
    end)
    requests[2](nil, {
      message = "GetConsoleOutput timed out",
      timeout = true,
      operation_may_still_be_running = true,
    })
    wait_for(function()
      return not console.is_polling()
    end)
    assert(request_count == 2, "polling_timeout_stops does not overlap requests")

    assert(console.start_polling({ refresh_interval_sec = 1 }), "polling can be explicitly restarted after timeout")
    local refresh_started = console.refresh_open({ refresh_interval_sec = 1 })
    assert(refresh_started == true, "manual refresh starts when polling is idle")
    assert(console.refresh_open({ refresh_interval_sec = 1 }) == false, "manual_refresh_serializes_polling")
    wait_for(function()
      return requests[3] ~= nil
    end)
    requests[3]({ units = { { content = "manual refresh" } } }, nil)
    wait_for(function()
      return console.is_polling()
    end)
    console.stop_polling()
    scratch.close("xcode.console")
    xcode.set_mcp(ctx.transport)
    state.set_workspace({ id = "workspace-test", path = ctx.workspace_path, scheme = "App" })
  end

  local active_operation, operation_error = state.begin_operation("build", state.context_snapshot())
  assert(active_operation ~= nil and operation_error == nil, "state starts an owned operation")
  local duplicate_operation, duplicate_error = state.begin_operation("build", state.context_snapshot())
  assert(duplicate_operation == nil, "duplicate operation is rejected")
  assert(duplicate_error.code == "operation_in_flight", "duplicate operation has a stable error code")
  state.finish_operation("build", active_operation, { phase = "completed" })

  local uncertain_operation = state.begin_operation("build", state.context_snapshot())
  state.finish_operation("build", uncertain_operation, { phase = "uncertain", uncertain = true })
  local reconciled, reconcile_error = state.reconcile_operation("build", uncertain_operation.id)
  assert(reconciled and reconcile_error == nil, "uncertain operations can be explicitly reconciled")
  assert(state.operation("build") == nil, "reconciliation clears only the selected operation")

  local command_operation = state.begin_operation("build", state.context_snapshot())
  state.finish_operation("build", command_operation, { phase = "uncertain", uncertain = true })
  vim.cmd("XcodeReconcileOperation! build")
  assert(state.operation("build") == nil, "reconcile command clears an uncertain operation")

  local old_context = state.context_snapshot()
  local other_project = ctx.fixture .. "/Other.xcodeproj"
  vim.fn.mkdir(other_project, "p")
  state.set_workspace({ id = "other-workspace", path = other_project, scheme = "Other" })
  assert(not state.matches_context(old_context), "context changes invalidate old operation context")
  state.set_workspace({
    id = "workspace-test",
    path = ctx.workspace_path,
    scheme = "App",
    destination = "iPhone 17 Pro",
  })

  do
    local operation = state.begin_operation("build", state.context_snapshot())
    local original_context = vim.deepcopy(operation.context)
    state.set_test_plan_cache({ active = "AppTests", active_item = { path = ctx.fixture .. "/AppTests.xctestplan" } })
    assert(state.operation("build") ~= nil, "test-plan discovery does not clear unrelated operations")
    assert(
      vim.deep_equal(state.operation("build").context, original_context),
      "test-plan discovery does not rewrite unrelated operation contexts"
    )
    state.finish_operation("build", operation, { phase = "completed" })
  end

  do
    local old_plan_path = ctx.fixture .. "/Plans/OldPlan.xctestplan"
    local new_plan_path = ctx.fixture .. "/Plans/NewPlan.xctestplan"
    local plan_transport = {
      call = function(name, _, callback)
        if name == "XcodeListTestPlans" then
          callback({
            activeTestPlanName = "Plan",
            testPlans = { { name = "Plan", path = new_plan_path } },
          }, nil)
        else
          callback({}, nil)
        end
      end,
    }
    xcode.set_mcp(plan_transport)
    state.reset()
    local plan_workspace = {
      id = "workspace-test",
      path = ctx.workspace_path,
      scheme = "App",
      destination = "iPhone 17 Pro",
    }
    state.set_workspace(plan_workspace)
    state.update({
      last_tests = {
        items = { { targetName = "Tests", testIdentifier = "Tests/old" } },
        context = {
          workspace_id = plan_workspace.id,
          workspace_path = plan_workspace.path,
          scheme = plan_workspace.scheme,
          destination = plan_workspace.destination,
          test_plan = "Plan",
          test_plan_path = old_plan_path,
        },
      },
      last_test_plans = {
        active = "Plan",
        active_item = { path = old_plan_path },
        context = {
          workspace_key = state.workspace_key(plan_workspace),
          scheme = plan_workspace.scheme,
        },
      },
    })
    local listed_plans
    ctx.test_plans.list(function(items, err)
      listed_plans = { items = items, error = err }
    end)
    wait_for(function()
      return listed_plans ~= nil
    end)
    assert(listed_plans.error == nil, vim.inspect(listed_plans.error))
    assert(#listed_plans.items == 1 and listed_plans.items[1].name == "Plan", "same-name plan refresh is listed")
    assert(state.get().last_tests == nil, "same-name plan path changes invalidate test results")

    state.set_test_plan_cache({
      items = {
        { name = "Plan", path = ctx.fixture .. "/Plans/Plan.xctestplan" },
        { name = "OtherPlan", path = ctx.fixture .. "/Plans/OtherPlan.xctestplan" },
      },
      active = "OtherPlan",
    })
    local switched_plan
    ctx.test_plans.switch("Plan.xctestplan", function(result, err)
      switched_plan = { result = result, error = err }
    end)
    wait_for(function()
      return switched_plan ~= nil
    end)
    assert(switched_plan.error == nil, vim.inspect(switched_plan.error))
    local plan_items = state.get().last_test_plans.items
    assert(plan_items[1].active and not plan_items[2].active, "test plan path matching respects suffix boundaries")
    xcode.set_mcp(ctx.transport)
    state.set_workspace({ id = "workspace-test", path = ctx.workspace_path, scheme = "App" })
  end

  do
    state.reset()
    state.set_workspace({ id = "workspace-test", path = ctx.workspace_path, scheme = "App" })
    local old_operation = state.begin_operation("run", state.context_snapshot())
    state.reset()
    state.set_workspace({ id = "workspace-test", path = ctx.workspace_path, scheme = "App" })
    local new_operation = state.begin_operation("run", state.context_snapshot())
    assert(old_operation.id ~= new_operation.id, "operation ids stay unique across state resets")
    state.finish_operation("run", old_operation, { phase = "completed" })
    assert(state.operation("run").id == new_operation.id, "late operation completion cannot finish a replacement")
    state.finish_operation("run", new_operation, { phase = "completed" })
  end

  do
    state.reset()
    for index = 1, 40 do
      state.set_workspace({
        id = "history-" .. index,
        path = ctx.workspace_path,
        scheme = "App",
      })
      local operation = state.begin_operation("history", state.context_snapshot())
      assert(operation ~= nil, "state history creates an operation")
      state.set_workspace({
        id = "history-next-" .. index,
        path = ctx.workspace_path,
        scheme = "App",
      })
    end
    assert(#state.get().stale_operations <= 32, "stale operation history is bounded")
    local lightweight_status = state.status({ details = false })
    assert(lightweight_status.last_schemes == nil, "lightweight status omits large list caches")
    assert(lightweight_status.last_destinations == nil, "lightweight status omits destination caches")
    state.update({ last_schemes = { items = { { name = "App" } } } })
    local public_status = xcode.status()
    assert(public_status.last_schemes == nil, "xcode.status is compact by default")
    assert(xcode.status({ details = true }).last_schemes ~= nil, "xcode.status exposes details on request")
    state.reset()
    state.set_workspace({ id = "workspace-test", path = ctx.workspace_path, scheme = "App" })
  end

  do
    local pending_plan
    local run_some_calls = 0
    local run_all_calls = 0
    local ownership_transport = {
      call = function(name, _, callback)
        if name == "XcodeListTestPlans" then
          pending_plan = callback
        elseif name == "RunSomeTests" then
          run_some_calls = run_some_calls + 1
          callback(ctx.response(name), nil)
        elseif name == "RunAllTests" then
          run_all_calls = run_all_calls + 1
          callback(ctx.response(name), nil)
        else
          callback(ctx.response(name), nil)
        end
      end,
    }
    xcode.set_mcp(ownership_transport)
    state.reset()
    local ownership_workspace = {
      id = "workspace-test",
      path = ctx.workspace_path,
      scheme = "App",
      destination = "iPhone 17 Pro",
    }
    state.set_workspace(ownership_workspace)
    local cached_items = {
      { targetName = "Tests", testIdentifier = "Tests/testOne", isEnabled = true },
    }
    state.update({
      last_tests = { items = cached_items },
      last_test_plans = {
        active = "OldPlan",
        active_item = { path = ctx.fixture .. "/OldPlan.xctestplan" },
        context = { workspace_key = state.workspace_key(ownership_workspace), scheme = "Old" },
      },
    })
    local unrelated_operation = state.begin_operation("build", state.context_snapshot())
    local selected_result
    test.some("Tests/testOne", function(result, err)
      selected_result = { result = result, error = err }
    end)
    assert(pending_plan ~= nil, "selected test run waits for test-plan discovery")
    assert(state.operation("build") ~= nil, "test-plan discovery preserves unrelated operations")
    state.set_test_plan_cache({
      active = "ChangedPlan",
      active_item = { path = ctx.fixture .. "/ChangedPlan.xctestplan" },
    })
    assert(state.operation("build") ~= nil, "test-plan refresh does not clear the operation owner")
    pending_plan({
      activeTestPlanName = "ChangedPlan",
      testPlans = { { name = "ChangedPlan", path = ctx.fixture .. "/ChangedPlan.xctestplan" } },
    }, nil)
    wait_for(function()
      return selected_result ~= nil
    end)
    assert(selected_result.error == nil, vim.inspect(selected_result.error))
    assert(run_some_calls == 1, "test-plan refresh preserves the selected test operation")
    state.finish_operation("build", unrelated_operation, { phase = "completed" })

    pending_plan = nil
    state.update({
      last_tests = { items = cached_items },
      last_test_plans = {
        active = "OldAllPlan",
        active_item = { path = ctx.fixture .. "/OldAllPlan.xctestplan" },
        context = { workspace_key = state.workspace_key(ownership_workspace), scheme = "Old" },
      },
    })
    local all_result
    test.all(function(result, err)
      all_result = { result = result, error = err }
    end)
    assert(pending_plan ~= nil, "all test run waits for test-plan discovery")
    pending_plan({
      activeTestPlanName = "NewAllPlan",
      testPlans = { { name = "NewAllPlan", path = ctx.fixture .. "/NewAllPlan.xctestplan" } },
    }, nil)
    wait_for(function()
      return all_result ~= nil
    end)
    assert(all_result.error == nil, vim.inspect(all_result.error))
    assert(run_all_calls == 1, "test-plan refresh preserves the all-tests operation")

    pending_plan = nil
    state.update({
      last_test_plans = {
        active = "OldCancelledPlan",
        active_item = { path = ctx.fixture .. "/OldCancelledPlan.xctestplan" },
        context = { workspace_key = state.workspace_key(ownership_workspace), scheme = "Old" },
      },
    })
    local cancelled_result
    test.all(function(result, err)
      cancelled_result = { result = result, error = err }
    end)
    assert(pending_plan ~= nil, "cancelled test run waits for test-plan discovery")
    local cancelled_operation = state.operation("test")
    assert(cancelled_operation ~= nil, "cancelled test run has an owned operation")
    state.finish_operation("test", cancelled_operation, { phase = "cancelled" })
    pending_plan({
      activeTestPlanName = "CancelledPlan",
      testPlans = { { name = "CancelledPlan", path = ctx.fixture .. "/CancelledPlan.xctestplan" } },
    }, nil)
    wait_for(function()
      return cancelled_result ~= nil
    end)
    assert(cancelled_result.error.stale == true, "cancelled test operation is still rejected")
    assert(run_all_calls == 1, "cancelled test operation does not dispatch a run")
    xcode.set_mcp(ctx.transport)
    state.set_workspace({ id = "workspace-test", path = ctx.workspace_path, scheme = "App" })
  end

  do
    local calls = {}
    local unavailable_transport = {
      dispatch_provenance = true,
      call = function(name, _, callback)
        calls[name] = (calls[name] or 0) + 1
        callback(nil, {
          message = "MCP connection unavailable",
          dispatched = false,
          dispatch_state = "not_started",
          pre_dispatch = true,
        })
      end,
    }
    xcode.set_mcp(unavailable_transport)
    state.reset()
    state.set_workspace({
      id = "workspace-test",
      path = ctx.workspace_path,
      scheme = "App",
      destination = "iPhone 17 Pro",
    })

    local function assert_retryable(label, operation_name, start)
      local first
      start(function(_, err)
        first = err
      end)
      wait_for(function()
        return first ~= nil
      end)
      assert(first.dispatched == false, label .. " records pre-dispatch failure")
      assert(not first.operation_may_still_be_running, label .. " does not become uncertain")
      assert(state.operation(operation_name) == nil, label .. " finishes its failed operation")

      local second
      start(function(_, err)
        second = err
      end)
      wait_for(function()
        return second ~= nil
      end)
      assert(second.code ~= "operation_in_flight", label .. " permits a retry")
      assert(state.operation(operation_name) == nil, label .. " leaves no retry guard")
    end

    assert_retryable("build connection failure", "build", function(callback)
      ctx.build.build(callback)
    end)
    assert(calls.BuildProject == 2, "build retries after a pre-dispatch connection failure")

    assert_retryable("run connection failure", "run", function(callback)
      xcode.run(callback)
    end)
    assert(calls.RunProject == 2, "run retries after a pre-dispatch connection failure")

    assert_retryable("test connection failure", "test", function(callback)
      test.all(callback)
    end)
    assert(calls.XcodeListTestPlans == 2, "test retries plan discovery after a pre-dispatch failure")
    assert(calls.RunAllTests == nil, "test does not dispatch when plan discovery is unavailable")

    assert_retryable("preview connection failure", "preview", function(callback)
      ctx.preview.render(ctx.source, {}, callback)
    end)
    assert(calls.RenderPreview == 2, "preview retries after a pre-dispatch connection failure")

    assert_retryable("device connection failure", "device", function(callback)
      device.start(callback)
    end)
    assert(calls.DeviceInteractionStartWorkspaceSession == 2, "device retries after a pre-dispatch connection failure")

    xcode.set_mcp(ctx.transport)
    state.set_workspace({ id = "workspace-test", path = ctx.workspace_path, scheme = "App" })
  end

  local disconnected_callback
  local disconnect_handler
  local disconnected_transport = {
    call = function(_, _, callback)
      disconnected_callback = callback
    end,
    set_disconnect_handler = function(callback)
      disconnect_handler = callback
    end,
  }
  ctx.xcode.set_mcp(disconnected_transport)
  state.set_workspace({
    id = "workspace-test",
    path = ctx.workspace_path,
    scheme = "App",
    destination = "iPhone 17 Pro",
  })
  local disconnected_build
  ctx.build.build(function(result, err)
    disconnected_build = { result = result, error = err }
  end)
  assert(disconnected_callback ~= nil and disconnect_handler ~= nil, "build request is owned by the MCP transport")
  disconnect_handler({ message = "mcpbridge exited with code 1" })
  wait_for(function()
    return disconnected_build ~= nil
  end)
  assert(disconnected_build.error.operation_may_still_be_running, "disconnect reports uncertain build state")
  ctx.xcode.set_mcp(ctx.transport)
  state.set_workspace({
    id = "workspace-test",
    path = ctx.workspace_path,
    scheme = "App",
    destination = "iPhone 17 Pro",
  })

  local build_log = ctx.xcode_temp .. "/full-build.log"
  vim.fn.writefile({ "full build log" }, build_log)
  local collected = artifacts.collect({
    fullLogPath = build_log,
    xcresultBundlePath = ctx.fixture .. "/Results.xcresult",
  })
  assert(collected.full_log_path == vim.fs.normalize(build_log), "artifact paths are exposed safely")
  assert(collected.xcresult_bundle_path ~= nil, "xcresult bundle paths are exposed")
  local log_lines, log_error = artifacts.read(build_log)
  assert(log_error == nil and log_lines[1] == "full build log", "file-backed artifacts can be read")
  assert(artifacts.safe_path("/etc/passwd") == nil, "artifact reads reject unrelated paths")
  local unrelated_artifact = ctx.fixture .. "/unrelated-output.txt"
  vim.fn.writefile({ "not an Xcode artifact" }, unrelated_artifact)
  assert(artifacts.safe_path(unrelated_artifact) == nil, "rejects_unrelated_temp_file")
  assert(artifacts.safe_path(ctx.root .. "/.git/config") == nil, "rejects_project_metadata_as_artifact")
  local known_artifact = ctx.fixture .. "/Build/full-build.log"
  vim.fn.mkdir(ctx.fixture .. "/Build", "p")
  vim.fn.writefile({ "known artifact" }, known_artifact)
  assert(
    artifacts.safe_path(known_artifact, "full_log_path") == vim.fs.normalize(known_artifact),
    "accepts_known_xcode_artifact"
  )
  local opaque_artifact =
    vim.fs.joinpath(ctx.action_artifact_root, "GetTestList", "9F1C2A7E-4B6D-48F0-AB31-7D8E5C2F9A64")
  vim.fn.writefile({ "TEST_IDENTIFIER: Tests/opaque" }, opaque_artifact)
  equal(
    artifacts.safe_path(opaque_artifact, "full_test_list_path"),
    vim.fs.normalize(opaque_artifact),
    "accepts opaque Xcode ActionArtifacts filenames"
  )
  local opaque_lines, opaque_error = artifacts.read(opaque_artifact, { kind = "full_test_list_path" })
  assert(opaque_error == nil and opaque_lines[1] == "TEST_IDENTIFIER: Tests/opaque", "reads opaque Xcode artifacts")
  local symlink_artifact = ctx.fixture .. "/Build/full-summary.txt"
  vim.fn.system({ "ln", "-s", "/etc/passwd", symlink_artifact })
  assert(artifacts.safe_path(symlink_artifact, "full_summary_path") == nil, "rejects_artifact_symlink_outside_root")

  do
    local scheme = require("xcode.project.scheme")
    local destination = require("xcode.project.destination")
    local test_plans = require("xcode.testing.plans")
    local list_requests = {}
    local list_transport = {
      call = function(name, _, callback)
        if name == "XcodeListWorkspaces" then
          list_requests[name] = list_requests[name] or {}
          table.insert(list_requests[name], callback)
        elseif name == "XcodeListSchemes" then
          list_requests[name] = list_requests[name] or {}
          table.insert(list_requests[name], callback)
        elseif name == "XcodeListRunDestinations" then
          list_requests[name] = list_requests[name] or {}
          table.insert(list_requests[name], callback)
        elseif name == "XcodeListTestPlans" then
          list_requests[name] = list_requests[name] or {}
          table.insert(list_requests[name], callback)
        else
          callback({}, nil)
        end
      end,
    }
    local function assert_latest_list(module, tool, first, second, cache_key, label)
      local first_result
      local second_result
      module.list(function(items, err)
        first_result = { items = items, error = err }
      end)
      module.list(function(items, err)
        second_result = { items = items, error = err }
      end)
      assert(#list_requests[tool] == 2, label .. " queues two list requests")
      list_requests[tool][2](second, nil)
      list_requests[tool][1](first, nil)
      wait_for(function()
        return first_result ~= nil and second_result ~= nil
      end)
      assert(first_result.error.stale == true, label .. " rejects the stale response")
      assert(second_result.error == nil, label .. " accepts the current response")
      assert(state.get()[cache_key] ~= nil, label .. " caches the current response")
      list_requests[tool] = nil
    end

    xcode.set_mcp(list_transport)
    state.set_workspace({ id = "workspace-test", path = ctx.workspace_path, scheme = "App" })
    assert_latest_list(
      require("xcode.project.workspace"),
      "XcodeListWorkspaces",
      { workspaces = { { workspaceIdentifier = "old", workspacePath = "/tmp/Old.xcworkspace" } } },
      { workspaces = { { workspaceIdentifier = "new", workspacePath = "/tmp/New.xcworkspace" } } },
      "last_workspaces",
      "workspace list"
    )
    assert(state.get().last_workspaces[1].id == "new", "workspace list keeps the newest cache")
    assert_latest_list(
      scheme,
      "XcodeListSchemes",
      { schemes = { { name = "Old" } } },
      { schemes = { { name = "New" } } },
      "last_schemes",
      "scheme list"
    )
    assert(state.get().last_schemes.items[1].name == "New", "scheme list keeps the newest cache")
    assert_latest_list(
      destination,
      "XcodeListRunDestinations",
      { destinations = { { displayTitle = "Old" } } },
      { destinations = { { displayTitle = "New" } } },
      "last_destinations",
      "destination list"
    )
    assert(state.get().last_destinations.items[1].displayTitle == "New", "destination list keeps the newest cache")
    assert_latest_list(
      test_plans,
      "XcodeListTestPlans",
      { testPlans = { { name = "Old" } }, activeTestPlanName = "Old" },
      { testPlans = { { name = "New" } }, activeTestPlanName = "New" },
      "last_test_plans",
      "test-plan list"
    )
    assert(state.get().last_test_plans.items[1].name == "New", "test-plan list keeps the newest cache")
    xcode.set_mcp(ctx.transport)
    state.set_workspace({ id = "workspace-test", path = ctx.workspace_path, scheme = "App" })
  end

  do
    local scheme = require("xcode.project.scheme")
    local destination = require("xcode.project.destination")
    local test_plans = require("xcode.testing.plans")
    local switch_requests = {}
    local switch_transport = {
      call = function(name, args, callback)
        if name == "XcodeSwitchScheme" or name == "XcodeSwitchRunDestination" or name == "XcodeSwitchTestPlan" then
          switch_requests[name] = switch_requests[name] or {}
          table.insert(switch_requests[name], { args = args, callback = callback })
        else
          callback({}, nil)
        end
      end,
    }
    local function assert_serialized_switch(module, tool, first_value, second_value, first_result, second_result, label)
      local first_callback
      local second_callback
      module.switch(first_value, function(result, err)
        first_callback = { result = result, error = err }
      end)
      module.switch(second_value, function(result, err)
        second_callback = { result = result, error = err }
      end)
      assert(#switch_requests[tool] == 1, label .. " does not dispatch concurrent mutations")
      switch_requests[tool][1].callback(first_result, nil)
      wait_for(function()
        return #switch_requests[tool] == 2 and first_callback ~= nil
      end)
      assert(first_callback.error.stale == true, label .. " rejects the superseded mutation")
      switch_requests[tool][2].callback(second_result, nil)
      wait_for(function()
        return second_callback ~= nil
      end)
      assert(second_callback.error == nil, label .. " completes the newest mutation")
      switch_requests[tool] = nil
    end

    xcode.set_mcp(switch_transport)
    state.reset()
    state.set_workspace({ id = "workspace-test", path = ctx.workspace_path, scheme = "App" })
    assert_serialized_switch(
      scheme,
      "XcodeSwitchScheme",
      "OldScheme",
      "NewScheme",
      { activeSchemeName = "OldScheme" },
      { activeSchemeName = "NewScheme" },
      "scheme switch"
    )
    assert(state.get().workspace.scheme == "NewScheme", "scheme switch leaves Xcode on the newest choice")
    assert_serialized_switch(
      destination,
      "XcodeSwitchRunDestination",
      "Old Destination",
      "New Destination",
      { activeDestinationDisplayTitle = "Old Destination" },
      { activeDestinationDisplayTitle = "New Destination" },
      "destination switch"
    )
    assert(
      state.get().workspace.destination == "New Destination",
      "destination switch leaves Xcode on the newest choice"
    )
    assert_serialized_switch(
      test_plans,
      "XcodeSwitchTestPlan",
      "OldPlan",
      "NewPlan",
      { activeTestPlanName = "OldPlan" },
      { activeTestPlanName = "NewPlan" },
      "test-plan switch"
    )
    assert(state.get().last_test_plans.active == "NewPlan", "test-plan switch leaves the newest plan active")
    xcode.set_mcp(ctx.transport)
    state.set_workspace({ id = "workspace-test", path = ctx.workspace_path, scheme = "App" })
  end

  do
    local scheme = require("xcode.project.scheme")
    local missing_scheme_transport = {
      call = function(name, _, callback)
        if name == "XcodeListSchemes" then
          callback({
            activeSchemeName = "App",
            schemes = { { name = "App" } },
            fullSchemeListPath = vim.fs.joinpath(
              ctx.action_artifact_root,
              "XcodeListSchemes",
              "missing-scheme-list.txt"
            ),
          }, nil)
        else
          callback({}, nil)
        end
      end,
    }
    xcode.set_mcp(missing_scheme_transport)
    state.set_workspace({ id = "workspace-test", path = ctx.workspace_path, scheme = "App" })
    local listed_schemes
    scheme.list(function(items, err)
      listed_schemes = { items = items, error = err }
    end)
    wait_for(function()
      return listed_schemes ~= nil
    end)
    assert(listed_schemes.error == nil, vim.inspect(listed_schemes.error))
    assert(
      #listed_schemes.items == 1 and listed_schemes.items[1].name == "App",
      "inline schemes survive artifact errors"
    )
    assert(state.get().last_schemes.artifact_error ~= nil, "scheme list preserves file-backed artifact errors")
    xcode.set_mcp(ctx.transport)
    state.set_workspace({ id = "workspace-test", path = ctx.workspace_path, scheme = "App" })
  end

  do
    vim.fn.setqflist({}, " ", {
      title = "User Diagnostics",
      items = { { filename = ctx.source, lnum = 2, col = 1, text = "user issue" } },
      context = { owner = "user" },
    })
    assert(quickfix.set({ { filename = ctx.source, lnum = 3, text = "Xcode issue" } }, "Xcode", false))
    assert(quickfix.clear(false), "preserves_existing_quickfix_list clears its own display")
    local restored = vim.fn.getqflist({ id = 0, title = 1, context = 1, items = 1 })
    assert(
      restored.title == "User Diagnostics"
        and restored.context.owner == "user"
        and restored.items[1].text == "user issue",
      "preserves_existing_quickfix_list"
    )

    assert(quickfix.set({ { filename = ctx.source, lnum = 4, text = "plugin issue" } }, "Xcode", false))
    local plugin_list = vim.fn.getqflist({ id = 0, title = 1, context = 1, items = 1 })
    vim.fn.setqflist({}, "r", {
      id = plugin_list.id,
      title = "User Replacement",
      items = { { filename = ctx.source, lnum = 5, text = "user replacement" } },
      context = { owner = "user" },
    })
    assert(
      quickfix.set({ { filename = ctx.source, lnum = 6, text = "must not replace" } }, "Xcode", false) == false,
      "does_not_clear_user_modified_list refuses a replacement"
    )
    assert(quickfix.clear(true) == false, "does_not_clear_user_modified_list refuses a clear")
    local user_replacement = vim.fn.getqflist({ id = 0, title = 1, context = 1, items = 1 })
    assert(
      user_replacement.context.owner == "user" and user_replacement.items[1].text == "user replacement",
      "user quickfix content remains intact"
    )
  end

  local issue_analysis = quickfix.analyze({
    issues = {
      { description = "project issue" },
      { filePath = ctx.source, description = "file issue" },
    },
  })
  assert(#issue_analysis.items == 2, "message-only diagnostics are retained")
  assert(issue_analysis.items[1].filename == nil, "project diagnostics remain project-level")
  assert(issue_analysis.items[2].filename ~= nil, "file diagnostics retain their file")
  local text_analysis = quickfix.analyze({ content = ctx.source .. ":2: warning: text issue" })
  assert(#text_analysis.items == 1 and text_analysis.items[1].type == "W", "formatted diagnostics are parsed")

  local settings
  targets.get_build_settings("App", function(result, err)
    settings = { result = result, error = err }
  end)
  wait_for(function()
    return settings ~= nil
  end)
  assert(settings.error == nil, vim.inspect(settings.error))
  local settings_call = ctx.calls[#ctx.calls]
  assert(settings_call.name == "GetTargetBuildSettings", "target settings tool is called")
  assert(
    settings_call.args.workspaceIdentifier == "workspace-test",
    "target settings use the headless workspace context"
  )
  assert(settings_call.args.targetName == "App", "target settings use the target name")

  local shown_settings
  targets.show_build_settings("App", function(result, err)
    shown_settings = { result = result, error = err }
  end)
  wait_for(function()
    return shown_settings ~= nil
  end)
  assert(shown_settings.error == nil, vim.inspect(shown_settings.error))
  local settings_buffer = require("xcode.ui.scratch").find("xcode.target_build_settings")
  assert(settings_buffer ~= nil, "target settings open a scratch buffer")
  local settings_text = table.concat(vim.api.nvim_buf_get_lines(settings_buffer, 0, -1, false), "\n")
  assert(settings_text:find("SWIFT_VERSION", 1, true), "array build settings display macro names")
  assert(settings_text:find("6.0", 1, true), "array build settings display evaluated values")
  scratch.close("xcode.target_build_settings")

  local updated
  targets.update_build_setting("App", "SWIFT_VERSION", "6.0", function(result, err)
    updated = { result = result, error = err }
  end)
  wait_for(function()
    return updated ~= nil
  end)
  assert(updated.error == nil, vim.inspect(updated.error))
  assert(
    ctx.calls[#ctx.calls].args.buildSettingName == "SWIFT_VERSION",
    "target setting updates use documented arguments"
  )
  assert(ctx.calls[#ctx.calls].args.buildSettingValue == "6.0", "target setting value is forwarded")

  local flags
  targets.get_file_compiler_flags("App", ctx.source, function(result, err)
    flags = { result = result, error = err }
  end)
  wait_for(function()
    return flags ~= nil
  end)
  assert(flags.error == nil, vim.inspect(flags.error))
  assert(
    ctx.calls[#ctx.calls].args.filePath == "App/Sources/ContentView.swift",
    "file compiler flags use project-relative paths"
  )

  local updated_flags
  targets.update_file_compiler_flags("App", ctx.source, "-DDEBUG", function(result, err)
    updated_flags = { result = result, error = err }
  end)
  wait_for(function()
    return updated_flags ~= nil
  end)
  assert(updated_flags.error == nil, vim.inspect(updated_flags.error))
  assert(
    ctx.calls[#ctx.calls].args.compilerFlags == "-DDEBUG",
    "file compiler flags updates accept shorthand arguments"
  )

  local issues
  diagnostics.refresh(ctx.source, function(result, err)
    issues = { result = result, error = err }
  end)
  wait_for(function()
    return issues ~= nil
  end)
  assert(issues.error == nil, vim.inspect(issues.error))
  assert(issues.result.items[1].type == "W", "current-file issues are parsed")
  assert(ctx.calls[#ctx.calls].name == "XcodeRefreshCodeIssuesInFile", "current-file issues use the headless tool")

  local outside_issues
  local issue_calls_before = ctx.call_count("XcodeRefreshCodeIssuesInFile")
  diagnostics.refresh("/etc/passwd", function(result, err)
    outside_issues = { result = result, error = err }
  end)
  assert(outside_issues.error.code == "outside_project", "outside diagnostics are rejected")
  assert(ctx.call_count("XcodeRefreshCodeIssuesInFile") == issue_calls_before, "outside diagnostics do not call MCP")

  do
    vim.api.nvim_set_current_buf(vim.api.nvim_create_buf(false, true))
    vim.api.nvim_buf_set_name(0, "/tmp/xcode-mcp-unrelated.swift")
    local explicit_issues
    diagnostics.refresh(ctx.source, function(result, err)
      explicit_issues = { result = result, error = err }
    end)
    wait_for(function()
      return explicit_issues ~= nil
    end)
    assert(explicit_issues.error == nil, vim.inspect(explicit_issues.error))
    assert(
      ctx.calls[#ctx.calls].args.filePath == "App/Sources/ContentView.swift",
      "explicit diagnostics ignore an unrelated current buffer"
    )

    local preview = require("xcode.runtime.preview")
    local preview_calls_before = ctx.call_count("RenderPreview")
    local outside_preview
    preview.render("/tmp/xcode-mcp-unrelated.swift", {}, function(result, err)
      outside_preview = { result = result, error = err }
    end)
    assert(
      outside_preview ~= nil and outside_preview.error.code == "outside_project",
      "outside preview sources are rejected"
    )
    assert(ctx.call_count("RenderPreview") == preview_calls_before, "outside preview sources do not call MCP")
  end

  do
    state.reset()
    config.setup({
      mcp = ctx.transport,
      project = ctx.workspace_path,
      notify = false,
      quickfix = { open_on_error = false },
      build_server = { enabled = false },
    })
    local no_workspace_flags
    targets.get_file_compiler_flags("App", ctx.source, function(result, err)
      no_workspace_flags = { result = result, error = err }
    end)
    wait_for(function()
      return no_workspace_flags ~= nil
    end)
    assert(no_workspace_flags.error == nil, vim.inspect(no_workspace_flags.error))
    assert(
      ctx.calls[#ctx.calls].args.filePath == "App/Sources/ContentView.swift",
      "compiler flags select a workspace before making paths relative"
    )
    ctx.setup_transport()
    state.set_workspace({ id = "workspace-test", path = ctx.workspace_path, scheme = "App" })
  end

  local console = require("xcode.runtime.console")
  local scratch = require("xcode.ui.scratch")
  state.set_run({ running = true, launch_session_reference = "device-console-session" })
  scratch.open("xcode.console", "Xcode Console", { "polling" })
  assert(console.start_polling({ refresh_interval_sec = 0.01 }), "console polling starts for an open launch")
  assert(console.is_polling(), "console polling owns a timer")
  console.stop_polling()
  assert(not console.is_polling(), "console polling stops cleanly")
  scratch.close("xcode.console")
  state.set_run({ running = false })

  local definitions = actions.list()
  assert(#definitions > 0, "canonical action registry is populated")
  for _, definition in ipairs(definitions) do
    assert(type(definition.id) == "string" and type(definition.description) == "string", "actions have stable metadata")
    assert(
      type(definition.category) == "string" and type(definition.callback) == "function",
      "actions have categories and callbacks"
    )
    assert(type(definition.tools) == "table" and #definition.tools > 0, "actions declare MCP capabilities")
    equal(definition.tool, definition.tools[1], "primary action tool is derived from capabilities")
  end

  do
    local capability_transport = {
      capabilities = { OtherTool = true },
      call = function(_, _, callback)
        callback({}, nil)
      end,
    }
    xcode.set_mcp(capability_transport)
    state.set_workspace({ id = "workspace-test", path = ctx.workspace_path, scheme = "App" })
    local missing_available, missing_reason = actions.is_available("build.run")
    assert(not missing_available and missing_reason ~= nil, "state-valid actions reject absent discovered tools")

    xcode.set_mcp({ call = capability_transport.call })
    state.set_workspace({ id = "workspace-test", path = ctx.workspace_path, scheme = "App" })
    assert(actions.is_available("build.run"), "actions stay optimistic before capability discovery")

    xcode.set_mcp({
      capabilities = { BuildProject = true },
      call = capability_transport.call,
    })
    state.set_workspace({ id = "workspace-test", path = ctx.workspace_path, scheme = "App" })
    assert(actions.is_available("build.run"), "supported action capabilities are available")

    xcode.set_mcp({
      capabilities = {
        XcodeListTestPlans = true,
        GetTestList = true,
      },
      call = capability_transport.call,
    })
    state.set_workspace({ id = "workspace-test", path = ctx.workspace_path, scheme = "App" })
    assert(not actions.is_available("test.cursor"), "composite actions require every underlying capability")

    ctx.setup_transport()
    state.set_workspace({ id = "workspace-test", path = ctx.workspace_path, scheme = "App" })

    local tool_list_transport = {
      tools = {
        { name = "BuildProject" },
        { name = "GetBuildLog" },
      },
      call = capability_transport.call,
    }
    xcode.set_mcp(tool_list_transport)
    state.set_workspace({ id = "workspace-test", path = ctx.workspace_path, scheme = "App" })
    equal(mcp.supports("BuildProject"), true, "custom transport tool metadata is a capability")
    assert(actions.is_available("build.run"), "actions accept custom transport tool metadata")
    ctx.setup_transport()
    state.set_workspace({ id = "workspace-test", path = ctx.workspace_path, scheme = "App" })
  end

  do
    local action_path = vim.fs.normalize(vim.fn.fnamemodify(ctx.fixture .. "/Action.xcodeproj", ":p"))
    vim.fn.mkdir(action_path, "p")
    local action_transport = {
      call = function(name, args, callback)
        if name == "XcodeListWorkspaces" then
          callback({ workspaces = {} }, nil)
        elseif name == "XcodeOpenWorkspace" then
          callback({ workspaceIdentifier = "action-workspace", workspacePath = args.path }, nil)
        else
          callback({}, nil)
        end
      end,
    }
    xcode.set_mcp(action_transport)
    config.setup({ project = action_path, notify = false, build_server = { enabled = false } })
    state.reset()
    local callback_first
    actions.run("workspace.open", function(result, err)
      callback_first = { result = result, error = err }
    end)
    wait_for(function()
      return callback_first ~= nil
    end)
    assert(callback_first.error == nil, vim.inspect(callback_first.error))
    assert(callback_first.result.id == "action-workspace", "workspace action adapts callback-first calls")

    local explicit_path
    actions.run("workspace.open", action_path, function(result, err)
      explicit_path = { result = result, error = err }
    end)
    wait_for(function()
      return explicit_path ~= nil
    end)
    assert(explicit_path.error == nil, vim.inspect(explicit_path.error))
    assert(explicit_path.result.path == action_path, "workspace action preserves explicit path calls")

    ctx.setup_transport()
    state.set_workspace({ id = "workspace-test", path = ctx.workspace_path, scheme = "App" })
  end

  local session
  device.start({
    device_identifier = "simulator-123",
    command_line_arguments = { "--api-token=super-secret" },
    environment_variables = { API_TOKEN = "super-secret" },
  }, function(result, err)
    session = { result = result, error = err }
  end)
  wait_for(function()
    return session ~= nil
  end)
  assert(session.error == nil, vim.inspect(session.error))
  assert(device.session().session_key == "[redacted]", "device session keys are redacted")
  local public_device_status = ctx.state.status()
  local public_device_session = device.session()
  assert(
    not vim.inspect(public_device_status.last_device):find("super%-secret", 1, false),
    "device_status_redacts_environment"
  )
  assert(
    not vim.inspect(public_device_status.last_device):find("device%-session", 1, false),
    "device_status_redacts_session_key"
  )
  assert(
    not vim.inspect(public_device_status.last_operation):find("device%-session", 1, false),
    "operation_status_redacts_session_key"
  )
  assert(public_device_status.last_operation.result == nil, "operation_status_omits_raw_device_result")
  assert(not vim.inspect(public_device_session):find("super%-secret", 1, false), "device_session_redacts_arguments")
  assert(public_device_session.options.command_line_argument_count == 1, "device session keeps argument metadata")
  assert(
    public_device_session.options.environment_variable_names[1] == "API_TOKEN",
    "device session keeps variable names"
  )
  local session_call = ctx.calls[#ctx.calls]
  assert(
    session_call.name == "DeviceInteractionStartWorkspaceSession",
    "device sessions use the workspace tool by default"
  )
  assert(session_call.args.deviceIdentifier == "simulator-123", "device identifier is forwarded")

  do
    local install_calls = 0
    local end_calls = 0
    local retained_session_transport = {
      call = function(name, args, callback)
        if name == "DeviceInteractionStartWorkspaceSession" then
          callback({ interactionSessionKey = "retained-device-session" }, nil)
        elseif name == "DeviceInteractionInstallAndRun" then
          install_calls = install_calls + 1
          callback({ interactionSessionKey = args.interactionSessionKey, running = true }, nil)
        elseif name == "DeviceInteractionEndSession" then
          end_calls = end_calls + 1
          callback({ ended = true }, nil)
        else
          callback({}, nil)
        end
      end,
    }
    xcode.set_mcp(retained_session_transport)
    state.reset()
    local first_workspace = {
      id = "device-workspace-one",
      path = ctx.workspace_path,
      scheme = "App",
    }
    local second_workspace = {
      id = "device-workspace-two",
      path = ctx.fixture .. "/Other.xcodeproj",
      scheme = "Other",
    }
    state.set_workspace(first_workspace)
    local retained_started
    device.start(function(result, err)
      retained_started = { result = result, error = err }
    end)
    wait_for(function()
      return retained_started ~= nil
    end)
    assert(retained_started.error == nil, vim.inspect(retained_started.error))

    local same_workspace_install
    device.install_and_run(function(result, err)
      same_workspace_install = { result = result, error = err }
    end)
    wait_for(function()
      return same_workspace_install ~= nil
    end)
    assert(same_workspace_install.error == nil, vim.inspect(same_workspace_install.error))
    assert(install_calls == 1, "same-workspace device install dispatches")

    state.set_workspace(second_workspace)
    local calls_before_stale_install = install_calls
    local stale_install
    device.install_and_run(function(result, err)
      stale_install = { result = result, error = err }
    end)
    assert(stale_install.error.code == "stale_device_session", "stale device sessions are rejected")
    assert(install_calls == calls_before_stale_install, "stale device installs do not dispatch")

    local ended_retained_session
    device.end_session(function(result, err)
      ended_retained_session = { result = result, error = err }
    end)
    wait_for(function()
      return ended_retained_session ~= nil
    end)
    assert(ended_retained_session.error == nil, vim.inspect(ended_retained_session.error))
    assert(end_calls == 1, "stale device sessions remain endable")
    assert(device.session().ended == true, "ending a stale device session clears its active state")
    xcode.set_mcp(ctx.transport)
    state.set_workspace({ id = "workspace-test", path = ctx.workspace_path, scheme = "App" })
    local restored_session
    device.start(function(result, err)
      restored_session = { result = result, error = err }
    end)
    wait_for(function()
      return restored_session ~= nil
    end)
    assert(restored_session.error == nil, vim.inspect(restored_session.error))
  end

  local second_session
  device.start({ device_identifier = "another-simulator" }, function(result, err)
    second_session = { result = result, error = err }
  end)
  assert(
    second_session.error.code == "device_session_active" and second_session.error.session_key == nil,
    "starting twice does not replace an active device session or expose its key"
  )
  assert(device.session().session_key == "[redacted]", "starting twice preserves the redacted session")

  local original_device_workspace = state.get().workspace
  state.set_workspace({
    id = "other-workspace",
    path = ctx.fixture .. "/Other.xcodeproj",
    scheme = "Other",
    destination = "Other Device",
  })
  assert(device.session().session_key == "[redacted]", "context changes preserve an active device session")
  state.set_workspace(original_device_workspace)
  assert(actions.is_available("device.end"), "active device sessions remain closable after context changes")

  local ended
  device.end_session(function(result, err)
    ended = { result = result, error = err }
  end)
  wait_for(function()
    return ended ~= nil
  end)
  assert(ended.error == nil, vim.inspect(ended.error))
  assert(not actions.is_available("device.end"), "ended device sessions are not action-available")

  do
    local missing_key_transport = {
      call = function(name, _, callback)
        if name == "DeviceInteractionStartWorkspaceSession" then
          callback({ started = true }, nil)
        else
          callback({}, nil)
        end
      end,
    }
    xcode.set_mcp(missing_key_transport)
    state.reset()
    state.set_workspace({ id = "workspace-test", path = ctx.workspace_path, scheme = "App" })
    local missing_key_start
    device.start(function(result, err)
      missing_key_start = { result = result, error = err }
    end)
    wait_for(function()
      return missing_key_start ~= nil
    end)
    assert(missing_key_start.result == nil, "device starts without a key do not report success")
    assert(missing_key_start.error.code == "device_session_key_missing", "missing device keys have a stable error")
    local missing_key_session = device.session()
    assert(
      missing_key_session == nil or missing_key_session.ended == true,
      "missing device keys are not cached as active sessions"
    )
    assert(state.operation("device") == nil, "missing device keys finish the device operation")
    xcode.set_mcp(ctx.transport)
    state.set_workspace({ id = "workspace-test", path = ctx.workspace_path, scheme = "App" })
  end

  local inspection
  device.inspect(function(result, err)
    inspection = { result = result, error = err }
  end)
  wait_for(function()
    return inspection ~= nil
  end)
  assert(inspection.error == nil, vim.inspect(inspection.error))
  assert(device.session().ended == true, "automatic device inspection closes its session")
  assert(device.session().result.hierarchyPath ~= nil, "device hierarchy path survives session updates")
  assert(device.session().result.logsPath ~= nil, "device logs path survives session updates")
  assert(device.session().result.thumbnailScreenshotPath ~= nil, "device thumbnail path survives session updates")
  assert(device.session().result.applicationState == "running", "device application state survives session updates")
  local synth_call
  for index = #ctx.calls, 1, -1 do
    if ctx.calls[index].name == "DeviceInteractionSynthesize" then
      synth_call = ctx.calls[index]
      break
    end
  end
  assert(
    synth_call ~= nil and synth_call.args.interactSessionKey == "device-session",
    "synthesize uses the documented session-key field"
  )
  assert(synth_call.args.interactionSessionKey == nil, "synthesize does not send the install/end session-key field")
  local inspection_buffer = require("xcode.ui.scratch").find("xcode.device_inspection")
  if inspection_buffer then
    require("xcode.ui.scratch").close("xcode.device_inspection")
  end

  local physical_session
  device.start_session({ device_identifier = "physical-device-123" }, function(result, err)
    physical_session = { result = result, error = err }
  end)
  wait_for(function()
    return physical_session ~= nil
  end)
  assert(physical_session.error == nil, vim.inspect(physical_session.error))
  assert(ctx.calls[#ctx.calls].name == "DeviceInteractionStartSession", "global device sessions use the global tool")
  assert(device.session().workspace_session == false, "global sessions are marked workspace-free")

  local install_error
  device.install_and_run(function(result, err)
    install_error = err
  end)
  assert(install_error.code == "workspace_session_required", "install and run requires workspace binding")
  device.end_session(function() end)
  wait_for(function()
    return device.session().ended == true
  end)

  do
    local pending_free_start
    local free_transport = {
      call = function(name, _, callback)
        if name == "DeviceInteractionStartSession" then
          pending_free_start = callback
        elseif name == "DeviceInteractionEndSession" then
          callback({ ended = true }, nil)
        else
          callback({}, nil)
        end
      end,
    }
    xcode.set_mcp(free_transport)
    state.reset()
    local free_session
    device.start_session({ device_identifier = "late-device" }, function(result, err)
      free_session = { result = result, error = err }
    end)
    assert(pending_free_start ~= nil, "workspace-free device start is pending")
    state.set_workspace({
      id = "workspace-test",
      path = ctx.workspace_path,
      scheme = "App",
      destination = "iPhone 17 Pro",
    })
    pending_free_start({ interactionSessionKey = "late-device-session" }, nil)
    wait_for(function()
      return free_session ~= nil
    end)
    assert(free_session.error == nil, "workspace-free session survives workspace selection")
    assert(device.session().session_key == "[redacted]", "late workspace-free callback retains its redacted session")
    assert(device.session().workspace_session == false, "late session remains workspace-free")

    local free_ended
    device.end_session(function(result, err)
      free_ended = { result = result, error = err }
    end)
    wait_for(function()
      return free_ended ~= nil
    end)
    assert(
      free_ended.error == nil and device.session().ended == true,
      "workspace-free session can be closed after selection"
    )
    xcode.set_mcp(ctx.transport)
    state.set_workspace({ id = "workspace-test", path = ctx.workspace_path, scheme = "App" })
  end

  do
    local pending_install
    local pending_synthesize
    local pending_end
    local uncertain_transport = {
      call = function(name, _, callback)
        if name == "DeviceInteractionStartWorkspaceSession" then
          callback({ interactionSessionKey = "uncertain-device-session" }, nil)
        elseif name == "DeviceInteractionInstallAndRun" then
          pending_install = callback
        elseif name == "DeviceInteractionSynthesize" then
          pending_synthesize = callback
        elseif name == "DeviceInteractionEndSession" then
          pending_end = callback
        else
          callback({}, nil)
        end
      end,
    }
    xcode.set_mcp(uncertain_transport)
    state.set_workspace({ id = "workspace-test", path = ctx.workspace_path, scheme = "App" })
    local uncertain_session
    device.start(function(result, err)
      uncertain_session = { result = result, error = err }
    end)
    wait_for(function()
      return uncertain_session ~= nil
    end)
    assert(uncertain_session.error == nil, vim.inspect(uncertain_session.error))

    local uncertain_install
    device.install_and_run(function(result, err)
      uncertain_install = { result = result, error = err }
    end)
    assert(pending_install ~= nil, "uncertain device install starts the request")
    pending_install(nil, {
      message = "DeviceInteractionInstallAndRun timed out",
      timeout = true,
      operation_may_still_be_running = true,
    })
    wait_for(function()
      return uncertain_install ~= nil
    end)
    assert(state.operation("device").uncertain == true, "uncertain device install keeps its guard")
    local duplicate_install
    device.install_and_run(function(result, err)
      duplicate_install = err
    end)
    assert(duplicate_install.code == "operation_in_flight", "uncertain device install rejects overlap")

    state.set_workspace({ id = "workspace-test", path = ctx.workspace_path, scheme = "Other" })
    local uncertain_synthesize
    device.synthesize("tap", function(result, err)
      uncertain_synthesize = { result = result, error = err }
    end)
    assert(pending_synthesize ~= nil, "uncertain device synthesize starts the request")
    pending_synthesize(nil, {
      message = "DeviceInteractionSynthesize disconnected",
      disconnected = true,
      operation_may_still_be_running = true,
    })
    wait_for(function()
      return uncertain_synthesize ~= nil
    end)
    assert(state.operation("device").uncertain == true, "uncertain device synthesize keeps its guard")
    local duplicate_synthesize
    device.synthesize("tap", function(result, err)
      duplicate_synthesize = err
    end)
    assert(duplicate_synthesize.code == "operation_in_flight", "uncertain device synthesize rejects overlap")

    state.set_workspace({ id = "workspace-test", path = ctx.workspace_path, scheme = "App" })
    local uncertain_end
    device.end_session(function(result, err)
      uncertain_end = { result = result, error = err }
    end)
    assert(pending_end ~= nil, "uncertain device end starts the request")
    pending_end(nil, {
      message = "DeviceInteractionEndSession timed out",
      timeout = true,
      operation_may_still_be_running = true,
    })
    wait_for(function()
      return uncertain_end ~= nil
    end)
    assert(state.operation("device").uncertain == true, "uncertain device end keeps its guard")
    local duplicate_end
    device.end_session(function(result, err)
      duplicate_end = err
    end)
    assert(duplicate_end.code == "operation_in_flight", "uncertain device end rejects overlap")
    xcode.set_mcp(ctx.transport)
    state.set_workspace({ id = "workspace-test", path = ctx.workspace_path, scheme = "App" })
  end

  do
    local pending_preview
    local preview_transport = {
      call = function(name, _, callback)
        if name == "RenderPreview" then
          pending_preview = callback
        else
          callback(ctx.response(name), nil)
        end
      end,
    }
    xcode.set_mcp(preview_transport)
    state.set_workspace({ id = "workspace-test", path = ctx.workspace_path, scheme = "App" })
    local preview = require("xcode.runtime.preview")
    local uncertain_preview
    preview.render(ctx.source, {}, function(result, err)
      uncertain_preview = { result = result, error = err }
    end)
    assert(pending_preview ~= nil, "uncertain preview starts the request")
    pending_preview(nil, {
      message = "RenderPreview timed out",
      timeout = true,
      operation_may_still_be_running = true,
    })
    wait_for(function()
      return uncertain_preview ~= nil
    end)
    assert(state.operation("preview").uncertain == true, "uncertain preview keeps its guard")
    local duplicate_preview
    preview.render(ctx.source, {}, function(result, err)
      duplicate_preview = err
    end)
    assert(duplicate_preview.code == "operation_in_flight", "uncertain preview rejects overlap")
    xcode.set_mcp(ctx.transport)
    state.set_workspace({ id = "workspace-test", path = ctx.workspace_path, scheme = "App" })
  end

  do
    local previous_dap = package.loaded.dap
    local dap_stub = {
      session = function()
        return nil
      end,
    }
    package.loaded.dap = dap_stub
    local pending_destination
    local run_calls = 0
    local stop_calls = 0
    local dap_transport = {
      call = function(name, _, callback)
        if name == "XcodeListRunDestinations" then
          pending_destination = callback
        elseif name == "StopProject" then
          stop_calls = stop_calls + 1
          callback({ stopResult = "Stopped" }, nil)
        elseif name == "RunProject" then
          run_calls = run_calls + 1
          callback(ctx.response(name), nil)
        else
          callback(ctx.response(name), nil)
        end
      end,
    }
    xcode.set_mcp(dap_transport)
    state.set_workspace({
      id = "workspace-test",
      path = ctx.workspace_path,
      scheme = "App",
      destination = "iPhone 17 Pro",
    })
    local dap = require("xcode.dap")
    local start_result
    dap.start(function(result, err)
      start_result = { result = result, error = err }
    end)
    assert(pending_destination ~= nil, "DAP startup waits for destination discovery")
    local stop_result
    dap.stop(function(result, err)
      stop_result = { result = result, error = err }
    end)
    wait_for(function()
      return stop_result ~= nil
    end)
    assert(start_result ~= nil and start_result.error.code == "operation_cancelled", "DAP stop cancels pending startup")
    pending_destination({
      activeDestinationDisplayTitle = "iPhone 17 Pro",
      destinations = { { displayTitle = "iPhone 17 Pro", isSimulator = true } },
    }, nil)
    vim.wait(50)
    assert(run_calls == 0, "cancelled DAP startup ignores the late destination callback")
    assert(stop_calls == 0, "cancelled DAP startup does not stop the Xcode project")
    assert(state.operation("dap") == nil, "cancelled DAP startup does not create an operation")

    dap_stub.run = function()
      error("lldb-dap failed before startup completed")
    end
    state.reset()
    state.set_workspace({
      id = "workspace-test",
      path = ctx.workspace_path,
      scheme = "App",
      destination = "iPhone 17 Pro",
    })
    local attach_failure
    dap.start(function(result, err)
      attach_failure = { result = result, error = err }
    end)
    assert(pending_destination ~= nil, "DAP attach failure waits for destination discovery")
    pending_destination({
      activeDestinationDisplayTitle = "iPhone 17 Pro",
      destinations = { { displayTitle = "iPhone 17 Pro", isSimulator = true } },
    }, nil)
    wait_for(function()
      return attach_failure ~= nil
    end)
    assert(attach_failure.result == nil, "early DAP attach failures do not report success")
    assert(attach_failure.error.code == "dap_attach_failed", "early DAP attach failures have a stable code")
    assert(state.operation("dap") == nil, "early DAP attach failures finish the operation")
    xcode.set_mcp(ctx.transport)
    state.set_workspace({ id = "workspace-test", path = ctx.workspace_path, scheme = "App" })
    package.loaded.dap = previous_dap
  end

  do
    state.reset()
    vim.api.nvim_set_current_buf(source_buffer)
    local first_use_issues
    diagnostics.refresh(ctx.source, function(result, err)
      first_use_issues = { result = result, error = err }
    end)
    wait_for(function()
      return first_use_issues ~= nil
    end)
    assert(first_use_issues.error == nil, vim.inspect(first_use_issues.error))
    local issue_call
    for index = #ctx.calls, 1, -1 do
      if ctx.calls[index].name == "XcodeRefreshCodeIssuesInFile" then
        issue_call = ctx.calls[index]
        break
      end
    end
    assert(issue_call.args.filePath == "App/Sources/ContentView.swift", "first_use_diagnostics_are_project_relative")
  end

  do
    local health = require("xcode.health")
    local original_system = vim.system
    local health_options
    vim.system = function(command, options, callback)
      health_options = { command = command, options = options }
      callback({ code = 0, stdout = "server ok", stderr = "" })
    end
    config.setup({
      developer_dir = "/tmp/health-developer",
      notify = false,
      quickfix = { open_on_error = false },
      build_server = { enabled = false },
    })
    xcode.set_mcp({
      call = function(_, _, callback)
        callback({}, nil)
      end,
      is_connected = function()
        return false
      end,
    })
    local health_result
    local health_error
    health.check(function(result, err)
      health_result = result
      health_error = err
    end)
    wait_for(function()
      return health_result ~= nil
    end)
    assert(health_result.server_ok == true, "health records local server status")
    assert(health_result.client_connected == false, "health records disconnected client status")
    assert(health_result.ok == false, "disconnected_client_fails_health_check")
    assert(health_error.message:find("reconnect", 1, true) ~= nil, "health suggests reconnecting")
    assert(health_options.command[1] == "xcrun" and health_options.command[2] == "mcp-server", "health uses xcrun")
    assert(
      health_options.options.env.DEVELOPER_DIR == "/tmp/health-developer",
      "health probe uses the configured developer directory"
    )

    config.setup({ developer_dir = nil, notify = false, quickfix = { open_on_error = false } })
    local default_health_result
    health.check(function(result)
      default_health_result = result
    end)
    wait_for(function()
      return default_health_result ~= nil
    end)
    if vim.env.DEVELOPER_DIR then
      assert(
        health_options.options.env.DEVELOPER_DIR == vim.env.DEVELOPER_DIR,
        "default health probe preserves the inherited developer directory"
      )
    else
      assert(health_options.options.env == nil, "default health probe leaves the environment unchanged")
    end

    local tool_error_transport = {
      call = function(_, _, callback)
        callback(nil, { message = "invalid target request", code = "tool_error" })
      end,
      is_connected = function()
        return true
      end,
    }
    xcode.set_mcp(tool_error_transport)
    local tool_error
    ctx.mcp.call("GetTargetBuildSettings", {}, function(_, err)
      tool_error = err
    end)
    wait_for(function()
      return tool_error ~= nil
    end)
    local healthy_result
    local healthy_error = "not finished"
    health.check(function(result, err)
      healthy_result = result
      healthy_error = err
    end)
    wait_for(function()
      return healthy_result ~= nil
    end)
    assert(healthy_result.ok == true and healthy_error == nil, "tool errors do not mark a connected service unhealthy")
    assert(healthy_result.last_error ~= nil, "health retains the last tool error as diagnostic context")
    assert(healthy_result.transport_error == nil, "ordinary tool errors are separate from transport errors")
    local status_text = table.concat(ctx.status.lines(), "\n")
    assert(not status_text:find("Next step", 1, true), "ordinary MCP tool errors do not suggest reconnecting")
    vim.system = original_system
    xcode.set_mcp(ctx.transport)
    state.set_workspace({ id = "workspace-test", path = ctx.workspace_path, scheme = "App" })
  end

  do
    local omitted_before = ctx.call_count("UpdateFileCompilerFlags")
    vim.cmd("XcodeUpdateFileCompilerFlags App App/Sources/ContentView.swift")
    wait_for(function()
      return ctx.call_count("UpdateFileCompilerFlags") > omitted_before
    end)
    local omitted_call = ctx.calls[#ctx.calls]
    assert(omitted_call.name == "UpdateFileCompilerFlags", "omitted compiler flags call the update tool")
    assert(omitted_call.args.compilerFlags == nil, "omitted_compiler_flags_delete_existing_flags")

    local provided_before = ctx.call_count("UpdateFileCompilerFlags")
    vim.cmd("XcodeUpdateFileCompilerFlags App App/Sources/ContentView.swift -DDEBUG -DVALUE=1")
    wait_for(function()
      return ctx.call_count("UpdateFileCompilerFlags") > provided_before
    end)
    local provided_call = ctx.calls[#ctx.calls]
    assert(provided_call.args.compilerFlags == "-DDEBUG -DVALUE=1", "provided_compiler_flags_are_forwarded")

    local spaced_build_settings_before = ctx.call_count("GetTargetBuildSettings")
    vim.cmd([[XcodeGetTargetBuildSettings "App With Space"]])
    wait_for(function()
      return ctx.call_count("GetTargetBuildSettings") > spaced_build_settings_before
    end)
    local spaced_build_settings_call = ctx.calls[#ctx.calls]
    assert(
      spaced_build_settings_call.args.targetName == "App With Space",
      "quoted build-settings targets are forwarded without quotes"
    )

    local original_show_search = test.show_search
    local search_query
    test.show_search = function(query)
      search_query = query
    end
    vim.cmd([[XcodeSearchTests 'login flow']])
    equal(search_query, "login flow", "quoted test searches are forwarded without quotes")
    test.show_search = original_show_search

    local diagnostics = require("xcode.diagnostics")
    local original_refresh = diagnostics.refresh
    local diagnostics_path
    diagnostics.refresh = function(path)
      diagnostics_path = path
    end
    vim.cmd([[XcodeRefreshCodeIssues 'Sources/My File.swift']])
    equal(diagnostics_path, "Sources/My File.swift", "quoted diagnostics paths are forwarded without quotes")
    diagnostics.refresh = original_refresh

    local spaced_setting_before = ctx.call_count("UpdateTargetBuildSetting")
    vim.cmd([[XcodeUpdateTargetBuildSetting "App With Space" SWIFT_VERSION "6.0 beta"]])
    wait_for(function()
      return ctx.call_count("UpdateTargetBuildSetting") > spaced_setting_before
    end)
    local spaced_setting_call = ctx.calls[#ctx.calls]
    assert(spaced_setting_call.args.targetName == "App With Space", "quoted target names stay intact")
    assert(spaced_setting_call.args.buildSettingValue == "6.0 beta", "quoted setting values stay intact")

    local spaced_get_before = ctx.call_count("GetFileCompilerFlags")
    vim.cmd([[XcodeGetFileCompilerFlags "App With Space" "App/Sources/My File.swift"]])
    wait_for(function()
      return ctx.call_count("GetFileCompilerFlags") > spaced_get_before
    end)
    local spaced_get_call = ctx.calls[#ctx.calls]
    assert(spaced_get_call.args.targetName == "App With Space", "quoted compiler-flag target names stay intact")
    assert(spaced_get_call.args.filePath == "App/Sources/My File.swift", "quoted compiler-flag paths stay intact")

    local spaced_update_before = ctx.call_count("UpdateFileCompilerFlags")
    vim.cmd([[XcodeUpdateFileCompilerFlags "App With Space" "App/Sources/My File.swift" "-DDEBUG -DVALUE=1"]])
    wait_for(function()
      return ctx.call_count("UpdateFileCompilerFlags") > spaced_update_before
    end)
    local spaced_update_call = ctx.calls[#ctx.calls]
    assert(spaced_update_call.args.targetName == "App With Space", "quoted update target names stay intact")
    assert(spaced_update_call.args.filePath == "App/Sources/My File.swift", "quoted update paths stay intact")
    assert(spaced_update_call.args.compilerFlags == "-DDEBUG -DVALUE=1", "quoted compiler flags stay intact")
  end
end
