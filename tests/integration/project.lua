-- Covers workspace, scheme, destination, build, run, console, and status flows.
return function(ctx)
  local build = ctx.build
  local config = ctx.config
  local destination = ctx.destination
  local equal = ctx.equal
  local scheme = ctx.scheme
  local state = ctx.state
  local status = ctx.status
  local test = ctx.test
  local test_plans = ctx.test_plans
  local targets = ctx.targets
  local wait_for = ctx.wait_for
  local workspace = ctx.workspace
  local xcode = ctx.xcode

  local calls = ctx.calls
  local mcp = ctx.mcp
  local scratch = ctx.scratch

  state.reset()
  vim.cmd("enew")
  vim.api.nvim_buf_set_name(0, ctx.source)
  local auto_opened
  scheme.list(function(items, err, result)
    auto_opened = { items = items, error = err, result = result }
  end)
  wait_for(function()
    return auto_opened ~= nil
  end)
  assert(auto_opened.error == nil, vim.inspect(auto_opened.error))
  assert(auto_opened.result.result ~= nil, "scheme list metadata retains the raw MCP result")
  equal(state.get().workspace.id, "workspace-test", "automatic workspace open")

  local opened
  xcode.open(ctx.workspace_path, function(result, err)
    opened = { result = result, error = err }
  end)
  wait_for(function()
    return opened ~= nil
  end)
  assert(opened.error == nil, vim.inspect(opened.error))
  equal(opened.result.id, "workspace-test", "workspace id")
  equal(state.get().workspace.scheme, "App", "workspace scheme")

  local listed_workspaces
  workspace.list(function(items, err, result)
    listed_workspaces = { items = items, error = err, result = result }
  end)
  wait_for(function()
    return listed_workspaces ~= nil
  end)
  assert(listed_workspaces.error == nil, vim.inspect(listed_workspaces.error))
  assert(listed_workspaces.result.result ~= nil, "workspace list metadata retains the raw MCP result")
  equal(listed_workspaces.items[1].scheme, "App", "listed workspace scheme")
  equal(listed_workspaces.items[1].destination, "iPhone 17 Pro", "listed workspace destination")

  do
    local selected_workspace_path = "/tmp/xcode-mcp-test/AlphaProject.xcodeproj"
    local selected_workspace_id = "workspace-alpha"
    local get_test_list_args
    local selection_transport = {
      call = function(name, args, callback)
        if name == "XcodeListWorkspaces" then
          callback({
            message = table.concat({
              "* workspaceIdentifier: " .. selected_workspace_id .. ", workspacePath: " .. selected_workspace_path,
              "* workspaceIdentifier: workspace-beta, workspacePath: /tmp/xcode-mcp-test/BetaProject.xcodeproj",
            }, "\n"),
          }, nil)
        else
          if name == "GetTestList" then
            get_test_list_args = args
          end
          callback({}, nil)
        end
      end,
    }
    xcode.set_mcp(selection_transport)
    config.setup({
      notify = false,
      build_server = { enabled = false },
      ui = {
        select = function(items, _, callback)
          callback(items[1])
        end,
      },
    })
    state.reset()

    local selected
    workspace.open(nil, function(result, err)
      selected = { result = result, error = err }
    end)
    wait_for(function()
      return selected ~= nil
    end)
    assert(selected.error == nil, vim.inspect(selected.error))
    equal(selected.result.id, selected_workspace_id, "selected open workspace id")
    equal(selected.result.path, selected_workspace_path, "selected open workspace path")
    equal(state.get().workspace.id, selected_workspace_id, "selected workspace state id")

    local test_list
    workspace.call("GetTestList", {}, function(result, err)
      test_list = { result = result, error = err }
    end)
    wait_for(function()
      return test_list ~= nil
    end)
    assert(test_list.error == nil, vim.inspect(test_list.error))
    equal(get_test_list_args.workspaceIdentifier, selected_workspace_id, "selected workspace request id")

    ctx.setup_transport()
    state.set_workspace({ id = "workspace-test", path = ctx.workspace_path, scheme = "App" })
  end

  local open_workspace_calls_before = 0
  for _, call in ipairs(calls) do
    if call.name == "XcodeOpenWorkspace" then
      open_workspace_calls_before = open_workspace_calls_before + 1
    end
  end
  ctx.flags.workspace_list_error = true
  local failed_open
  workspace.open(ctx.workspace_path, function(result, err)
    failed_open = { result = result, error = err }
  end)
  wait_for(function()
    return failed_open ~= nil
  end)
  equal(failed_open.error.message, "MCP unavailable", "workspace open stops after list failure")
  local open_workspace_calls_after = 0
  for _, call in ipairs(calls) do
    if call.name == "XcodeOpenWorkspace" then
      open_workspace_calls_after = open_workspace_calls_after + 1
    end
  end
  equal(open_workspace_calls_after, open_workspace_calls_before, "workspace open is not retried after list failure")
  ctx.flags.workspace_list_error = false

  do
    local approval_list_calls = 0
    local approval_open_calls = 0
    local approval_transport = {
      call = function(name, args, callback)
        if name == "XcodeListWorkspaces" then
          approval_list_calls = approval_list_calls + 1
          callback(nil, {
            message = "The background MCP server (XcodeService) call to XcodeListWorkspaces failed: This agent isn't approved to use Xcode",
          })
        elseif name == "XcodeOpenWorkspace" then
          approval_open_calls = approval_open_calls + 1
          callback({
            workspaceIdentifier = "approved-workspace",
            workspacePath = args.path,
            activeSchemeName = "App",
            activeDestinationDisplayTitle = "iPhone 17 Pro",
          }, nil)
        else
          callback({}, nil)
        end
      end,
    }
    xcode.set_mcp(approval_transport)
    state.reset()
    local approval_open
    workspace.open(ctx.workspace_path, function(result, err)
      approval_open = { result = result, error = err }
    end)
    wait_for(function()
      return approval_open ~= nil
    end)
    assert(approval_open.error == nil, vim.inspect(approval_open.error))
    equal(approval_list_calls, 1, "approval denial lists workspaces once")
    equal(approval_open_calls, 1, "approval denial opens the configured workspace")
    equal(approval_open.result.id, "approved-workspace", "approval denial selects the opened workspace")
    ctx.setup_transport()
    state.set_workspace({ id = "workspace-test", path = ctx.workspace_path, scheme = "App" })
  end

  do
    local fallback_list_calls = 0
    local fallback_open_args
    local fallback_transport = {
      call = function(name, args, callback)
        if name == "XcodeListWorkspaces" then
          fallback_list_calls = fallback_list_calls + 1
          callback(nil, { message = "workspace list unavailable" })
        elseif name == "XcodeOpenWorkspace" then
          fallback_open_args = args
          callback({
            workspaceIdentifier = "fallback-workspace",
            workspacePath = args.path,
            activeSchemeName = "App",
            activeDestinationDisplayTitle = "iPhone 17 Pro",
          }, nil)
        else
          callback({}, nil)
        end
      end,
    }
    xcode.set_mcp(fallback_transport)
    config.setup({ project = nil, notify = false, build_server = { enabled = false } })
    state.reset()
    local fallback_open
    workspace.open(nil, function(result, err)
      fallback_open = { result = result, error = err }
    end)
    wait_for(function()
      return fallback_open ~= nil
    end)
    assert(fallback_open.error == nil, vim.inspect(fallback_open.error))
    equal(fallback_list_calls, 1, "local workspace fallback does not retry list discovery")
    assert(fallback_open_args ~= nil and fallback_open_args.path ~= nil, "local workspace fallback opens its candidate")
    equal(state.get().workspace.id, "fallback-workspace", "local workspace fallback selects the opened candidate")
    ctx.setup_transport()
    state.set_workspace({ id = "workspace-test", path = ctx.workspace_path, scheme = "App" })
  end

  local selected_scheme
  scheme.switch("Tests", function(result, err)
    selected_scheme = { result = result, error = err }
  end)
  wait_for(function()
    return selected_scheme ~= nil
  end)
  equal(state.get().workspace.scheme, "Tests", "switched scheme")

  do
    local picker_callback
    local picker_items
    config.setup({
      notify = false,
      ui = {
        select = function(items, opts, callback)
          picker_items = items
          picker_callback = callback
          return { title = opts.prompt }
        end,
      },
      build_server = { enabled = false },
    })
    state.set_workspace({
      id = "workspace-test",
      path = ctx.workspace_path,
      scheme = "App",
      destination = "iPhone 17 Pro",
    })
    local switch_calls_before = ctx.call_count("XcodeSwitchScheme")
    local selected_from_picker
    scheme.select_scheme(function(result, err)
      selected_from_picker = { result = result, error = err }
    end)
    wait_for(function()
      return picker_callback ~= nil
    end)
    equal(
      ctx.call_count("XcodeSwitchScheme"),
      switch_calls_before,
      "picker handles are not treated as synchronous scheme selections"
    )
    equal(state.get().workspace.scheme, "App", "picker handle does not change the scheme")

    picker_callback(picker_items[2], 2)
    wait_for(function()
      return selected_from_picker ~= nil
    end)
    assert(selected_from_picker.error == nil, vim.inspect(selected_from_picker.error))
    equal(state.get().workspace.scheme, "Tests", "asynchronous picker selection switches the scheme")
    equal(calls[#calls].name, "XcodeSwitchScheme", "asynchronous picker selection calls the switch tool")
    equal(calls[#calls].args.schemeName, "Tests", "asynchronous picker selection uses the chosen scheme")
    config.setup({ notify = false, build_server = { enabled = false } })
  end

  local listed_test_plans
  test_plans.list(function(items, err, result)
    listed_test_plans = { items = items, error = err, result = result }
  end)
  wait_for(function()
    return listed_test_plans ~= nil
  end)
  assert(listed_test_plans.error == nil, vim.inspect(listed_test_plans.error))
  assert(listed_test_plans.result.result ~= nil, "test-plan list metadata retains the raw MCP result")
  equal(#listed_test_plans.items, 2, "test plan list")
  equal(state.get().last_test_plans.active, "AppTests", "active test plan cache")

  do
    local original_plan_is_current = test_plans.is_current
    local original_plan_list = test_plans.list
    test_plans.is_current = function()
      return false
    end
    test_plans.list = function(callback)
      callback(nil, { message = "test plan lookup failed" })
    end
    local test_plan_context_error
    test.list(function(_, err)
      test_plan_context_error = err
    end)
    equal(test_plan_context_error.message, "test plan lookup failed", "test-plan errors are propagated")
    test_plans.is_current = original_plan_is_current
    test_plans.list = original_plan_list
  end

  state.update({ last_tests = { stale = true }, test_selection = { count = 1, items = {} } })
  local selected_test_plan
  test_plans.switch("SmokeTests", function(result, err)
    selected_test_plan = { result = result, error = err }
  end)
  wait_for(function()
    return selected_test_plan ~= nil
  end)
  assert(selected_test_plan.error == nil, vim.inspect(selected_test_plan.error))
  equal(calls[#calls].name, "XcodeSwitchTestPlan", "test plan switch tool")
  equal(calls[#calls].args.testPlanName, "SmokeTests", "test plan switch name")
  equal(state.get().last_test_plans.active, "SmokeTests", "switched test plan cache")
  equal(state.get().last_tests, nil, "test plan switch clears test cache")
  equal(state.get().test_selection, nil, "test plan switch clears selection")

  local selected_destination
  destination.switch("My Mac", function(result, err)
    selected_destination = { result = result, error = err }
  end)
  wait_for(function()
    return selected_destination ~= nil
  end)
  equal(state.get().workspace.destination, "My Mac", "switched destination")

  local built
  build.build(function(result, err)
    built = { result = result, error = err }
  end)
  wait_for(function()
    return built ~= nil
  end)
  equal(built.result.success, false, "build result")
  equal(#built.result.issues, 3, "build issues")

  local ran
  local run_notifications = {}
  config.setup({
    notify = true,
    ui = {
      notify = function(message)
        table.insert(run_notifications, message)
      end,
    },
    quickfix = { open_on_error = false },
  })
  xcode.run(function(result, err)
    ran = { result = result, error = err }
  end)
  wait_for(function()
    return ran ~= nil
  end)
  equal(state.get().running, true, "run state")
  equal(state.get().run.launch_session_reference, "launch-test", "launch session")
  equal(state.get().run.process_identifier, 9000, "run process identifier")
  equal(calls[#calls].name, "RunProject", "run tool")
  equal(calls[#calls].args.attachDebugger, false, "run does not attach the MCP debugger")
  equal(run_notifications[1], "Xcode: Running Tests…", "normal run omits the device unlock hint")
  config.setup({ notify = false, quickfix = { open_on_error = false } })

  local console = require("xcode.runtime.console")
  local output
  console.fetch(function(result, err)
    output = result
  end)
  wait_for(function()
    return output ~= nil
  end)
  equal(console.lines(output)[1], "10:00:00 hello", "console output")

  local filtered_output
  console.fetch(function(result, err)
    filtered_output = { result = result, error = err }
  end, {
    output_type = "oslog",
    oslog_severity = { "error" },
    pattern = "important",
    context_lines = 2,
    include_metadata = true,
    tail = 25,
  })
  wait_for(function()
    return filtered_output ~= nil
  end)
  assert(filtered_output.error == nil, vim.inspect(filtered_output.error))
  local filtered_call = calls[#calls]
  equal(filtered_call.args.outputType, "oslog", "console output type filter")
  equal(filtered_call.args.oslogSeverity[1], "error", "console severity filter")
  equal(filtered_call.args.pattern, "important", "console pattern filter")
  equal(filtered_call.args.contextLines, 2, "console context filter")
  equal(filtered_call.args.includeMetadata, true, "console metadata filter")
  equal(filtered_call.args.tailLimit, 25, "console tail filter")

  local function assert_show_reuses(id, show, label)
    show()
    wait_for(function()
      return scratch.find(id) ~= nil and scratch.is_open(id)
    end)
    local first_buf = scratch.find(id)
    assert(first_buf ~= nil and scratch.is_open(id), label .. " opens a managed pane")
    local window_count = #vim.api.nvim_list_wins()
    show()
    wait_for(function()
      return scratch.find(id) == first_buf and scratch.is_open(id)
    end)
    equal(scratch.find(id), first_buf, label .. " reuses its managed buffer")
    equal(#vim.api.nvim_list_wins(), window_count, label .. " reuses its managed window")
    scratch.close(id)
  end

  assert_show_reuses("xcode.status", status.show, "status")
  assert_show_reuses("xcode.test_status", status.show_test, "test status")
  assert_show_reuses("xcode.workspaces", workspace.show, "workspace list")
  assert_show_reuses("xcode.test_plans", test_plans.show, "test plan list")
  assert_show_reuses("xcode.targets", targets.show, "target list")
  assert_show_reuses("xcode.build_log", build.log, "build log")

  local console_result
  console.show(function(result, err)
    console_result = { result = result, error = err }
  end)
  wait_for(function()
    return console_result ~= nil
  end)
  local console_buf = scratch.find("xcode.console")
  local console_calls_before_refresh = ctx.call_count("GetConsoleOutput")
  local console_refresh
  console.show(function(result, err)
    console_refresh = { result = result, error = err }
  end)
  wait_for(function()
    return console_refresh ~= nil
  end)
  assert(console_refresh.error == nil, vim.inspect(console_refresh.error))
  equal(scratch.find("xcode.console"), console_buf, "console refresh reuses its managed buffer")
  assert(ctx.call_count("GetConsoleOutput") > console_calls_before_refresh, "console refresh requests new output")
  local console_calls_before_close_toggle = ctx.call_count("GetConsoleOutput")
  console.toggle()
  assert(not scratch.is_open("xcode.console"), "console toggle closes an open pane")
  equal(ctx.call_count("GetConsoleOutput"), console_calls_before_close_toggle, "closing console toggle skips MCP")
  console.toggle()
  wait_for(function()
    return scratch.is_open("xcode.console")
  end)
  assert(
    ctx.call_count("GetConsoleOutput") > console_calls_before_close_toggle,
    "closed console toggle refreshes output"
  )
  local console_lines = vim.api.nvim_buf_get_lines(scratch.find("xcode.console"), 0, -1, false)
  equal(console_lines[1], "10:00:00 hello", "closed console toggle populates output")
  console.clear()
  assert(scratch.find("xcode.console") == nil, "console clear removes the managed buffer")
end
