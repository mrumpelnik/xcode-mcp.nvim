-- Covers test listing, cursor selection, explorer behavior, runs, and failures.
return function(ctx)
  local equal = ctx.equal
  local quickfix = ctx.quickfix
  local state = ctx.state
  local status = ctx.status
  local test = ctx.test
  local test_context = ctx.test_context
  local test_cursor = ctx.test_cursor
  local test_explorer = ctx.test_explorer
  local wait_for = ctx.wait_for
  local xcode = ctx.xcode

  local calls = ctx.calls
  local config = ctx.config
  local flags = ctx.flags
  local scratch = ctx.scratch
  local source = ctx.source
  local actions = require("xcode.actions")

  local listed_tests
  test.list(function(items, err)
    listed_tests = items
  end)
  wait_for(function()
    return listed_tests ~= nil
  end)
  equal(#listed_tests, 2, "test list")
  equal(listed_tests[1].filePath, source, "test source path mapping")
  equal(listed_tests[1].lineNumber, 23, "test source line mapping")
  equal(listed_tests[1].name, "testOne", "test display name fallback")
  equal(listed_tests[1].isEnabled, true, "test enabled mapping")
  local repeat_available, repeat_reason = actions.is_available("test.repeat")
  equal(repeat_available, false, "repeat requires a completed test run")
  assert(repeat_reason ~= nil, "repeat reports why a completed run is required")
  local repeat_before_run
  test.repeat_last(function(result, err)
    repeat_before_run = { result = result, error = err }
  end)
  assert(
    repeat_before_run ~= nil and repeat_before_run.error.code == "no_previous_operation",
    "listing tests does not enable repeat"
  )
  do
    local runner = require("xcode.testing.test.runner")
    local original_list = runner.list
    local no_test_selected
    runner.list = function(callback)
      callback({}, nil)
    end
    test.some("Tests/missing", function(result, err)
      no_test_selected = { result = result, error = err }
    end)
    runner.list = original_list
    assert(
      no_test_selected ~= nil and no_test_selected.error.code == "no_test_selected",
      "empty selected-test results report no_test_selected"
    )
  end
  local current_test_context = test_context.current()
  equal(current_test_context.scheme, "Tests", "test context scheme")
  equal(current_test_context.test_plan, "SmokeTests", "test context plan")
  equal(current_test_context.total, 2, "test context total")
  equal(current_test_context.enabled, 2, "test context enabled")
  equal(
    test_context.start_message(current_test_context, "all"),
    "Testing Tests / SmokeTests · My Mac · all 2 enabled tests",
    "all tests context message"
  )
  equal(
    test_context.start_message(current_test_context, "selected", 1),
    "Testing Tests / SmokeTests · My Mac · 1 selected test",
    "selected tests context message"
  )
  equal(
    test_context.result_message(current_test_context, { passed = 1, failed = 1, skipped = 0 }),
    "Tests failed · Tests / SmokeTests · My Mac · 1 passed, 1 failed",
    "test result context message"
  )
  equal(
    test_context.result_message(current_test_context, { passed = 1, failed = 0, skipped = 0, not_run = 1 }),
    "Tests incomplete · Tests / SmokeTests · My Mac · 1 passed, 1 not run",
    "incomplete test result context message"
  )

  vim.cmd("edit " .. vim.fn.fnameescape(ctx.cursor_source))
  flags.cursor_test_list = true
  vim.api.nvim_win_set_cursor(0, { 6, 0 })
  local cursor_test_run
  xcode.test_at_cursor(function(result, err)
    cursor_test_run = { result = result, error = err }
  end)
  wait_for(function()
    return cursor_test_run ~= nil
  end)
  assert(cursor_test_run.error == nil, vim.inspect(cursor_test_run.error))
  local cursor_call = calls[#calls]
  equal(cursor_call.name, "RunSomeTests", "cursor test tool")
  equal(cursor_call.args.tests[1].targetName, "Tests", "cursor test target")
  equal(cursor_call.args.tests[1].testIdentifier, "Tests/testOne", "cursor test identifier")

  state.invalidate_tests({ test_plans = false })
  flags.cursor_test_list_without_lines = true
  vim.api.nvim_win_set_cursor(0, { 10, 0 })
  local cursor_test_without_line_run
  xcode.test_at_cursor(function(result, err)
    cursor_test_without_line_run = { result = result, error = err }
  end)
  wait_for(function()
    return cursor_test_without_line_run ~= nil
  end)
  assert(cursor_test_without_line_run.error == nil, vim.inspect(cursor_test_without_line_run.error))
  cursor_call = calls[#calls]
  equal(cursor_call.name, "RunSomeTests", "cursor test fallback tool")
  equal(cursor_call.args.tests[1].testIdentifier, "Tests/testTwo", "cursor test fallback identifier")

  vim.api.nvim_win_set_cursor(0, { 12, 0 })
  local missing_cursor_test
  xcode.test_at_cursor(function(result, err)
    missing_cursor_test = { result = result, error = err }
  end)
  wait_for(function()
    return missing_cursor_test ~= nil
  end)
  equal(missing_cursor_test.error.code, "no_test_at_cursor", "cursor outside test error")
  flags.cursor_test_list = false
  flags.cursor_test_list_without_lines = false

  local direct_cursor_item, direct_cursor_err = test_cursor.resolve({
    {
      targetName = "Tests",
      testIdentifier = "Tests/testOne",
      filePath = ctx.cursor_source,
      lineNumber = 5,
    },
  }, { path = ctx.cursor_source, line = 6 })
  equal(direct_cursor_err, nil, "direct cursor resolver error")
  equal(direct_cursor_item.testIdentifier, "Tests/testOne", "direct cursor resolver item")

  local explorer_items
  local original_relative_numbers = vim.wo[0].relativenumber
  vim.wo[0].relativenumber = true
  xcode.test_selected(function(items, err)
    explorer_items = { items = items, error = err }
  end)
  wait_for(function()
    return explorer_items ~= nil
  end)
  assert(explorer_items.error == nil, vim.inspect(explorer_items.error))
  assert(test_explorer.is_open(), "test explorer opened")
  local explorer_list_calls_before_toggle = ctx.call_count("GetTestList")
  test_explorer.toggle()
  assert(not test_explorer.is_open(), "test explorer toggle closes the explorer")
  equal(ctx.call_count("GetTestList"), explorer_list_calls_before_toggle, "closing explorer toggle skips MCP")
  test_explorer.toggle()
  wait_for(function()
    return test_explorer.is_open() and ctx.call_count("GetTestList") > explorer_list_calls_before_toggle
  end)
  local explorer_windows = 0
  local explorer_winid
  for _, winid in ipairs(vim.api.nvim_list_wins()) do
    if vim.api.nvim_win_get_buf(winid) == test_explorer.buffer() then
      explorer_windows = explorer_windows + 1
      explorer_winid = winid
    end
  end
  equal(explorer_windows, 1, "test explorer uses one dedicated window")
  assert(vim.wo[explorer_winid].number, "test explorer shows line numbers")
  assert(vim.wo[explorer_winid].relativenumber, "test explorer inherits relative line numbers")
  equal(
    vim.api.nvim_win_get_width(explorer_winid),
    config.get().test_explorer.width,
    "test explorer width is configurable"
  )
  local explorer_lines = vim.api.nvim_buf_get_lines(test_explorer.buffer(), 0, -1, false)
  assert(table.concat(explorer_lines, "\n"):find("ContentView.swift", 1, true), "test explorer shows source file")
  assert(table.concat(explorer_lines, "\n"):find("testOne", 1, true), "test explorer shows test")
  assert(table.concat(explorer_lines, "\n"):find("Xcode Tests · Tests", 1, true), "test explorer shows scheme")
  assert(table.concat(explorer_lines, "\n"):find("Plan: SmokeTests", 1, true), "test explorer shows test plan")
  test_explorer.select_all()
  equal(#test_explorer.selected_tests(), 2, "test explorer selects all tests")
  equal(test_explorer.selection_summary().count, 2, "test explorer selection summary")
  equal(state.get().test_selection.count, 2, "test selection state")
  local explorer_run
  test_explorer.run_all(function(result, err)
    explorer_run = { result = result, error = err }
  end)
  wait_for(function()
    return explorer_run ~= nil
  end)
  assert(explorer_run.error == nil, vim.inspect(explorer_run.error))
  explorer_lines = vim.api.nvim_buf_get_lines(test_explorer.buffer(), 0, -1, false)
  local explorer_text = table.concat(explorer_lines, "\n")
  assert(explorer_text:find("✔", 1, true), "test explorer shows passed status")
  assert(explorer_text:find("✖", 1, true), "test explorer shows failed status")
  test_explorer.close()
  vim.wo[0].relativenumber = original_relative_numbers

  local all_tests
  test.all(function(result, err)
    all_tests = result
  end)
  wait_for(function()
    return all_tests ~= nil
  end)
  equal(all_tests.passed, 1, "test pass count")
  equal(all_tests.failed, 1, "test failure count")
  equal(all_tests.xcresult_bundle_path, ctx.fixture .. "/Results.xcresult", "xcresult path")
  equal(all_tests.context.test_plan, "SmokeTests", "test result context plan")
  assert(state.get().last_test_run.completed == true, "completed test run is tracked separately from the test list")
  assert(actions.is_available("test.repeat"), "repeat is available after a completed test run")
  equal(status.test_lines()[1], "Test Plan    SmokeTests", "test status plan")
  equal(status.test_lines()[3], "Selected     2", "test status selection")

  do
    flags.partial_test_run = true
    local partial_tests
    test.all(function(result, err)
      partial_tests = { result = result, error = err }
    end)
    wait_for(function()
      return partial_tests ~= nil
    end)
    equal(partial_tests.error, nil, "partial test run has no transport error")
    equal(partial_tests.result.not_run, 1, "not-run test count")
    equal(partial_tests.result.success, false, "partial test run is not successful")
    flags.partial_test_run = false

    flags.full_test_summary = true
    local full_summary_tests
    test.all(function(result, err)
      full_summary_tests = { result = result, error = err }
    end)
    wait_for(function()
      return full_summary_tests ~= nil
    end)
    equal(full_summary_tests.error, nil, "full test summary has no transport error")
    equal(full_summary_tests.result.passed, 1, "full test summary pass count")
    equal(full_summary_tests.result.not_run, 1, "full test summary not-run count")
    equal(full_summary_tests.result.success, false, "full test summary is incomplete")
    flags.full_test_summary = false

    flags.full_test_summary = true
    local original_full_summary = vim.fn.readfile(ctx.full_summary_path)
    vim.fn.delete(ctx.full_summary_path)
    local missing_full_summary_tests
    test.all(function(result, err)
      missing_full_summary_tests = { result = result, error = err }
    end)
    wait_for(function()
      return missing_full_summary_tests ~= nil
    end)
    equal(missing_full_summary_tests.error, nil, "missing full summary keeps the run callback usable")
    equal(missing_full_summary_tests.result.success, false, "missing full summary cannot report success")
    equal(missing_full_summary_tests.result.incomplete, true, "missing full summary marks the result incomplete")
    assert(missing_full_summary_tests.result.full_summary_error ~= nil, "missing full summary exposes the read error")
    vim.fn.writefile(original_full_summary, ctx.full_summary_path)
    flags.full_test_summary = false

    flags.full_test_summary = true
    flags.human_readable_summary = true
    local human_summary_tests
    test.all(function(result, err)
      human_summary_tests = { result = result, error = err }
    end)
    wait_for(function()
      return human_summary_tests ~= nil
    end)
    equal(human_summary_tests.error, nil, "human-readable full summary does not fail the run")
    equal(human_summary_tests.result.success, true, "human-readable full summary preserves inline success")
    assert(
      human_summary_tests.result.full_summary_text:find("Test Suite", 1, true),
      "human-readable full summary is retained for display"
    )
    flags.full_test_summary = false
    flags.human_readable_summary = false
  end

  local failed_test_items = test.failure_items(all_tests.result)
  equal(#failed_test_items, 1, "failed test quickfix count")
  assert(vim.fn.filereadable(failed_test_items[1].filename) == 1, "failed test quickfix path")
  equal(failed_test_items[1].lnum, 38, "failed test failure line")
  assert(failed_test_items[1].text:find("Tests/testTwo", 1, true), "failed test identifier in quickfix")
  assert(
    failed_test_items[1].text:find("XCTest failure: XCTAssertEqual failed", 1, true),
    "failed test message in quickfix"
  )
  local relative_failure_items = test.failure_items({
    results = {
      {
        targetName = "Tests",
        identifier = "Tests/testTwo",
        state = "failed",
        errorMessages = { "App/Sources/ContentView.swift:38 XCTest failure" },
      },
    },
  })
  assert(vim.fn.filereadable(relative_failure_items[1].filename) == 1, "relative test quickfix path")
  equal(relative_failure_items[1].lnum, 38, "relative test failure line")
  local formatted_failure = test.failure_items({
    results = {
      {
        targetName = "AppTests",
        identifier = "ExampleStoreTests/loadsTheFreshBagIntoTheDraft()",
        state = "failed",
        errorMessages = {
          "App/Sources/ContentView.swift:38 "
            .. "ExampleStoreTests/loadsTheFreshBagIntoTheDraft(): "
            .. "Expectation failed: draft.persistedId != bagID "
            .. "draft.persistedId → example-id bagID → example-id",
        },
      },
    },
  })
  equal(
    formatted_failure[1].text,
    "AppTests / ExampleStoreTests/loadsTheFreshBagIntoTheDraft()",
    "assertion details stay below the quickfix item"
  )
  equal(
    formatted_failure[1].user_data.xcode_virtual_lines[1],
    "Expectation failed: draft.persistedId != bagID",
    "formatted expectation"
  )
  equal(
    formatted_failure[1].user_data.xcode_virtual_lines[2],
    "draft.persistedId = example-id",
    "formatted first value"
  )
  equal(formatted_failure[1].user_data.xcode_virtual_lines[3], "bagID = example-id", "formatted second value")
  equal(#formatted_failure, 1, "formatted failure remains one quickfix item")
  local multiple_formatted_failures = test.failure_items({
    results = {
      {
        targetName = "AppTests",
        identifier = "ExampleStoreTests/loadsTheFreshBagIntoTheDraft()",
        state = "failed",
        errorMessages = {
          "App/Sources/ContentView.swift:38 Expectation failed: draft.persistedId != bagID "
            .. "draft.persistedId → example-id bagID → example-id",
          'App/Sources/ContentView.swift:39 Expectation failed: draft.coffee.coffeeLabel != \\"Fresh\\" '
            .. 'draft.coffee.coffeeLabel → \\"Fresh\\" expectedCoffeeLabel → \\"Fresh\\"',
        },
      },
    },
  })
  equal(#multiple_formatted_failures, 2, "multiple assertions get separate quickfix items")
  equal(multiple_formatted_failures[1].lnum, 38, "first assertion location")
  equal(multiple_formatted_failures[2].lnum, 39, "second assertion location")
  equal(
    multiple_formatted_failures[1].user_data.xcode_virtual_lines[1],
    "Expectation failed: draft.persistedId != bagID",
    "first assertion expectation"
  )
  equal(
    multiple_formatted_failures[2].user_data.xcode_virtual_lines[1],
    'Expectation failed: draft.coffee.coffeeLabel != \\"Fresh\\"',
    "second assertion expectation"
  )
  quickfix.set(formatted_failure, "Xcode Tests", true)
  local quickfix_buffer
  for _, win in ipairs(vim.api.nvim_list_wins()) do
    local buffer = vim.api.nvim_win_get_buf(win)
    if vim.bo[buffer].buftype == "quickfix" then
      quickfix_buffer = buffer
      break
    end
  end
  assert(quickfix_buffer ~= nil, "quickfix window opened for formatted failures")
  local quickfix_namespace = vim.api.nvim_get_namespaces()["xcode.quickfix"]
  local quickfix_marks = vim.api.nvim_buf_get_extmarks(quickfix_buffer, quickfix_namespace, 0, -1, { details = true })
  equal(#quickfix_marks, 1, "formatted failure has one virtual display block")
  equal(
    quickfix_marks[1][4].virt_lines[1][1][1],
    "  Expectation failed: draft.persistedId != bagID",
    "virtual expectation line"
  )
  equal(quickfix_marks[1][4].virt_lines[2][1][1], "  draft.persistedId = example-id", "virtual first value line")
  equal(quickfix_marks[1][4].virt_lines[3][1][1], "  bagID = example-id", "virtual second value line")
  equal(quickfix_marks[1][4].virt_lines[1][1][2], "Normal", "failure details stay unselected")
  quickfix.clear(true)

  flags.test_build_error = true
  local failed_test_build
  test.all(function(result, err)
    failed_test_build = { result = result, error = err }
  end)
  wait_for(function()
    return failed_test_build ~= nil
  end)
  equal(failed_test_build.result.error, "Build action failed. Inspect build logs.", "test build error message")
  equal(calls[#calls].name, "GetBuildLog", "test build failure fetches build log")
  flags.test_build_error = false

  local selected_test
  test.some("Tests/testOne", function(result, err)
    selected_test = { result = result, error = err }
  end)
  wait_for(function()
    return selected_test ~= nil
  end)
  local last_call = calls[#calls]
  equal(last_call.name, "RunSomeTests", "selected test tool")
  equal(last_call.args.tests[1].targetName, "Tests", "selected test target")
  equal(#last_call.args.tests, 1, "single test request count")

  local selected_tests
  test.some({ "Tests/testOne", "Tests/testTwo" }, function(result, err)
    selected_tests = { result = result, error = err }
  end)
  wait_for(function()
    return selected_tests ~= nil
  end)
  last_call = calls[#calls]
  equal(last_call.name, "RunSomeTests", "multiple selected test tool")
  equal(#last_call.args.tests, 2, "multiple test request count")
  equal(last_call.args.tests[1].testIdentifier, "Tests/testOne", "first selected test")
  equal(last_call.args.tests[2].testIdentifier, "Tests/testTwo", "second selected test")

  local preview_path
  xcode.preview(function(path)
    preview_path = path
  end)
  wait_for(function()
    return preview_path ~= nil
  end)
  equal(preview_path, ctx.xcode_temp .. "/preview.png", "preview path")

  local stopped
  xcode.stop(function(result, err)
    stopped = { result = result, error = err }
  end)
  wait_for(function()
    return stopped ~= nil
  end)
  equal(state.get().running, false, "stop state")

  local uses_workspace_identifier = false
  for _, call in ipairs(calls) do
    if call.name ~= "XcodeListWorkspaces" and call.args.workspaceIdentifier == "workspace-test" then
      uses_workspace_identifier = true
    end
  end
  assert(uses_workspace_identifier, "headless calls use workspaceIdentifier")

  local get_test_list_calls_before_refresh = 0
  for _, call in ipairs(calls) do
    if call.name == "GetTestList" then
      get_test_list_calls_before_refresh = get_test_list_calls_before_refresh + 1
    end
  end
  local reopened_explorer
  test_explorer.open(function(items, err)
    reopened_explorer = { items = items, error = err }
  end)
  wait_for(function()
    return reopened_explorer ~= nil
  end)
  assert(reopened_explorer.error == nil, vim.inspect(reopened_explorer.error))
  state.set_workspace({
    id = "workspace-test",
    path = ctx.workspace_path,
    scheme = "Tests",
    destination = "Auto Refresh",
  })
  wait_for(function()
    local count = 0
    for _, call in ipairs(calls) do
      if call.name == "GetTestList" then
        count = count + 1
      end
    end
    return count > get_test_list_calls_before_refresh and test_explorer.context().destination == "Auto Refresh"
  end)
  equal(#test_explorer.selected_tests(), 0, "context refresh clears stale selection")
  test_explorer.close()

  state.update({
    last_build = { stale = true },
    last_tests = { stale = true },
    last_console = { stale = true },
    last_preview = { stale = true },
    last_targets = { stale = true },
    last_test_plans = { stale = true },
  })
  state.set_run({ running = true, launch_session_reference = "stale-session" })
  state.set_workspace({ id = "other-workspace", path = ctx.fixture .. "/Other.xcodeproj" })
  equal(state.get().last_build, nil, "build cache resets for a new workspace")
  equal(state.get().last_tests, nil, "test cache resets for a new workspace")
  equal(state.get().last_console, nil, "console cache resets for a new workspace")
  equal(state.get().last_preview, nil, "preview cache resets for a new workspace")
  equal(state.get().last_targets, nil, "target cache resets for a new workspace")
  equal(state.get().last_test_plans, nil, "test plan cache resets for a new workspace")
  equal(state.get().test_selection, nil, "test selection resets for a new workspace")
  equal(state.get().running, false, "run state resets for a new workspace")
  equal(state.get().run.launch_session_reference, nil, "launch session resets for a new workspace")
end
