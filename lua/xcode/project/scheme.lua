local mcp = require("xcode.mcp")
local build_server = require("xcode.build.server")
local state = require("xcode.state")
local workspace = require("xcode.project.workspace")
local notify = require("xcode.ui.notify")
local select = require("xcode.ui.select")
local util = require("xcode.util")
local artifacts = require("xcode.artifacts")
local context = require("xcode.context")
local mutation = require("xcode.project.mutation")

local M = {}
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
    message = "Xcode scheme selection became stale because a newer selection started",
    code = "stale_scheme_selection",
    stale = true,
  }
end

local function name_of(value)
  if type(value) == "string" then
    return value
  end
  if type(value) == "table" then
    return util.first(value, { "activeSchemeName", "schemeName", "name", "displayName", "title" })
  end
  return nil
end

local function switch_name(value)
  if type(value) == "string" then
    return value
  end
  if type(value) ~= "table" then
    return nil
  end
  return util.first(value, { "disambiguatedName", "schemeName", "name", "displayName", "title" })
end

local function entries(result)
  return util.list(result, { "schemes", "items", "results" })
end

local full_entry_options = {
  fields = {
    SCHEME_NAME = "name",
    DISAMBIGUATED_NAME = "disambiguatedName",
    IS_ACTIVE = "isActive",
    IS_SHARED = "isShared",
    CONTAINER_NAME = "containerName",
  },
  start_fields = { SCHEME_NAME = true },
}

local function full_entries(result)
  return artifacts.list_entries(result, "full_scheme_list_path", { "schemes", "items", "results" }, full_entry_options)
end

local function full_entries_async(result, callback)
  artifacts.list_entries_async(
    result,
    "full_scheme_list_path",
    { "schemes", "items", "results" },
    full_entry_options,
    callback
  )
end

local function unique_items(items)
  local result = {}
  local indexes = {}
  for _, item in ipairs(items) do
    local key = item.schemeName or item.name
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

local function map_items(result, full_values)
  local active = name_of(type(result) == "table" and (result.activeSchemeName or result.activeScheme) or nil)
  local items = {}
  local sources = vim.list_extend({}, entries(result))
  vim.list_extend(sources, full_values or {})
  for _, value in ipairs(sources) do
    local name = type(value) == "table"
        and util.first(value, { "name", "schemeName", "displayName", "title", "disambiguatedName" })
      or name_of(value)
    if name then
      local item = type(value) == "table" and value or { name = name }
      item = vim.tbl_extend("force", {}, item)
      item.name = name
      item.schemeName = item.disambiguatedName or item.schemeName or name
      item.active = item.active == true or item.isActive == true or name == active or item.schemeName == active
      table.insert(items, item)
    end
  end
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

function M.list(callback, generation)
  generation = generation or begin_selection()
  workspace.call("XcodeListSchemes", {}, function(result, err, request_context)
    if generation and not selection_is_current(generation) then
      callback(nil, stale_selection_error())
      return
    end
    if not state.matches_workspace_context(request_context) then
      callback(nil, state.stale_error("Xcode scheme list"))
      return
    end
    if err then
      notify.error("could not list schemes: " .. mcp.error_message(err))
      callback(nil, err)
      return
    end
    M.items_async(result, function(items, items_err, active)
      if generation and not selection_is_current(generation) then
        callback(nil, stale_selection_error())
        return
      end
      if not state.matches_workspace_context(request_context) then
        callback(nil, state.stale_error("Xcode scheme list"))
        return
      end
      if items_err and #items == 0 then
        notify.error("could not read full scheme list: " .. mcp.error_message(items_err))
        callback(nil, items_err)
        return
      end
      if items_err then
        notify.warn("could not read full scheme list; using inline schemes: " .. mcp.error_message(items_err))
      end
      local active_destination = type(result) == "table" and result.activeDestinationDisplayTitle or nil
      if active or active_destination then
        local current = vim.deepcopy(state.get().workspace or {})
        current.scheme = active or current.scheme
        current.destination = active_destination or current.destination
        state.set_workspace(current)
      end
      state.update({
        last_schemes = {
          items = items,
          active = active,
          result = result,
          artifact_error = items_err and mcp.error_message(items_err) or nil,
        },
      })
      callback(items, nil, context.with_result(request_context, result))
    end)
  end)
end

function M.switch(value, callback, generation)
  callback = callback or function() end
  generation = generation or begin_selection()
  local scheme_name = switch_name(value)
  if not scheme_name then
    local err = { message = "no scheme selected" }
    notify.error(err.message)
    callback(nil, err)
    return
  end

  mutation.enqueue("project-selection", function(done)
    workspace.call("XcodeSwitchScheme", { schemeName = scheme_name }, function(result, err, request_context)
      if not selection_is_current(generation) then
        done()
        callback(nil, stale_selection_error())
        return
      end
      if not state.matches_workspace_context(request_context) then
        done()
        callback(nil, state.stale_error("Xcode scheme switch"))
        return
      end
      if err then
        notify.error("could not switch scheme: " .. mcp.error_message(err))
        done()
        callback(nil, err)
        return
      end
      local current = vim.deepcopy(state.get().workspace or {})
      local active = type(result) == "table" and (result.activeSchemeName or result.activeScheme or result.scheme)
        or nil
      current.scheme = active or scheme_name
      if type(result) == "table" and result.activeDestinationDisplayTitle then
        current.destination = result.activeDestinationDisplayTitle
      end
      state.set_workspace(current)
      build_server.on_scheme_change()
      notify.info("Scheme: " .. current.scheme)
      done()
      callback(result, nil)
    end)
  end, function()
    callback(nil, stale_selection_error())
  end, function(run_error)
    local err = {
      message = "could not switch scheme: " .. tostring(run_error),
      code = "scheme_switch_failed",
      raw = run_error,
    }
    notify.error(err.message)
    callback(nil, err)
  end)
end

function M.select_scheme(callback)
  callback = callback or function() end
  local generation = begin_selection()
  M.list(function(items, err, result)
    if not selection_is_current(generation) then
      callback(nil, stale_selection_error())
      return
    end
    if err then
      callback(nil, err)
      return
    end
    if #items == 0 then
      local no_schemes = { message = "no schemes found" }
      notify.warn(no_schemes.message)
      callback(nil, no_schemes)
      return
    end
    select.select(items, {
      prompt = "Select Scheme",
      kind = "xcode-scheme",
      format_item = function(item)
        return (item.active and "✓ " or "  ") .. item.name
      end,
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
        callback(nil, { message = "scheme selection cancelled" })
        return
      end
      M.switch(item, callback, generation)
    end)
  end, generation)
end

M.select = M.select_scheme

function M.complete(arglead)
  arglead = (arglead or ""):lower()
  local items = state.get().last_schemes and state.get().last_schemes.items or {}
  local result = {}
  for _, item in ipairs(items) do
    local name = item.schemeName or item.name
    if name and (arglead == "" or name:lower():find(arglead, 1, true) == 1) then
      table.insert(result, name)
    end
  end
  table.sort(result)
  return result
end

return M
