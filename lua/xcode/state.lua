local M = {}
local context = require("xcode.context")
local status = require("xcode.state.status")
local next_operation_id = 0
local MAX_STALE_OPERATIONS = 32

local initial = {
  workspace = nil,
  operations = {},
  stale_operations = {},
  operation_sequence = 0,
  building = false,
  build_guard = nil,
  running = false,
  run = {
    running = false,
  },
  last_build = nil,
  last_run = nil,
  last_test_run = nil,
  last_dap = nil,
  last_operation = nil,
  last_workspaces = nil,
  last_schemes = nil,
  last_destinations = nil,
  last_tests = nil,
  last_console = nil,
  last_preview = nil,
  last_targets = nil,
  last_target_settings = nil,
  last_test_plans = nil,
  last_issues = nil,
  last_device = nil,
  test_selection = nil,
  capabilities = nil,
  mcp_progress = nil,
}

local data = vim.deepcopy(initial)

local function notify_changed()
  if not vim.api or type(vim.api.nvim_exec_autocmds) ~= "function" then
    return
  end

  pcall(vim.api.nvim_exec_autocmds, "User", {
    pattern = "XcodeStateChanged",
    modeline = false,
  })
end

function M.reset()
  data = vim.deepcopy(initial)
  data.operation_sequence = next_operation_id
  notify_changed()
end

function M.get()
  return data
end

function M.snapshot()
  return vim.deepcopy(data)
end

local function apply_run(values)
  data.run = vim.deepcopy(values or { running = false })
  data.run.running = data.run.running == true
  data.running = data.run.running
end

local function clear_test_context_state()
  data.last_test_run = nil
  data.last_tests = nil
  data.test_selection = nil
end

local function archive_context_operations()
  for name, operation in pairs(data.operations) do
    local stale = vim.deepcopy(operation)
    stale.phase = "stale"
    stale.stale = true
    stale.context_changed = true
    stale.archived_name = name
    table.insert(data.stale_operations, stale)
  end
  while #data.stale_operations > MAX_STALE_OPERATIONS do
    table.remove(data.stale_operations, 1)
  end
  data.operations = {}
end

local function clear_context_state()
  data.last_build = nil
  data.last_run = nil
  clear_test_context_state()
  data.last_dap = nil
  data.last_console = nil
  data.last_preview = nil
  data.last_targets = nil
  data.last_target_settings = nil
  data.last_test_plans = nil
  data.last_schemes = nil
  data.last_destinations = nil
  data.last_issues = nil
  data.last_operation = nil
  archive_context_operations()
  data.building = false
  apply_run({ running = false })
  -- Device sessions are independent resources. Keep their key so the caller
  -- can explicitly end a workspace-bound session after changing context.
end

function M.update(values)
  values = values or {}
  for key, value in pairs(values) do
    if key ~= "run" and key ~= "running" then
      data[key] = value
    end
  end

  if values.run ~= nil then
    apply_run(values.run)
  elseif values.running ~= nil then
    apply_run({ running = values.running })
  end
  notify_changed()
  return data
end

function M.set_workspace(workspace)
  if context.workspace_context_key(data.workspace) ~= context.workspace_context_key(workspace) then
    clear_context_state()
  end
  data.workspace = workspace
  notify_changed()
  return workspace
end

function M.invalidate_tests(options)
  options = options or {}
  data.last_tests = nil
  data.test_selection = nil
  if options.test_plans ~= false then
    data.last_test_plans = nil
  end
  notify_changed()
end

function M.set_test_plan_cache(cache)
  local previous = data.last_test_plans
  local previous_plan = previous
      and (tostring(previous.active or "") .. "\0" .. tostring(previous.active_item and previous.active_item.path or ""))
    or nil
  local next_plan = cache
      and (tostring(cache.active or "") .. "\0" .. tostring(cache.active_item and cache.active_item.path or ""))
    or nil
  local cached_plan = data.last_tests and data.last_tests.context and data.last_tests.context.test_plan
  local cached_plan_path = data.last_tests and data.last_tests.context and data.last_tests.context.test_plan_path
  local next_plan_name = cache and cache.active or nil
  local next_plan_path = cache and cache.active_item and cache.active_item.path or nil
  local changed = (previous ~= nil and previous_plan ~= next_plan)
    or (
      previous == nil
      and cached_plan ~= nil
      and (
        tostring(cached_plan) ~= tostring(next_plan_name)
        or tostring(cached_plan_path or "") ~= tostring(next_plan_path or "")
      )
    )
  if changed then
    -- Refreshing the active test plan invalidates test-derived caches, but it
    -- must not cancel the operation that is waiting for this discovery (or
    -- unrelated build, run, preview, and device operations).
    clear_test_context_state()
  end
  data.last_test_plans = vim.deepcopy(cache)
  notify_changed()
  return data.last_test_plans
end

function M.begin_operation(name, context, details)
  if type(name) ~= "string" or name == "" then
    return nil, { message = "invalid Xcode operation name", code = "invalid_operation" }
  end
  local active = data.operations[name]
  if active then
    return nil,
      {
        message = name .. " is already in progress",
        code = "operation_in_flight",
        operation = name,
        context = vim.deepcopy(active.context),
      }
  end

  next_operation_id = next_operation_id + 1
  data.operation_sequence = next_operation_id
  local operation = vim.tbl_extend("force", {
    id = next_operation_id,
    name = name,
    context = context or M.context_snapshot(),
    started_at = (vim.uv or vim.loop).hrtime(),
    phase = "starting",
  }, details or {})
  data.operations[name] = operation
  if name == "build" then
    data.building = true
  end
  notify_changed()
  return vim.deepcopy(operation), nil
