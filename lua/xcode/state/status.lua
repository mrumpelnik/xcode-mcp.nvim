local M = {}

local function redact_device_values(value, key, seen)
  if type(key) == "string" then
    local normalized = key:lower():gsub("[_%-]", "")
    if
      normalized == "environmentvariables"
      or normalized == "commandlinearguments"
      or normalized == "interactionsessionkey"
      or normalized == "interactsessionkey"
      or normalized == "sessionkey"
      or normalized == "sessionidentifier"
      or normalized == "environment"
      or normalized == "env"
      or normalized == "arguments"
      or normalized == "argv"
      or normalized == "password"
      or normalized == "passwords"
      or normalized == "secret"
      or normalized == "secrets"
      or normalized == "credential"
      or normalized == "credentials"
      or normalized == "token"
      or normalized == "tokens"
      or normalized == "apikey"
      or normalized == "auth"
    then
      return "[redacted]"
    end
  end
  if type(value) ~= "table" then
    return value
  end
  seen = seen or {}
  if seen[value] then
    return "[redacted]"
  end
  seen[value] = true
  local result = {}
  if vim.islist(value) then
    for _, item in ipairs(value) do
      table.insert(result, redact_device_values(item, nil, seen))
    end
  else
    for child_key, child_value in pairs(value) do
      result[child_key] = redact_device_values(child_value, child_key, seen)
    end
  end
  seen[value] = nil
  return result
end

local function compact_operation(value)
  if type(value) ~= "table" then
    return value
  end
  local result = {}
  for _, key in ipairs({ "id", "name", "phase", "uncertain", "stale", "error", "started_at" }) do
    if value[key] ~= nil then
      result[key] = vim.deepcopy(value[key])
    end
  end
  return result
end

local function compact_operations(values)
  local result = {}
  for name, operation in pairs(values or {}) do
    result[name] = compact_operation(operation)
  end
  return result
end

local function public_operation(value)
  local result = redact_device_values(value)
  if type(result) == "table" and result.name == "device" then
    -- Device operation results are retained internally only. The public
    -- session summary contains the explicitly safe inspection fields.
    result.result = nil
  end
  return result
end

local function public_operations(values)
  local result = {}
  for name, operation in pairs(values or {}) do
    result[name] = public_operation(operation)
  end
  return result
end

local function compact_last_build(value)
  if type(value) ~= "table" then
    return value
  end
  local result = {}
  for _, key in ipairs({ "success", "uncertain", "error", "diagnostics_error" }) do
    if value[key] ~= nil then
      result[key] = vim.deepcopy(value[key])
    end
  end
  return result
end

local function compact_last_tests(value)
  if type(value) ~= "table" then
    return value
  end
  local result = {}
  for _, key in ipairs({ "success", "passed", "failed", "skipped", "not_run", "incomplete", "full_summary_error" }) do
    if value[key] ~= nil then
      result[key] = vim.deepcopy(value[key])
    end
  end
  return result
end

function M.build(data, options)
  options = options or {}
  local detailed = options.details ~= false
  local workspace = data.workspace or {}
  local tests = data.last_tests or {}
  local test_items = tests.items or {}
  local enabled_tests = 0
  for _, item in ipairs(test_items) do
    if item.isEnabled ~= false then
      enabled_tests = enabled_tests + 1
    end
  end
  local test_plans = data.last_test_plans or {}
  local test_context = tests.context or {}
  local selection = data.test_selection or {}
  local uses_test_plans = test_plans.result and test_plans.result.usesTestPlans
  if uses_test_plans == nil then
    uses_test_plans = test_context.uses_test_plans
  end
  local operations = detailed and public_operations(data.operations) or compact_operations(data.operations)
  local stale_operations = detailed and public_operations(data.stale_operations)
    or compact_operations(data.stale_operations)
  local last_operation = detailed and public_operation(data.last_operation) or compact_operation(data.last_operation)
  local result = {
    workspace = workspace.path,
    workspace_id = workspace.id,
    scheme = workspace.scheme,
    destination = workspace.destination,
    test_plan = test_plans.active or test_context.test_plan,
    uses_test_plans = uses_test_plans,
    test_total = #test_items,
    test_enabled = enabled_tests,
    test_selected = selection.count or 0,
    building = data.building,
    running = data.running,
    mcp_progress = vim.deepcopy(data.mcp_progress),
    operations = operations,
    stale_operations = stale_operations,
    last_operation = last_operation,
    last_build = detailed and vim.deepcopy(data.last_build) or compact_last_build(data.last_build),
    last_tests = detailed and vim.deepcopy(data.last_tests) or compact_last_tests(data.last_tests),
  }
  if detailed then
    result.last_run = vim.deepcopy(data.last_run)
    result.last_test_run = vim.deepcopy(data.last_test_run)
    result.last_dap = vim.deepcopy(data.last_dap)
    result.last_schemes = vim.deepcopy(data.last_schemes)
    result.last_destinations = vim.deepcopy(data.last_destinations)
    result.last_test_plans = vim.deepcopy(data.last_test_plans)
    result.last_console = vim.deepcopy(data.last_console)
    result.last_issues = vim.deepcopy(data.last_issues)
    result.last_targets = vim.deepcopy(data.last_targets)
    result.last_target_settings = vim.deepcopy(data.last_target_settings)
    result.last_preview = vim.deepcopy(data.last_preview)
    result.last_device = redact_device_values(data.last_device)
    result.capabilities = vim.deepcopy(data.capabilities)
  end
  return result
end

return M
