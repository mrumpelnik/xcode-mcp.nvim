local state = require("xcode.state")

local M = {}

local function non_empty(value)
  return value ~= nil and value ~= ""
end

local function display_value(value)
  if type(value) == "string" or type(value) == "number" then
    return non_empty(value) and tostring(value) or nil
  end
  if type(value) ~= "table" then
    return nil
  end
  for _, key in ipairs({ "displayTitle", "name", "testPlanName", "schemeName", "identifier", "path" }) do
    if non_empty(value[key]) then
      return tostring(value[key])
    end
  end
  return nil
end

local function result_value(result, keys)
  if type(result) ~= "table" then
    return nil
  end
  for _, key in ipairs(keys) do
    local value = display_value(result[key])
    if value then
      return value
    end
  end
  return nil
end

local function count_tests(items)
  local total = 0
  local enabled = 0
  for _, item in ipairs(items or {}) do
    total = total + 1
    if item.isEnabled ~= false then
      enabled = enabled + 1
    end
  end
  return total, enabled
end

local function selection_count(selection)
  if type(selection) == "number" then
    return selection
  end
  if type(selection) == "table" then
    if type(selection.count) == "number" then
      return selection.count
    end
    if type(selection.items) == "table" then
      return #selection.items
    end
  end
  return 0
end

local function active_plan_item(test_plans)
  if type(test_plans) ~= "table" then
    return nil
  end
  if type(test_plans.active_item) == "table" then
    return test_plans.active_item
  end
  for _, item in ipairs(test_plans.items or {}) do
    if item.active then
      return item
    end
  end
  return nil
end

function M.snapshot(result, options)
  options = options or {}
  local data = state.get()
  local workspace = data.workspace or {}
  local tests = data.last_tests or {}
  local cached_context = tests.context or {}
  local test_plans = data.last_test_plans or {}
  local plan_item = active_plan_item(test_plans)
  local plan_result = test_plans.result
  local list_result = tests.result
  local items = options.items or tests.items or {}
  local total, enabled = count_tests(items)
  local selected = options.selected
  if selected == nil then
    selected = data.test_selection
  end

  local scheme = result_value(result, { "schemeName", "scheme", "activeScheme", "activeSchemeName" })
    or cached_context.scheme
    or result_value(list_result, { "schemeName", "scheme", "activeScheme", "activeSchemeName" })
    or workspace.scheme
  local destination = result_value(result, {
    "destination",
    "activeDestination",
    "activeRunDestination",
    "activeDestinationDisplayTitle",
  }) or cached_context.destination or workspace.destination
  local test_plan = result_value(result, {
    "testPlanName",
    "activeTestPlanName",
    "testPlan",
    "activeTestPlan",
  }) or cached_context.test_plan or test_plans.active or result_value(plan_result, {
    "testPlanName",
    "activeTestPlanName",
    "testPlan",
    "activeTestPlan",
  }) or display_value(plan_item)
  local uses_test_plans = result and result.usesTestPlans
  if uses_test_plans == nil then
    uses_test_plans = cached_context.uses_test_plans
  end
  if uses_test_plans == nil and type(plan_result) == "table" then
    uses_test_plans = plan_result.usesTestPlans
  end

  return {
    workspace_id = cached_context.workspace_id or workspace.id,
    workspace_path = cached_context.workspace_path or workspace.path,
    scheme = scheme,
    destination = destination,
    test_plan = test_plan,
    test_plan_path = cached_context.test_plan_path or (plan_item and plan_item.path),
    uses_test_plans = uses_test_plans,
    total = total,
    enabled = enabled,
    selected = selection_count(selected),
  }
end

function M.key(context)
  context = context or M.snapshot()
  local uses_test_plans = context.uses_test_plans == nil and "" or tostring(context.uses_test_plans)
  return table.concat({
    tostring(context.workspace_id or ""),
    tostring(context.workspace_path or ""),
    tostring(context.scheme or ""),
    tostring(context.destination or ""),
    tostring(context.test_plan or ""),
    tostring(context.test_plan_path or ""),
    uses_test_plans,
  }, "\0")
end

function M.current()
  return M.snapshot()
end

function M.scope(context)
  context = context or M.current()
  local scope = context.scheme or "project"
  if context.test_plan and context.test_plan ~= "" then
    return scope .. " / " .. context.test_plan
  end
  if context.uses_test_plans == false then
    return scope .. " / scheme test settings"
  end
  return scope
end

local function destination_suffix(context)
  if context.destination and context.destination ~= "" then
    return " · " .. context.destination
  end
  return ""
end

function M.start_message(context, mode, count)
  context = context or M.current()
  local amount
  if mode == "selected" then
    count = count or context.selected
    amount = tostring(count or 0) .. " selected test" .. ((count or 0) == 1 and "" or "s")
  elseif (context.enabled or 0) > 0 then
    amount = "all " .. context.enabled .. " enabled tests"
  else
    amount = "all enabled tests"
  end
  return "Testing " .. M.scope(context) .. destination_suffix(context) .. " · " .. amount
end

function M.result_message(context, result_summary, call_err, build_log_err)
  context = context or M.current()
  result_summary = result_summary or {}
  local prefix
  if call_err then
    prefix = build_log_err and "Tests failed" or "Tests failed during build"
  elseif (result_summary.failed or 0) > 0 then
    prefix = "Tests failed"
  elseif (result_summary.not_run or 0) > 0 or result_summary.incomplete then
    prefix = "Tests incomplete"
  else
    prefix = "Tests passed"
  end

  local details = {}
  if result_summary.passed and result_summary.passed > 0 then
    table.insert(details, result_summary.passed .. " passed")
  end
  if result_summary.failed and result_summary.failed > 0 then
    table.insert(details, result_summary.failed .. " failed")
  end
  if result_summary.skipped and result_summary.skipped > 0 then
    table.insert(details, result_summary.skipped .. " skipped")
  end
  if result_summary.not_run and result_summary.not_run > 0 then
    table.insert(details, result_summary.not_run .. " not run")
  end
  if result_summary.full_summary_error then
    table.insert(details, result_summary.full_summary_error)
  end
  if #details == 0 and call_err then
    table.insert(details, "no results")
  end

  local message = prefix .. " · " .. M.scope(context) .. destination_suffix(context)
  if #details > 0 then
    message = message .. " · " .. table.concat(details, ", ")
  end
  return message
end

return M
