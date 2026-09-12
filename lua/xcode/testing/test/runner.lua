local config = require("xcode.config")
local mcp = require("xcode.mcp")
local output = require("xcode.testing.test.output")
local results = require("xcode.testing.test.results")
local operations = require("xcode.operations")
local context = require("xcode.context")
local state = require("xcode.state")
local test_context = require("xcode.testing.context")
local test_cursor = require("xcode.testing.cursor")
local test_plans = require("xcode.testing.plans")
local workspace = require("xcode.project.workspace")
local notify = require("xcode.ui.notify")
local select = require("xcode.ui.select")
local quickfix = require("xcode.ui.quickfix")
local artifacts = require("xcode.artifacts")
local scratch = require("xcode.ui.scratch")

local M = {}
local run_generation = 0

local function test_line(item)
  if item.targetName and item.targetName ~= "" then
    return item.targetName .. " / " .. item.testIdentifier
  end
  return item.testIdentifier
end

local function with_test_plan_context(callback)
  if test_plans.is_current() then
    callback(nil)
    return
  end
  test_plans.list(function(_, err)
    if err then
      callback(err)
      return
    end
    callback(nil)
  end)
end

local function item_matches(item, query)
  if query == nil or query == "" then
    return true
  end
  if type(query) == "function" then
    return query(item) == true
  end
  query = tostring(query):lower()
  for _, value in ipairs({ item.testIdentifier, item.name, item.targetName, item.filePath }) do
    if value and tostring(value):lower():find(query, 1, true) then
      return true
    end
  end
  return false
end

local function filter_items(items, query, filter)
  if (query == nil or query == "") and (filter == nil or filter == "") then
    return vim.deepcopy(items or {})
  end
  local filtered = {}
  for _, item in ipairs(items or {}) do
    local matches_query = item_matches(item, query)
    local matches_filter = true
    if filter == "enabled" then
      matches_filter = item.isEnabled ~= false
    elseif filter == "disabled" then
      matches_filter = item.isEnabled == false
    elseif type(filter) == "function" then
      matches_filter = filter(item) == true
    elseif filter ~= nil and filter ~= "" then
      matches_filter = item_matches(item, filter)
    end
    if matches_query and matches_filter then
      table.insert(filtered, vim.deepcopy(item))
    end
  end
  return filtered
end

local function list_tests(callback, opts)
  local request_context = state.context_key()
  workspace.call("GetTestList", {}, function(result, err, response_context)
    local metadata = context.with_result(response_context or state.context_snapshot(), result)
    if not state.matches_context(response_context or request_context) then
      callback(nil, state.stale_error("Xcode test list"))
      return
    end
    if err then
      callback(nil, err)
      return
    end
    output.items_async(result, function(items, items_err)
      if not state.matches_context(response_context or request_context) then
        callback(nil, state.stale_error("Xcode test list"))
        return
      end
      if items_err then
        callback(nil, items_err, metadata)
        return
      end
      state.update({
        last_tests = {
          items = items,
          result = result,
          context = test_context.snapshot(result, { items = items }),
        },
      })
      callback(filter_items(items, opts and opts.search, opts and opts.filter), nil, metadata)
    end)
  end)
end

function M.list(first, second)
  local opts, callback
  if type(first) == "function" or first == nil then
    callback = first or function() end
    opts = type(second) == "table" and second or {}
  else
    opts = type(first) == "table" and first or {}
    callback = second or function() end
  end
  with_test_plan_context(function(plan_err)
    if plan_err then
      callback(nil, plan_err)
      return
    end
    list_tests(callback, opts)
  end)
end

local function begin_test_operation(mode, count)
  return operations.begin("test", state.context_snapshot(), {
    mode = mode,
    selected_count = count,
  })
end

local function with_selected_workspace(callback, on_error)
  return workspace.require_selected(function(_, err)
    if err then
      if on_error then
        on_error(err)
      end
      return
    end
    workspace.warn_if_buffer_outside()
    callback()
  end)
end

local function finish_test_operation(operation, details)
  operations.finish("test", operation, details)
end

local function mark_uncertain(operation, err, details)
  operations.uncertain("test", operation, err, details, mcp.error_message)
end

local function operation_is_active(operation)
  local active = operations.current("test")
  return operation == nil or (active ~= nil and active.id == operation.id)
end

local function operation_context_is_current(operation)
  if not operation_is_active(operation) then
    return false
  end
  if type(operation) ~= "table" or type(operation.context) ~= "table" then
    return true
  end
  local current = state.context_snapshot()
  for _, key in ipairs({ "workspace_id", "workspace_path", "scheme", "destination" }) do
    if tostring(operation.context[key] or "") ~= tostring(current[key] or "") then
      return false
    end
  end
  return true
