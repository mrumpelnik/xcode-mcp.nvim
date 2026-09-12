local mcp = require("xcode.mcp")
local state = require("xcode.state")
local workspace = require("xcode.project.workspace")
local notify = require("xcode.ui.notify")
local select = require("xcode.ui.select")
local scratch = require("xcode.ui.scratch")
local util = require("xcode.util")
local artifacts = require("xcode.artifacts")
local context = require("xcode.context")
local mutation = require("xcode.project.mutation")

local M = {}
local SCRATCH_ID = "xcode.test_plans"
local selection_generation = 0

local function begin_selection()
  selection_generation = selection_generation + 1
  return selection_generation
end

local function selection_is_current(generation)
  return generation == selection_generation
end

local function stale_selection_error()
  return {
    message = "Xcode test-plan selection became stale because a newer selection started",
    code = "stale_test_plan_selection",
    stale = true,
  }
end

local function entries(result)
  return util.list(result, { "testPlans", "plans", "items", "results" })
end

local full_entry_options = {
  fields = {
    TEST_PLAN_NAME = "name",
    TEST_PLAN_DISPLAY_NAME = "displayName",
    TEST_PLAN_PATH = "path",
    TEST_PLAN_IDENTIFIER = "testPlanIdentifier",
    IS_ACTIVE = "isActive",
    IS_SHARED = "isShared",
  },
  start_fields = { TEST_PLAN_NAME = true },
}

local function full_entries(result)
  return artifacts.list_entries(
    result,
    "full_test_plan_list_path",
    { "testPlans", "plans", "items", "results" },
    full_entry_options
  )
end

local function full_entries_async(result, callback)
  artifacts.list_entries_async(
    result,
    "full_test_plan_list_path",
    { "testPlans", "plans", "items", "results" },
    full_entry_options,
    callback
  )
end

local function unique_items(items)
  local result = {}
  local indexes = {}
  for _, item in ipairs(items) do
    local key = item.testPlanName or item.name or item.path
    if key and indexes[key] then
      result[indexes[key]] = vim.tbl_extend("force", result[indexes[key]], item)
    else
      table.insert(result, item)
      if key then
        indexes[key] = #result
      end
    end
  end
  return result
end

local function name_of(value)
  if type(value) == "string" then
    return value
  end
  if type(value) ~= "table" then
    return nil
  end
  return util.first(value, {
    "testPlanName",
    "name",
    "displayName",
    "title",
    "identifier",
    "testPlanIdentifier",
  })
end

local function active_name(result)
  if type(result) ~= "table" then
    return nil
  end
  return name_of(result.activeTestPlan or result.activeTestPlanName or result.activeTestPlanIdentifier)
end

local function cache_context()
  local current = state.get().workspace or {}
  return {
    workspace_key = state.workspace_key(current),
    scheme = current.scheme,
  }
end

local function active_item(items)
  for _, item in ipairs(items) do
    if item.active then
      return item
    end
  end
  return nil
end

local function make_cache(items, active, result)
  return {
    items = items,
    active = active,
    active_item = active_item(items),
    result = result,
    context = cache_context(),
  }
end

local function switch_name(value)
  if type(value) == "string" then
    return value
  end
  if type(value) ~= "table" then
    return nil
  end
  return value.path or value.testPlanName or value.name or value.displayName
end