end

function M.finish_operation(name, operation, details)
  local active = data.operations[name]
  if not active or (operation and active.id ~= operation.id) then
    return false
  end

  -- A timeout or transport disconnect only tells us that the client stopped
  -- waiting. Xcode may still be carrying out the request, so keep the
  -- operation in the guard table until the context is reset or a caller
  -- explicitly reconciles it.
  if details and (details.uncertain == true or details.phase == "uncertain") then
    local uncertain = vim.tbl_extend("force", {}, details, {
      phase = "uncertain",
      uncertain = true,
    })
    for key, value in pairs(uncertain) do
      active[key] = vim.deepcopy(value)
      if operation then
        operation[key] = vim.deepcopy(value)
      end
    end
    data.last_operation = vim.deepcopy(active)
    notify_changed()
    return true
  end

  data.operations[name] = nil
  if name == "build" then
    data.building = false
  end
  if details then
    data.last_operation = vim.deepcopy(vim.tbl_extend("force", active, details))
  end
  notify_changed()
  return true
end

function M.update_operation(name, operation, details)
  local active = data.operations[name]
  if not active or (operation and active.id ~= operation.id) then
    return false
  end
  for key, value in pairs(details or {}) do
    active[key] = vim.deepcopy(value)
    if operation then
      operation[key] = vim.deepcopy(value)
    end
  end
  notify_changed()
  return true
end

function M.operation(name)
  return data.operations[name]
end

function M.build_guard()
  return data.build_guard and vim.deepcopy(data.build_guard) or nil
end

function M.begin_build_guard(operation)
  if data.build_guard then
    return false,
      {
        message = "an Xcode MCP build is still outstanding",
        code = "build_in_progress",
        operation = vim.deepcopy(data.build_guard),
      }
  end
  if type(operation) ~= "table" or type(operation.id) ~= "number" then
    return false, { message = "invalid Xcode build operation", code = "invalid_operation" }
  end
  data.build_guard = vim.deepcopy(operation)
  data.build_guard.physical = true
  notify_changed()
  return true, nil
end

function M.finish_build_guard(operation)
  local guard = data.build_guard
  if not guard or not operation or guard.id ~= operation.id then
    return false
  end
  data.build_guard = nil
  notify_changed()
  return true
end

function M.mark_build_guard_uncertain(operation, error)
  local guard = data.build_guard
  if not guard or not operation or guard.id ~= operation.id then
    return false
  end
  guard.phase = "uncertain"
  guard.uncertain = true
  guard.error = error
  notify_changed()
  return true
end

function M.set_mcp_progress(progress)
  data.mcp_progress = vim.deepcopy(progress)
  notify_changed()
  return data.mcp_progress
end

function M.clear_mcp_progress(progress_id)
  if data.mcp_progress and (progress_id == nil or data.mcp_progress.id == progress_id) then
    data.mcp_progress = nil
    notify_changed()
  end
end

function M.reconcile_operation(name, operation_id)
  local active = data.operations[name]
  local guard = name == "build" and data.build_guard or nil
  local operation = active and active.id == operation_id and active
    or guard and guard.id == operation_id and guard
  if not operation then
    if active or guard then
      return false,
        {
          message = "Xcode operation ID does not match the active operation",
          code = "operation_id_mismatch",
          operation = name,
          expected_id = active and active.id or guard and guard.id,
          received_id = operation_id,
        }
    end
    return false,
      {
        message = "no active Xcode operation named " .. tostring(name),
        code = "operation_not_found",
        operation = name,
      }
  end
  if operation.uncertain ~= true and operation.phase ~= "uncertain" then
    return false,
      {
        message = name .. " is not in an uncertain state",
        code = "operation_not_uncertain",
        operation = name,
      }
  end

  if active and active.id == operation_id then
    data.operations[name] = nil
    if name == "build" then
      data.building = false
    end
  end
  if guard and guard.id == operation_id and (guard.uncertain == true or guard.phase == "uncertain") then
    data.build_guard = nil
  end
  data.last_operation = vim.tbl_extend("force", vim.deepcopy(operation), {
    phase = "reconciled",
    uncertain = false,
    reconciled = true,
  })
  notify_changed()
  return true, nil
end

function M.context_snapshot(overrides)
  return context.snapshot(data.workspace, data.last_test_plans, overrides)
end

function M.context_key(value)
  if value == nil then
    return M.context_snapshot().key
  end
  return context.key(value)
end

function M.matches_context(value)
  return context.matches(value, data.workspace, data.last_test_plans)
end

function M.matches_workspace_context(value)
  return context.matches_workspace(value, data.workspace)
end

function M.set_test_selection(selection)
  data.test_selection = vim.deepcopy(selection)
  notify_changed()
  return data.test_selection
end

function M.set_run(values)
  apply_run(values)
  notify_changed()
  return data.run
end

function M.set_capabilities(value)
  data.capabilities = vim.deepcopy(value)
  notify_changed()
  return data.capabilities
end

M.workspace_key = context.workspace_key
M.workspace_context_key = context.workspace_context_key

function M.stale_error(operation)
  return {
    message = (operation or "Xcode request") .. " became stale because the active Xcode context changed",
    stale = true,
  }
end

function M.workspace_identifier()
  if not data.workspace then
    return nil
  end
  return data.workspace.id or data.workspace.path
end

function M.status(options)
  return status.build(data, options)
end

return M