end

local function request_may_still_be_running(err)
  return mcp.may_still_be_running(err)
end

local function report_run(result_summary, err, issues, build_log_err, run_context, callback)
  if run_context and test_context.key(run_context) ~= test_context.key(test_context.current()) then
    callback(result_summary, state.stale_error("Xcode test run"))
    return
  end
  if #issues > 0 and config.get().quickfix.open_on_error then
    quickfix.set(issues, "Xcode Tests", true)
  elseif #issues == 0 or (not err and result_summary.success) then
    quickfix.clear(true)
  end

  local message = test_context.result_message(run_context, result_summary, err, build_log_err)
  if err then
    notify.error(message .. ": " .. mcp.error_message(err))
  elseif not result_summary.success then
    notify.error(message)
  else
    notify.info(message)
  end
  callback(result_summary, err)
end

local function compact_test_result(result)
  if type(result) ~= "table" then
    return result
  end
  local compact = vim.deepcopy(result)
  for _, key in ipairs({ "results", "testResults", "tests" }) do
    compact[key] = nil
  end
  return compact
end

local function finish_run(result, err, callback, run_context, generation, operation)
  if generation ~= run_generation then
    local result_summary = results.summary(result, err)
    result_summary.stale = true
    if request_may_still_be_running(err) then
      mark_uncertain(operation, err)
      result_summary.uncertain = true
    else
      finish_test_operation(operation, { phase = "stale", stale = true })
    end
    callback(result_summary, state.stale_error("Xcode test run"))
    return
  end
  output.merge_summary_async(result, function(full_result, full_summary_err)
    if generation ~= run_generation then
      local result_summary = results.summary(full_result, err)
      result_summary.stale = true
      finish_test_operation(operation, { phase = "stale", stale = true })
      callback(result_summary, state.stale_error("Xcode test run"))
      return
    end

    result = full_result
    local result_summary = results.summary(result, err)
    if type(result) == "table" then
      result_summary.full_summary_text = result.full_summary_text
      result_summary.full_summary_error = result.full_summary_error
    end
    if full_summary_err then
      result_summary.success = false
      result_summary.incomplete = true
      result_summary.full_summary_error = mcp.error_message(full_summary_err)
    elseif type(full_result) == "table" and full_result.full_summary_error then
      result_summary.full_summary_error = full_result.full_summary_error
    end
    local stale = run_context and test_context.key(run_context) ~= test_context.key(test_context.current())
    result_summary.context = run_context or test_context.current()
    result_summary.stale = stale == true
    if stale then
      if request_may_still_be_running(err) then
        result_summary.uncertain = true
        mark_uncertain(operation, err, { success = false })
        notify.warn("Test request ended before Xcode confirmed completion; the test operation may still be running")
        callback(result_summary, err)
        return
      end
      finish_test_operation(operation, { phase = "stale", stale = true })
      callback(result_summary, state.stale_error("Xcode test run"))
      return
    end
    local last_tests = vim.tbl_extend("force", {}, state.get().last_tests or {}, result_summary)
    last_tests.result = compact_test_result(result)
    last_tests.context = run_context or last_tests.context or test_context.current()
    last_tests.mode = operation and operation.mode or last_tests.mode or "all"
    last_tests.selected_tests = operation and vim.deepcopy(operation.selected_tests) or last_tests.selected_tests
    local updates = { last_tests = last_tests }
    if not err then
      updates.last_test_run = {
        completed = true,
        context = vim.deepcopy(run_context or last_tests.context or test_context.current()),
        mode = operation and operation.mode or last_tests.mode or "all",
        selected_tests = operation and vim.deepcopy(operation.selected_tests)
          or vim.deepcopy(last_tests.selected_tests),
      }
    end
    state.update(updates)

    local issues = quickfix.to_items(result)
    if result_summary.failed > 0 then
      vim.list_extend(issues, results.failure_items(result))
    end

    if err then
      -- RunAllTests/RunSomeTests can fail before returning results when their
      -- test build fails. Xcode directs clients to GetBuildLog for diagnostics.
      local run_uncertain = request_may_still_be_running(err)
      if run_uncertain then
        -- GetBuildLog is useful for diagnostics, but it cannot reconcile an
        -- earlier RunAllTests/RunSomeTests request that timed out.
        mark_uncertain(operation, err, { success = false })
      end
      local request_context = state.context_key()
      workspace.call("GetBuildLog", { severity = "remark" }, function(log_result, log_err, context)
        local log_uncertain = request_may_still_be_running(log_err)
        local uncertain_error = (run_uncertain and err) or (log_uncertain and log_err) or err or log_err
        if
          generation ~= run_generation
          or not state.matches_context(context or request_context)
          or test_context.key(run_context) ~= test_context.key(test_context.current())
        then
          if run_uncertain or log_uncertain then
            mark_uncertain(operation, uncertain_error)
          else
            finish_test_operation(operation, { phase = "stale", stale = true })
          end
          callback(result_summary, state.stale_error("Xcode test run"))
          return
        end
        vim.list_extend(issues, quickfix.to_items(log_result))
        if run_uncertain or log_uncertain then
          result_summary.uncertain = true
          mark_uncertain(operation, uncertain_error, {
            success = false,
            artifacts = result_summary.artifacts,
          })
          notify.warn("Test request ended before Xcode confirmed completion; the test operation may still be running")
        else
          finish_test_operation(operation, {
            phase = "failed",
            success = false,
            error = mcp.error_message(err),
            artifacts = result_summary.artifacts,
          })
        end
        report_run(result_summary, err, issues, log_err, run_context, callback)
      end)
      return
    end

    finish_test_operation(operation, {
      phase = result_summary.success and "completed" or "failed",
      success = result_summary.success,
      artifacts = result_summary.artifacts,
    })
    if request_may_still_be_running(err) or request_may_still_be_running(full_summary_err) then
      notify.warn("Test request ended before Xcode confirmed completion; the test operation may still be running")
    end
    report_run(result_summary, nil, issues, nil, run_context, callback)
  end)