local function path_matches(path, requested)
  if type(path) ~= "string" or type(requested) ~= "string" then
    return false
  end
  if path == requested then
    return true
  end
  if path:sub(-#requested) ~= requested then
    return false
  end
  local prefix_end = #path - #requested
  return prefix_end > 0 and path:sub(prefix_end, prefix_end) == "/"
end

local function map_items(result, full_values)
  local active = active_name(result)
  local items = {}
  local sources = vim.list_extend({}, entries(result))
  vim.list_extend(sources, full_values or {})
  for _, value in ipairs(sources) do
    local name = name_of(value)
    if name then
      local item = type(value) == "table" and vim.tbl_extend("force", {}, value) or {}
      item.name = name
      item.testPlanName = item.testPlanName or name
      item.active = item.active == true or item.isActive == true or name == active
      item.source = value
      table.insert(items, item)
    end
  end
  table.sort(items, function(left, right)
    return left.name:lower() < right.name:lower()
  end)
  return unique_items(items), active
end

function M.items(result)
  local full_values, full_err = full_entries(result)
  local items, active = map_items(result, full_values)
  return items, active, full_err
end

function M.items_async(result, callback)
  full_entries_async(result, function(full_values, err)
    local items, active = map_items(result, full_values)
    callback(items, err, active)
  end)
end

local function line(item)
  return (item.active and "✓ " or "  ") .. item.name
end

function M.list(callback, generation)
  generation = generation or begin_selection()
  workspace.call("XcodeListTestPlans", {}, function(result, err, request_context)
    if generation and not selection_is_current(generation) then
      callback(nil, stale_selection_error())
      return
    end
    -- The active test plan is the value this request discovers. Validate the
    -- workspace-level context only so a concurrent cache refresh cannot make
    -- the discovery callback stale before the test operation resumes.
    if not state.matches_workspace_context(request_context) then
      callback(nil, state.stale_error("Xcode test-plan list"))
      return
    end
    if err then
      callback(nil, err)
      return
    end
    M.items_async(result, function(items, items_err, active)
      if generation and not selection_is_current(generation) then
        callback(nil, stale_selection_error())
        return
      end
      if not state.matches_workspace_context(request_context) then
        callback(nil, state.stale_error("Xcode test-plan list"))
        return
      end
      if items_err and #items == 0 then
        callback(nil, items_err)
        return
      end
      if items_err then
        notify.warn("could not read full test plan list; using inline plans: " .. mcp.error_message(items_err))
      end
      local cache = make_cache(items, active, result)
      -- Let state compare the complete active-plan identity. A plan can move
      -- or be replaced while retaining its display name.
      cache.artifact_error = items_err and mcp.error_message(items_err) or nil
      state.set_test_plan_cache(cache)
      callback(items, nil, context.with_result(request_context, result))
    end)
  end)
end

function M.is_current()
  local cache = state.get().last_test_plans
  local context = cache_context()
  return type(cache) == "table"
    and type(cache.context) == "table"
    and cache.context.workspace_key == context.workspace_key
    and cache.context.scheme == context.scheme
end

function M.switch(value, callback, generation)
  callback = callback or function() end
  generation = generation or begin_selection()
  local plan_name = switch_name(value)
  if not plan_name or plan_name == "" then
    local err = { message = "no test plan selected" }
    notify.error(err.message)
    callback(nil, err)
    return
  end

  mutation.enqueue("project-selection", function(done)
    workspace.call("XcodeSwitchTestPlan", { testPlanName = plan_name }, function(result, err, request_context)
      if not selection_is_current(generation) then
        done()
        callback(nil, stale_selection_error())
        return
      end
      if not state.matches_context(request_context) then
        done()
        callback(nil, state.stale_error("Xcode test-plan switch"))
        return
      end
      if err then
        notify.error("could not switch test plan: " .. mcp.error_message(err))
        done()
        callback(nil, err)
        return
      end

      local active = active_name(result) or name_of(value) or plan_name
      local previous = state.get().last_test_plans or {}
      local items = vim.deepcopy(previous.items or {})
      local found = false
      local path_requested = type(value) == "table" and value.path ~= nil
        or (type(plan_name) == "string" and plan_name:find("/", 1, true) ~= nil)
      for _, item in ipairs(items) do
        local item_name = item.name or item.testPlanName
        item.active = path_matches(item.path, plan_name)
        if not item.active and not path_requested then
          item.active = item_name == active or item_name == plan_name
        end
        if item.active then
          found = true
        end
      end
      if not found then
        table.insert(items, { name = active, testPlanName = active, active = true })
      end

      state.set_test_plan_cache(make_cache(items, active, result))
      notify.info("Test plan: " .. active)
      done()
      callback(result, nil)
    end)
  end, function()
    callback(nil, stale_selection_error())
  end, function(run_error)
    local err = {
      message = "could not switch test plan: " .. tostring(run_error),
      code = "test_plan_switch_failed",
      raw = run_error,
    }
    notify.error(err.message)
    callback(nil, err)
  end)
end

function M.select_test_plan(callback)
  callback = callback or function() end
  local generation = begin_selection()
  M.list(function(items, err)
    if not selection_is_current(generation) then
      callback(nil, stale_selection_error())
      return
    end
    if err then
      callback(nil, err)
      return
    end
    if #items == 0 then
      local no_plans = { message = "no Xcode test plans found" }
      notify.warn(no_plans.message)
      callback(nil, no_plans)
      return
    end
    select.select(items, {
      prompt = "Select Test Plan",
      kind = "xcode-test-plan",
      format_item = line,
    }, function(item, selection_index)
      if not selection_is_current(generation) then
        callback(nil, stale_selection_error())
        return
      end
      if type(selection_index) == "table" then
        callback(nil, selection_index)
        return
      end
      if not item then
        callback(nil, { message = "test plan selection cancelled" })
        return
      end
      M.switch(item, callback, generation)
    end)
  end, generation)
end

function M.show(callback)
  callback = callback or function() end
  M.list(function(items, err, result)
    if err then
      notify.error("could not list test plans: " .. mcp.error_message(err))
      callback(nil, err)
      return
    end
    if #items == 0 then
      notify.warn("No Xcode test plans found")
      callback(items, nil, result)
      return
    end
    local lines = { "Xcode Test Plans", string.rep("─", 48), "" }
    for _, item in ipairs(items) do
      table.insert(lines, line(item))
    end
    scratch.open(SCRATCH_ID, "Xcode Test Plans", lines, { filetype = "xcode-test-plans" })
    notify.info(#items .. " test plan" .. (#items == 1 and "" or "s") .. " available")
    callback(items, nil, result)
  end)
end

function M.toggle()
  return scratch.toggle(SCRATCH_ID, M.show)
end

M.select = M.select_test_plan

function M.complete(arglead)
  arglead = (arglead or ""):lower()
  local result = {}
  local seen = {}
  for _, item in ipairs((state.get().last_test_plans or {}).items or {}) do
    for _, value in ipairs({ item.name or item.testPlanName, item.path }) do
      if value then
        value = tostring(value)
        if (arglead == "" or value:lower():find(arglead, 1, true) == 1) and not seen[value] then
          seen[value] = true
          table.insert(result, value)
        end
      end
    end
  end
  table.sort(result)
  return result
end

return M
