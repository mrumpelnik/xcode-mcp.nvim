-- Covers pure mappings, configuration, DAP events, previews, and quickfix data.
return function(ctx)
  local config = ctx.config
  local dap_adapter = ctx.dap_adapter
  local dap_events = ctx.dap_events
  local dap_session = ctx.dap_session
  local dap_target = ctx.dap_target
  local destination = ctx.destination
  local equal = ctx.equal
  local preview = ctx.preview
  local quickfix = ctx.quickfix
  local scheme = ctx.scheme
  local state = ctx.state
  local targets = ctx.targets
  local test = ctx.test
  local test_plans = ctx.test_plans
  local workspace = ctx.workspace
  local source = ctx.source

  local received_notification
  config.setup({
    ui = {
      notify = function(message, severity)
        received_notification = { message = message, severity = severity }
      end,
    },
  })
  require("xcode.ui.notify").warn("backend warning")
  equal(received_notification.message, "Xcode: backend warning", "custom notification message")
  equal(received_notification.severity, vim.log.levels.WARN, "custom notification severity")
  config.setup({})
  equal(config.defaults().mcp_stdio.request_timeout_sec, 120, "MCP request timeout default")
  equal(config.defaults().mcp_stdio.long_running_request_timeout_sec, 0, "long-running MCP request timeout default")
  equal(config.defaults().dap.stop_frame_timeout_sec, 5, "DAP stop-frame timeout default")
  assert(dap_session.is_xcode({ config = { type = dap_adapter.name } }), "Xcode DAP session detection")
  assert(not dap_session.is_xcode({ config = { type = "other" } }), "other DAP session detection")

  do
    local local_dap_config, local_dap_error = dap_target.configuration(42, {
      kind = "local",
      title = "My Mac",
    }, { stop_on_entry = true })
    assert(local_dap_config ~= nil, local_dap_error)
    equal(local_dap_config.type, dap_adapter.name, "local DAP adapter")
    equal(local_dap_config.pid, 42, "local DAP process identifier")
    equal(local_dap_config.stopOnEntry, true, "DAP stop-on-entry option")
    local device_dap_config, device_dap_error = dap_target.configuration(43, {
      kind = "device",
      title = "Test iPhone",
      udid = "device-123",
    })
    assert(device_dap_config ~= nil, device_dap_error)
    equal(device_dap_config.attachCommands[1], "device select 'device-123'", "device DAP selection")
    equal(device_dap_config.attachCommands[2], "device process attach -p 43", "device DAP process attach")
  end

  do
    local dap_listeners = {
      before = { initialize = {}, attach = {}, event_stopped = {} },
      after = {
        initialize = {},
        attach = {},
        event_stopped = {},
        event_terminated = {},
        event_exited = {},
        disconnect = {},
      },
    }
    local dap_notifications = {}
    dap_events.setup(
      { listeners = dap_listeners },
      { attach_timeout_sec = 1, stop_frame_timeout_sec = 1 },
      function(level, message)
        table.insert(dap_notifications, { level = level, message = message })
      end
    )
    local dap_session_fixture = {
      config = { type = dap_adapter.name, request = "attach", stopOnEntry = false },
      closed = false,
      current_frame = { source = { path = source }, line = 12 },
    }
    dap_listeners.before.initialize.xcode_dap_initial_attach(dap_session_fixture)
    assert(dap_session_fixture.xcode_dap_initial_attach_stop, "DAP initial attach state")
    local initial_stop = { reason = "exception", description = "SIGSTOP" }
    dap_listeners.before.event_stopped.xcode_dap_initial_attach(dap_session_fixture, initial_stop)
    assert(initial_stop.xcode_dap_initial_attach, "transient DAP attach stop is marked")
    dap_listeners.after.initialize.xcode_dap_attach_timeout(dap_session_fixture)
    dap_listeners.after.attach.xcode_dap_attached(dap_session_fixture)
    equal(dap_notifications[#dap_notifications].message, "lldb-dap attached", "DAP attach notification")
    dap_listeners.after.event_stopped.xcode_dap_notification(dap_session_fixture, { reason = "breakpoint" })
    equal(
      dap_notifications[#dap_notifications].message,
      "Stopped at " .. vim.fn.fnamemodify(source, ":~:.") .. ":12",
      "DAP stop notification"
    )

    local pending_frame_session = {
      config = { type = dap_adapter.name, request = "attach" },
      closed = false,
    }
    dap_listeners.after.event_stopped.xcode_dap_notification(pending_frame_session, { reason = "breakpoint" })
    assert(pending_frame_session.xcode_dap_stop_timer ~= nil, "DAP stop polling schedules one timer")
    local first_stop_timer = pending_frame_session.xcode_dap_stop_timer
    dap_listeners.after.event_stopped.xcode_dap_notification(pending_frame_session, { reason = "breakpoint" })
    assert(
      pending_frame_session.xcode_dap_stop_timer ~= nil
        and pending_frame_session.xcode_dap_stop_timer ~= first_stop_timer,
      "DAP stop polling replaces an earlier timer"
    )
    dap_listeners.after.disconnect.xcode_dap_notification(pending_frame_session)
    assert(pending_frame_session.xcode_dap_stop_timer == nil, "DAP stop polling cleans up on disconnect")
  end

  local preview_definitions = preview.scan_definitions([[
let documentation = "#Preview(\"Ignored\")"
// #Preview("Ignored")
/* #Preview("Ignored") */
#Preview("Default") { ContentView() }
#Preview(traits: .sizeThatFitsLayout) { ContentView() }
struct LegacyPreview: PreviewProvider {
  static var previews: some View { ContentView() }
}
]])
  equal(#preview_definitions, 3, "preview definition discovery")
  equal(preview_definitions[1].index, 0, "first preview index")
  equal(preview_definitions[1].label, '#Preview("Default")', "preview label")
  equal(preview_definitions[2].index, 1, "second preview index")
  equal(preview_definitions[3].label, "LegacyPreview — PreviewProvider", "provider label")

  local original_preview_open = preview.open
  local default_preview_path
  local default_open_calls = 0
  preview.open = function(path)
    default_open_calls = default_open_calls + 1
    default_preview_path = path
    return true
  end
  local handled_preview_path
  local handled_preview_result
  local preview_result = { preview = true }
  config.setup({
    preview = {
      handler = function(path, result)
        handled_preview_path = path
        handled_preview_result = result
      end,
    },
  })
  assert(preview.display("/tmp/custom-preview.png", preview_result), "custom preview handler handles the path")
  equal(handled_preview_path, "/tmp/custom-preview.png", "preview handler receives the file path")
  equal(handled_preview_result, preview_result, "preview handler receives the raw result")
  equal(default_open_calls, 0, "custom preview handler skips system open")

  local scoped_preview_path
  local scoped_preview_result
  local configured_handler_calls = 0
  config.setup({
    preview = {
      handler = function()
        configured_handler_calls = configured_handler_calls + 1
      end,
    },
  })
  assert(
    preview.display("/tmp/scoped-preview.png", preview_result, function(path, result)
      scoped_preview_path = path
      scoped_preview_result = result
    end),
    "per-call preview handler handles the path"
  )
  equal(scoped_preview_path, "/tmp/scoped-preview.png", "per-call handler receives the file path")
  equal(scoped_preview_result, preview_result, "per-call handler receives the raw result")
  equal(configured_handler_calls, 0, "per-call preview handler overrides configured handler")

  config.setup({})
  assert(preview.display("/tmp/default-preview.png"), "preview display defaults to system open")
  equal(default_preview_path, "/tmp/default-preview.png", "default preview open receives the file path")
  equal(default_open_calls, 1, "default preview display calls system open once")
  preview.open = original_preview_open

  local candidates = workspace.discover(source)
  equal(#candidates, 1, "workspace discovery prefers .xcworkspace")
  equal(candidates[1], vim.fs.normalize(ctx.workspace_path), "workspace discovery path")

  vim.fn.mkdir(ctx.fixture .. "/SiblingProject.xcodeproj", "p")
  local nearest = workspace.nearest(source)
  equal(#nearest, 1, "nearest workspace discovery stops at the project directory")
  equal(nearest[1], vim.fs.normalize(ctx.project), "nearest workspace discovery path")

  local schemes = scheme.items({
    activeSchemeName = "App",
    schemes = {
      { name = "App", disambiguatedName = "App", isActive = true },
      { name = "Tests", disambiguatedName = "Tests" },
    },
  })
  equal(schemes[1].active, true, "active scheme mapping")
  equal(schemes[2].schemeName, "Tests", "scheme mapping")
  local duplicate_schemes = scheme.items({
    activeSchemeName = "App (Other)",
    schemes = {
      { name = "App", disambiguatedName = "App (Main)" },
      { name = "App", disambiguatedName = "App (Other)" },
    },
  })
  equal(duplicate_schemes[2].schemeName, "App (Other)", "disambiguated scheme mapping")

  local destinations = destination.items({
    activeDestinationDisplayTitle = "iPhone 17 Pro",
    destinations = {
      { displayTitle = "iPhone 17 Pro", isActive = true },
      { displayTitle = "My Mac" },
    },
  })
  equal(destinations[1].active, true, "active destination mapping")
  equal(destinations[2].displayTitle, "My Mac", "destination mapping")

  local switched_destination = destination.items({
    activeDestinationDisplayTitle = "My Mac",
    destinations = { { displayTitle = "My Mac" } },
  })
  equal(switched_destination[1].active, true, "switched destination mapping")

  local full_schemes = scheme.items({
    activeSchemeName = "App",
    schemes = { { name = "App" }, { name = "Tests" } },
    fullSchemeListPath = ctx.full_scheme_list_path,
  })
  equal(#full_schemes, 3, "opaque full scheme list entries are loaded")
  equal(full_schemes[3].schemeName, "Support", "full scheme list entry mapping")

  local full_destinations = destination.items({
    activeDestinationDisplayTitle = "iPhone 17 Pro",
    destinations = { { displayTitle = "iPhone 17 Pro" } },
    fullRunDestinationListPath = ctx.full_destination_list_path,
  })
  equal(#full_destinations, 3, "opaque full destination list entries are loaded")
  equal(full_destinations[3].displayTitle, "Apple TV", "full destination list entry mapping")

  local target_items = targets.items({
    targets = {
      { targetName = "Tests", targetType = "unit-test" },
      { name = "App" },
    },
  })
  equal(target_items[1].name, "App", "target mapping")
  equal(target_items[2].targetName, "Tests", "target name mapping")

  state.set_workspace({ id = "workspace-test", path = ctx.workspace_path })
  local test_plan_items, active_test_plan = test_plans.items({
    activeTestPlanName = "AppTests",
    testPlans = { { name = "SmokeTests" }, { name = "AppTests" } },
  })
  equal(active_test_plan, "AppTests", "active test plan mapping")
  equal(test_plan_items[1].active, true, "active test plan state")

  local full_test_plan_items = test_plans.items({
    activeTestPlanName = "AppTests",
    testPlans = { { name = "AppTests" } },
    fullTestPlanListPath = ctx.full_test_plan_list_path,
  })
  equal(#full_test_plan_items, 2, "opaque full test plan list entries are loaded")
  equal(full_test_plan_items[2].name, "SmokeTests", "full test plan list entry mapping")

  local full_target_items = targets.items({
    targets = { { targetName = "App" } },
    fullTargetListPath = ctx.full_target_list_path,
  })
  equal(#full_target_items, 3, "opaque full target list entries are loaded")
  equal(full_target_items[2].name, "Support", "full target list entry mapping")

  do
    local full_test_items, full_test_items_error = test.items({
      tests = { { targetName = "Tests", testIdentifier = "Tests/testOne" } },
      fullTestListPath = ctx.full_test_list_path,
    })
    assert(full_test_items_error == nil, vim.inspect(full_test_items_error))
    equal(#full_test_items, 3, "full test list entries are loaded and de-duplicated")
    local full_test_three
    for _, item in ipairs(full_test_items) do
      if item.testIdentifier == "OtherTests/testThree" then
        full_test_three = item
        break
      end
    end
    assert(full_test_three ~= nil, "full test list includes entries beyond the inline response")
    equal(full_test_three.lineNumber, 5, "full test list source line")
  end

  do
    local inline_items, inline_error = test.items({
      tests = { { targetName = "Tests", testIdentifier = "Tests/inlineOnly" } },
      fullTestListPath = ctx.fixture .. "/missing-test-list.txt",
    })
    equal(inline_error, nil, "inline test list survives an unavailable full artifact")
    equal(#inline_items, 1, "inline test list fallback")
  end

  state.set_workspace({ id = "workspace-test", path = ctx.workspace_path })
  local original_context_key = state.context_key()
  assert(state.matches_context(original_context_key), "state context matches its snapshot")
  state.set_workspace({ id = "workspace-test", path = ctx.workspace_path, scheme = "ContextChanged" })
  assert(not state.matches_context(original_context_key), "state context changes with the scheme")
  state.set_workspace({ id = "workspace-test", path = ctx.workspace_path })
  local issues = quickfix.to_items({
    issues = {
      { path = "Sources/ContentView.swift", line = 4, column = 2, severity = "error", message = "broken" },
      { path = source, line = 8, severity = "warning", message = "warning" },
    },
  })
  equal(issues[1].filename, ctx.fixture .. "/Sources/ContentView.swift", "relative quickfix path")
  equal(issues[1].type, "E", "error quickfix type")
  equal(issues[2].type, "W", "warning quickfix type")

  local nested_issues = quickfix.to_items({
    buildLogEntries = {
      {
        buildTask = "SwiftCompile",
        emittedIssues = {
          { path = source, line = 10, severity = "error", message = "first build error" },
          { path = source, line = 11, severity = "error", message = "second build error" },
          { path = source, line = 12, severity = "warning", message = "build warning" },
        },
      },
    },
  })
  equal(#nested_issues, 3, "nested build log issues")
  local direct_build_issues = quickfix.to_items({
    errors = {
      { filePath = source, lineNumber = 13, classification = "error", message = "direct error" },
      { filePath = source, lineNumber = 14, classification = "warning", message = "direct warning" },
    },
  })
  equal(#direct_build_issues, 2, "direct build issues")
  equal(direct_build_issues[2].type, "W", "direct build warning type")
end