end

function M.all(callback)
  callback = callback or function() end
  return with_selected_workspace(function()
    local operation, operation_err = begin_test_operation("all")
    if operation_err then
      notify.warn(operation_err.message)
      callback(nil, operation_err)
      return
    end
    run_generation = run_generation + 1
    local generation = run_generation
    with_test_plan_context(function(plan_err)
      if not operation_context_is_current(operation) then
        callback(nil, state.stale_error("Xcode test run"))
        return
      end
      if generation ~= run_generation then
        finish_test_operation(operation, { phase = "stale", stale = true })
        callback(nil, state.stale_error("Xcode test run"))
        return
      end
      if not operation_context_is_current(operation) then
        callback(nil, state.stale_error("Xcode test run"))
        return
      end
      if plan_err then
        finish_test_operation(operation, { phase = "failed", error = mcp.error_message(plan_err) })
        notify.error("could not prepare test context: " .. mcp.error_message(plan_err))
        callback(nil, plan_err)
        return
      end
      local run_context = test_context.current()
      operations.update("test", operation, { context = run_context, phase = "running", mode = "all" })
      notify.info(test_context.start_message(run_context, "all"))
      workspace.call("RunAllTests", {}, function(result, err)
        finish_run(result, err, callback, run_context, generation, operation)
      end)
    end)
  end, function(err)
    callback(nil, err)
  end)
end

local function resolve_test(value, items)
  if type(value) == "table" and (value.testIdentifier or value.identifier) then
    return {
      targetName = value.targetName or value.target,
      testIdentifier = value.testIdentifier or value.identifier,
    }
  end
  if type(value) == "string" then
    for _, item in ipairs(items or {}) do
      if item.testIdentifier == value or item.name == value then
        return { targetName = item.targetName, testIdentifier = item.testIdentifier }
      end
    end
  end
  return nil
end

local function resolve_tests(value, items)
  if type(value) ~= "table" or value.testIdentifier or value.identifier then
    local resolved = resolve_test(value, items)
    return resolved and { resolved } or nil
  end

  local resolved = {}
  for _, candidate in ipairs(value) do
    local test = resolve_test(candidate, items)
    if test then
      table.insert(resolved, test)
    end
  end
  return #resolved > 0 and resolved or nil
end

