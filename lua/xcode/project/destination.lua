local state = require("xcode.state")
local mcp = require("xcode.mcp")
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
    message = "Xcode destination selection became stale because a newer selection started",
    code = "stale_destination_selection",
    stale = true,
  }
end

local function title_of(value)
  if type(value) == "string" then
    return value
  end
  if type(value) == "table" then
    return util.first(value, { "displayTitle", "name", "title", "identifier" })
  end
  return nil
end

local function active_title(result)
  if type(result) ~= "table" then
    return nil
  end
  return title_of(
    result.activeDestinationDisplayTitle
      or result.activeRunDestination
      or result.activeDestination
      or result.destination
  )
end

local function append(items, source, group)
  if type(source) ~= "table" then
    return
  end
  for _, value in ipairs(source) do
    if type(value) == "table" and type(value.destinations) == "table" then
      append(items, value.destinations, value.displayTitle or value.name or value.title or group)
    else
      local display_title = title_of(value)
      if display_title then
        local item = type(value) == "table" and vim.tbl_extend("force", {}, value) or { displayTitle = display_title }
        item.displayTitle = display_title
        item.group = item.group or group
        item.active = item.active == true or item.isActive == true
        table.insert(items, item)
      end
    end
  end
end

local function sources(result)
  return util.list(result, { "runDestinations", "destinations", "items" })
end

local full_source_options = {
  fields = {
    DISPLAY_TITLE = "displayTitle",
    GROUP = "group",
    IS_ACTIVE = "isActive",
    IS_ELIGIBLE = "isEligible",
    INELIGIBILITY_MESSAGE = "ineligibilityMessage",
    PLATFORM_IDENTIFIER = "platformIdentifier",
    OS_VERSION = "osVersion",
    ARCHITECTURE = "architecture",
    SDK_DISPLAY_NAME = "sdkDisplayName",
    IS_SIMULATOR = "isSimulator",
    IS_GENERIC_DEVICE = "isGenericDevice",
  },
  start_fields = { DISPLAY_TITLE = true },
}

local function full_sources(result)
  return artifacts.list_entries(
    result,
    "full_run_destination_list_path",
    { "runDestinations", "destinations", "items", "results" },
    full_source_options
  )
end

local function full_sources_async(result, callback)
  artifacts.list_entries_async(
    result,
    "full_run_destination_list_path",
    { "runDestinations", "destinations", "items", "results" },
    full_source_options,
    callback
  )
end

local function unique_items(items)
  local result = {}
  local indexes = {}
  for _, item in ipairs(items) do
    local key = item.displayTitle
    if indexes[key] then
      result[indexes[key]] = vim.tbl_extend("force", result[indexes[key]], item)
    else
      table.insert(result, item)
      indexes[key] = #result
    end
  end
  return result
end

local function map_items(result, full_values)
  local active = active_title(result)
  local items = {}
  append(items, vim.list_extend({}, sources(result)), nil)
  append(items, full_values or {}, nil)
  for _, item in ipairs(items) do
    item.active = item.active or item.displayTitle == active
  end
  return unique_items(items), active
end

function M.items(result)
  local full_values, full_err = full_sources(result)
  local items, active = map_items(result, full_values)
  return items, active, full_err
end

function M.items_async(result, callback)
  full_sources_async(result, function(full_values, err)
    local items, active = map_items(result, full_values)
    callback(items, err, active)
  end)
end

function M.list(callback, opts, generation)
  opts = opts or {}
  generation = generation or begin_selection()
  local args = {}
  if opts.include_incompatible == true then
    args.includeIncompatible = true
  end
  workspace.call("XcodeListRunDestinations", args, function(result, err, request_context)
    if generation and not selection_is_current(generation) then
      callback(nil, stale_selection_error())
      return
    end
    if not state.matches_workspace_context(request_context) then
      callback(nil, state.stale_error("Xcode destination list"))
      return
    end
    if err then
      notify.error("could not list run destinations: " .. mcp.error_message(err))
      callback(nil, err)
      return
    end
    M.items_async(result, function(items, items_err, active)
      if generation and not selection_is_current(generation) then
        callback(nil, stale_selection_error())
        return
      end
      if not state.matches_workspace_context(request_context) then
        callback(nil, state.stale_error("Xcode destination list"))
        return
      end
      if items_err and #items == 0 then
        notify.error("could not read full run destination list: " .. mcp.error_message(items_err))
        callback(nil, items_err)
        return
      end
      if items_err then
        notify.warn(
          "could not read full run destination list; using inline destinations: " .. mcp.error_message(items_err)
        )
      end
      local active_scheme = type(result) == "table" and result.activeSchemeName or nil
      if active or active_scheme then
        local current = vim.deepcopy(state.get().workspace or {})
        current.destination = active or current.destination
        current.scheme = active_scheme or current.scheme
        state.set_workspace(current)
      end
      state.update({
        last_destinations = {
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
  local display_title = title_of(value)
  if not display_title then
    local err = { message = "no run destination selected" }
    notify.error(err.message)
    callback(nil, err)
    return
  end

  mutation.enqueue("project-selection", function(done)
    workspace.call("XcodeSwitchRunDestination", { displayTitle = display_title }, function(result, err, request_context)
      if not selection_is_current(generation) then
        done()
        callback(nil, stale_selection_error())
        return
      end
      if not state.matches_workspace_context(request_context) then
        done()
        callback(nil, state.stale_error("Xcode destination switch"))
        return
      end
      if err then
        notify.error("could not switch run destination: " .. mcp.error_message(err))
        done()
        callback(nil, err)
        return
      end
      local current = vim.deepcopy(state.get().workspace or {})
      current.destination = active_title(result) or display_title
      if type(result) == "table" and result.activeSchemeName then
        current.scheme = result.activeSchemeName
      end
      state.set_workspace(current)
      notify.info("Destination: " .. current.destination)
      done()
      callback(result, nil)
    end)
  end, function()
    callback(nil, stale_selection_error())
  end, function(run_error)
    local err = {
      message = "could not switch run destination: " .. tostring(run_error),
      code = "destination_switch_failed",
      raw = run_error,
    }
    notify.error(err.message)
    callback(nil, err)
  end)
end

function M.select_destination(callback)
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
      local no_destinations = { message = "no compatible run destinations" }
      notify.warn(no_destinations.message)
      callback(nil, no_destinations)
      return
    end
    select.select(items, {
      prompt = "Select Run Destination",
      kind = "xcode-destination",
      format_item = function(item)
        local prefix = item.active and "✓ " or "  "
        if item.group and item.group ~= "" then
          return prefix .. item.group .. " / " .. item.displayTitle
        end
        return prefix .. item.displayTitle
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
        callback(nil, { message = "destination selection cancelled" })
        return
      end
      M.switch(item, callback, generation)
    end)
  end, nil, generation)
end

M.select = M.select_destination

function M.complete(arglead)
  arglead = (arglead or ""):lower()
  local items = state.get().last_destinations and state.get().last_destinations.items or {}
  local result = {}
  for _, item in ipairs(items) do
    local name = item.displayTitle or item.name or item.identifier
    if name and (arglead == "" or name:lower():find(arglead, 1, true) == 1) then
      table.insert(result, name)
    end
  end
  table.sort(result)
  return result
end

return M