local function run_some_tests(tests, callback, label, generation, operation)
  if not operation_context_is_current(operation) then
    callback(nil, state.stale_error("Xcode test run"))
    return
  end
  if not tests or #tests == 0 then
    local err = { message = "no test selected", code = "no_test_selected" }
    finish_test_operation(operation, { phase = "failed", error = err.message })
    notify.warn(err.message)
    callback(nil, err)
    return
  end
  if not operation then
    local operation_err
    operation, operation_err = begin_test_operation("selected", #tests)
    if operation_err then
      notify.warn(operation_err.message)
      callback(nil, operation_err)
      return
    end
  end
  generation = generation or (run_generation + 1)
  run_generation = generation
  with_test_plan_context(function(plan_err)
    if generation ~= run_generation then
      finish_test_operation(operation, { phase = "stale", stale = true })
      callback(nil, state.stale_error("Xcode test run"))
      return
    end
    if not operation_context_is_current(operation) then
      callback(nil, state.stale_error("Xcode test run"))
      return
    end
    if plan_err then
      finish_test_operation(operation, { phase = "failed", error = mcp.error_message(plan_err) })
      notify.error("could not prepare test context: " .. mcp.error_message(plan_err))
      callback(nil, plan_err)
      return
    end
    local run_context = test_context.snapshot(nil, { selected = #tests })
    operations.update("test", operation, {
      context = run_context,
      phase = "running",
      selected_count = #tests,
      selected_tests = vim.deepcopy(tests),
      mode = "selected",
    })
    local message = test_context.start_message(run_context, "selected", #tests)
    if label and label ~= "" then
      message = message .. " · " .. label
    end
    notify.info(message)
    workspace.call("RunSomeTests", { tests = tests }, function(result, err)
      finish_run(result, err, callback, run_context, generation, operation)
    end)
  end)
end

function M.some(value, callback)
  callback = callback or function() end

  if value == nil then
    local err = { message = "open the Xcode test explorer to select tests" }
    notify.warn(err.message)
    callback(nil, err)
    return
  end

  return with_selected_workspace(function()
    local operation, operation_err = begin_test_operation("selected")
    if operation_err then
      notify.warn(operation_err.message)
      callback(nil, operation_err)
      return
    end

    run_generation = run_generation + 1
    local generation = run_generation

    with_test_plan_context(function(plan_err)
      if not operation_context_is_current(operation) then
        callback(nil, state.stale_error("Xcode test run"))
        return
      end
      if generation ~= run_generation then
        finish_test_operation(operation, { phase = "stale", stale = true })
        callback(nil, state.stale_error("Xcode test run"))
        return
      end
      if plan_err then
        finish_test_operation(operation, { phase = "failed", error = mcp.error_message(plan_err) })
        notify.error("could not prepare test context: " .. mcp.error_message(plan_err))
        callback(nil, plan_err)
        return
      end

      local last_tests = state.get().last_tests
      local cached = last_tests and last_tests.items or nil
      local resolved = resolve_tests(value, cached)
      if resolved then
        operations.update("test", operation, { selected_count = #resolved })
        run_some_tests(resolved, callback, nil, generation, operation)
        return
      end

      M.list(function(items, err)
        if not operation_context_is_current(operation) then
          callback(nil, state.stale_error("Xcode test run"))
          return
        end
        if generation ~= run_generation then
          finish_test_operation(operation, { phase = "stale", stale = true })
          callback(nil, state.stale_error("Xcode test run"))
          return
        end
        if err then
          finish_test_operation(operation, { phase = "failed", error = mcp.error_message(err) })
          notify.error("could not retrieve test list: " .. mcp.error_message(err))
          callback(nil, err)
          return
        end
        if #items == 0 then
          local no_test_error = { message = "no test selected", code = "no_test_selected" }
          finish_test_operation(operation, { phase = "failed", error = no_test_error.message })
          notify.warn(no_test_error.message)
          callback(nil, no_test_error)
          return
        end
        local selected = resolve_tests(value, items)
        operations.update("test", operation, { selected_count = selected and #selected or 0 })
        run_some_tests(selected, callback, nil, generation, operation)
      end)
    end)
  end, function(err)
    callback(nil, err)
  end)
end

local function cursor_test_items(item)
  return {
    {
      targetName = item.targetName,
      testIdentifier = item.testIdentifier,
    },
  }
end

local function report_cursor_error(err, callback)
  notify.warn(err.message or "no test found at cursor")
  callback(nil, err)
end

local function run_cursor_test(item, callback, operation)
  run_some_tests(cursor_test_items(item), callback, test_line(item), nil, operation)
end

local function select_cursor_test(candidates, callback, operation)
  select.select(candidates, {
    prompt = "Select Test at Cursor",
    kind = "xcode-test",
    format_item = test_line,
  }, function(item)
    if not item then
      finish_test_operation(operation, { phase = "cancelled" })
      callback(nil, nil)
      return
    end
    run_cursor_test(item, callback, operation)
  end)
end

function M.at_cursor(callback)
  callback = callback or function() end
  return with_selected_workspace(function()
    local operation, operation_err = begin_test_operation("selected")
    if operation_err then
      notify.warn(operation_err.message)
      callback(nil, operation_err)
      return
    end

    local function resolve(items, refresh)
      local item, err = test_cursor.resolve(items)
      if item then
        run_cursor_test(item, callback, operation)
        return
      end
      if err and err.code == "ambiguous_test" then
        select_cursor_test(err.candidates or {}, callback, operation)
        return
      end
      if refresh and err and err.code == "no_test_at_cursor" then
        M.list(function(refreshed, list_err)
          if not operation_is_active(operation) then
            callback(nil, state.stale_error("Xcode test run"))
            return
          end
          if list_err then
            finish_test_operation(operation, { phase = "failed", error = mcp.error_message(list_err) })
            notify.error("could not retrieve test list: " .. mcp.error_message(list_err))
            callback(nil, list_err)
            return
          end
          resolve(refreshed, false)
        end)
        return
      end
      finish_test_operation(operation, { phase = "failed", error = (err and err.message) or "no test found at cursor" })
      report_cursor_error(err or { message = "no test found at cursor" }, callback)
    end

    local last_tests = state.get().last_tests
    if last_tests and type(last_tests.items) == "table" then
      resolve(last_tests.items, true)
      return
    end
    M.list(function(items, err)
      if not operation_is_active(operation) then
        callback(nil, state.stale_error("Xcode test run"))
        return
      end
      if err then
        finish_test_operation(operation, { phase = "failed", error = mcp.error_message(err) })
        notify.error("could not retrieve test list: " .. mcp.error_message(err))
        callback(nil, err)
        return
      end
      resolve(items, false)
    end)
  end, function(err)
    callback(nil, err)
  end)
end

function M.search(query, callback)
  callback = callback or function() end
  local cached = state.get().last_tests
  if cached and state.matches_context(cached.context) then
    callback(filter_items(cached.items, query), nil, context.with_result(cached.context, cached.result))
    return
  end
  M.list({ search = query }, callback)
end

M.filter = M.search

function M.show_search(query, callback)
  callback = callback or function() end
  M.search(query, function(items, err, result)
    if err then
      callback(nil, err)
      return
    end
    local lines = { "Xcode Tests", string.rep("─", 48), "", "Search  " .. tostring(query or ""), "" }
    if #items == 0 then
      table.insert(lines, "No matching tests")
    else
      for _, item in ipairs(items) do
        table.insert(lines, (item.targetName and item.targetName .. " / " or "") .. item.testIdentifier)
      end
    end
    scratch.open("xcode.test_search", "Xcode Tests", lines, { filetype = "xcode-test-search" })
    callback(items, nil, result)
  end)
end

function M.complete(arglead)
  arglead = (arglead or ""):lower()
  local cached = state.get().last_tests
  local values = {}
  local seen = {}
  for _, item in ipairs(cached and cached.items or {}) do
    for _, value in ipairs({ item.testIdentifier, item.name }) do
      if value then
        value = tostring(value)
        if (arglead == "" or value:lower():find(arglead, 1, true) == 1) and not seen[value] then
          seen[value] = true
          table.insert(values, value)
        end
      end
    end
  end
  table.sort(values)
  return values
end

M.complete_test = M.complete

function M.repeat_last(callback)
  callback = callback or function() end
  local last = state.get().last_test_run
  if type(last) ~= "table" then
    local err = { message = "no previous Xcode test run to repeat", code = "no_previous_operation" }
    notify.warn(err.message)
    callback(nil, err)
    return
  end
  if last.completed ~= true then
    local err = { message = "no previous Xcode test run to repeat", code = "no_previous_operation" }
    notify.warn(err.message)
    callback(nil, err)
    return
  end
  if last.context and not state.matches_context(last.context) then
    callback(nil, state.stale_error("Xcode repeated test run"))
    return
  end
  if last.mode == "selected" and type(last.selected_tests) == "table" and #last.selected_tests > 0 then
    return M.some(last.selected_tests, callback)
  end
  return M.all(callback)
end

function M.artifacts(result)
  result = result or state.get().last_tests
  return artifacts.collect(result)
end

function M.read_artifact(kind, callback, result)
  callback = callback or function() end
  local path = artifacts.path(result or state.get().last_tests, kind)
  artifacts.read_async(path, { kind = kind }, callback)
end

function M.open_artifact(kind, result)
  return artifacts.open_from_result(result or state.get().last_tests, kind)
end

function M.open_console_log(callback, result)
  callback = callback or function() end
  local path = artifacts.path(result or state.get().last_tests, "full_console_logs_path")
  artifacts.read_async(path, { kind = "full_console_logs_path" }, function(lines, err)
    if err then
      callback(nil, err)
      return
    end
    scratch.open("xcode.test_console", "Xcode Test Console", lines, { filetype = "xcode-test-console" })
    callback(lines, nil)
  end)
end

return M
