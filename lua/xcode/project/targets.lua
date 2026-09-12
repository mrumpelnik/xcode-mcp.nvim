local mcp = require("xcode.mcp")
local state = require("xcode.state")
local workspace = require("xcode.project.workspace")
local notify = require("xcode.ui.notify")
local scratch = require("xcode.ui.scratch")
local util = require("xcode.util")
local artifacts = require("xcode.artifacts")
local context = require("xcode.context")

local M = {}
local SCRATCH_ID = "xcode.targets"

local function entries(result)
  return util.list(result, { "targets", "items", "results" })
end

local full_entry_options = {
  fields = {
    TARGET_NAME = "targetName",
    TARGET_IDENTIFIER = "targetIdentifier",
    TARGET_TYPE = "targetType",
    PRODUCT_TYPE_IDENTIFIER = "productTypeIdentifier",
    PRODUCT_TYPE = "productType",
    CONTAINING_PROJECT = "containingProject",
    PROJECT_PATH = "projectPath",
    IS_ACTIVE = "isActive",
  },
  start_fields = { TARGET_NAME = true },
}

local function full_entries(result)
  return artifacts.list_entries(result, "full_target_list_path", { "targets", "items", "results" }, full_entry_options)
end

local function full_entries_async(result, callback)
  artifacts.list_entries_async(
    result,
    "full_target_list_path",
    { "targets", "items", "results" },
    full_entry_options,
    callback
  )
end

local function name_of(value)
  if type(value) == "string" then
    return value
  end
  if type(value) ~= "table" then
    return nil
  end
  return util.first(value, {
    "targetName",
    "name",
    "displayName",
    "title",
    "targetIdentifier",
    "identifier",
  })
end

local function map_items(result, full_values)
  local items = {}
  local sources = vim.list_extend({}, entries(result))
  vim.list_extend(sources, full_values or {})
  for _, value in ipairs(sources) do
    local name = name_of(value)
    if name then
      local item = type(value) == "table" and vim.tbl_extend("force", {}, value) or {}
      item.name = name
      item.targetName = item.targetName or name
      item.source = value
      table.insert(items, item)
    end
  end
  table.sort(items, function(left, right)
    return left.name < right.name
  end)
  local unique = {}
  local indexes = {}
  for _, item in ipairs(items) do
    local key = (item.targetName or item.name) .. "\0" .. (item.projectPath or "")
    if indexes[key] then
      unique[indexes[key]] = vim.tbl_extend("force", unique[indexes[key]], item)
    else
      table.insert(unique, item)
      indexes[key] = #unique
    end
  end
  return unique
end

function M.items(result)
  local full_values, full_err = full_entries(result)
  local items = map_items(result, full_values)
  return items, full_err
end

function M.items_async(result, callback)
  full_entries_async(result, function(full_values, err)
    callback(map_items(result, full_values), err)
  end)
end

local function line(item)
  local target_type = item.targetType or item.productType or item.type
  if target_type and target_type ~= "" then
    return item.name .. " [" .. tostring(target_type) .. "]"
  end
  return item.name
end

function M.list(callback)
  callback = callback or function() end
  workspace.call("XcodeListTargets", {}, function(result, err, request_context)
    if not state.matches_workspace_context(request_context) then
      callback(nil, state.stale_error("Xcode target list"))
      return
    end
    if err then
      callback(nil, err)
      return
    end
    M.items_async(result, function(items, items_err)
      if not state.matches_workspace_context(request_context) then
        callback(nil, state.stale_error("Xcode target list"))
        return
      end
      if items_err and #items == 0 then
        callback(nil, items_err)
        return
      end
      if items_err then
        notify.warn("could not read full target list; using inline targets: " .. mcp.error_message(items_err))
      end
      state.update({
        last_targets = {
          items = items,
          result = result,
          context = state.context_snapshot(),
          artifact_error = items_err and mcp.error_message(items_err) or nil,
        },
      })
      callback(items, nil, context.with_result(request_context, result))
    end)
  end)
end

function M.show(callback)
  callback = callback or function() end
  M.list(function(items, err, result)
    if err then
      notify.error("could not list targets: " .. mcp.error_message(err))
      callback(nil, err)
      return
    end
    if #items == 0 then
      notify.warn("No Xcode targets found")
      callback(items, nil, result)
      return
    end
    local lines = { "Xcode Targets", string.rep("─", 48), "" }
    for _, item in ipairs(items) do
      table.insert(lines, line(item))
    end
    scratch.open(SCRATCH_ID, "Xcode Targets", lines, { filetype = "xcode-targets" })
    notify.info(#items .. " target" .. (#items == 1 and "" or "s") .. " available")
    callback(items, nil, result)
  end)
end

function M.toggle()
  return scratch.toggle(SCRATCH_ID, M.show)
end

local function target_name(value)
  return name_of(value)
end

local function project_path(value, options)
  options = options or {}
  if options.project_path or options.projectPath then
    return options.project_path or options.projectPath
  end
  if type(value) == "table" then
    return value.projectPath or value.project_path
  end
  return nil
end

local function select_target(callback)
  M.list(function(items, err)
    if err then
      callback(nil, err)
      return
    end
    if #items == 0 then
      callback(nil, { message = "no Xcode targets found", code = "no_target" })
      return
    end
    if #items == 1 then
      callback(items[1], nil)
      return
    end
    require("xcode.ui.select").select(items, {
      prompt = "Select Xcode Target",
      kind = "xcode-target",
      format_item = line,
    }, function(item)
      if not item then
        callback(nil, { message = "target selection cancelled", code = "selection_cancelled" })
        return
      end
      callback(item, nil)
    end)
  end)
end

local function resolve_target(value, options, callback)
  local name = target_name(value) or options.target_name or options.target
  if name then
    callback({ name = name, targetName = name, projectPath = project_path(value, options) }, nil)
    return
  end
  select_target(callback)
end

local function target_args(item, options)
  options = options or {}
  local args = { targetName = item.targetName or item.name }
  local path = project_path(item, options)
  if path then
    args.projectPath = path
  end
  return args
end

local function normalize_target_call(first, second, third)
  if type(first) == "function" then
    return nil, type(second) == "table" and second or {}, first
  end
  if type(first) == "table" and (first.targetName or first.name or first.target_name or first.target) then
    return first, type(second) == "table" and second or {}, third or (type(second) == "function" and second)
  end
  return first, type(second) == "table" and second or {}, third or (type(second) == "function" and second)
end

local function get_settings(first, second, third)
  local value, options, callback = normalize_target_call(first, second, third)
  callback = callback or function() end
  options = options or {}
  resolve_target(value, options, function(item, err)
    if err then
      callback(nil, err)
      return
    end
    workspace.call("GetTargetBuildSettings", target_args(item, options), function(result, call_err, context)
      if not state.matches_workspace_context(context) then
        callback(nil, state.stale_error("Xcode target build settings"))
        return
      end
      if call_err then
        callback(nil, call_err)
        return
      end
      local cache = state.get().last_target_settings or {}
      cache.context = state.context_snapshot()
      cache.target = item.targetName or item.name
      cache.project_path = project_path(item, options)
      cache.result = result
      state.update({ last_target_settings = cache })
      callback(result, nil, context, item)
    end)
  end)
end

function M.get_build_settings(first, second, third)
  return get_settings(first, second, third)
end

M.build_settings = M.get_build_settings
M.settings = M.get_build_settings

local function update_setting(first, second, third, fourth)
  local value
  local options = {}
  local callback
  if type(first) == "function" then
    callback = first
    options = type(second) == "table" and vim.deepcopy(second) or {}
    value = options.targetName or options.target_name or options.target
  elseif type(first) == "table" then
    options = vim.deepcopy(first)
    value = options.targetName or options.target_name or options.target
    callback = type(second) == "function" and second or (type(third) == "function" and third)
  elseif type(first) == "string" then
    value = first
    if type(second) == "string" then
      options.build_setting_name = second
      if type(third) == "function" then
        callback = third
      else
        options.build_setting_value = third
        callback = type(fourth) == "function" and fourth or nil
      end
    elseif type(second) == "table" then
      options = vim.deepcopy(second)
      callback = type(third) == "function" and third or (type(fourth) == "function" and fourth)
    else
      callback = type(second) == "function" and second
    end
  end
  callback = callback or function() end
  options = options or {}
  local setting_name = options.build_setting_name or options.buildSettingName or options.setting or options.name
  if not setting_name or setting_name == "" then
    callback(nil, { message = "build setting name is required", code = "invalid_build_setting" })
    return
  end
  resolve_target(value, options, function(item, err)
    if err then
      callback(nil, err)
      return
    end
    local args = target_args(item, options)
    args.buildSettingName = setting_name
    local setting_value = options.build_setting_value or options.buildSettingValue
    if setting_value == nil then
      setting_value = options.value
    end
    if setting_value ~= nil and setting_value ~= false then
      args.buildSettingValue = tostring(setting_value)
    end
    if options.append_value == true or options.appendValue == true then
      args.appendValue = true
    end
    workspace.call("UpdateTargetBuildSetting", args, function(result, call_err, context)
      if not state.matches_workspace_context(context) then
        callback(nil, state.stale_error("Xcode target build setting update"))
        return
      end
      if call_err then
        callback(nil, call_err)
        return
      end
      state.update({ last_target_settings = nil })
      callback(result, nil, context, item)
    end)
  end)
end

function M.update_build_setting(first, second, third, fourth)
  return update_setting(first, second, third, fourth)
end

M.update_target_build_setting = M.update_build_setting

function M.show_build_settings(first, second, third)
  local value, options, callback = normalize_target_call(first, second, third)
  callback = callback or function() end
  get_settings(value, options, function(result, err, context, item)
    if err then
      notify.error("could not get target build settings: " .. mcp.error_message(err))
      callback(nil, err)
      return
    end
    local values = {}
    if type(result) == "table" then
      local source = result.buildSettings or result.settings or result.values or result
      if type(source) == "table" then
        local function add_setting(name, setting)
          if name == nil or tostring(name) == "" then
            return
          end
          local text = type(setting) == "table"
              and (setting.evaluatedValue or setting.evaluated or setting.value or setting.targetValue or setting.defaultValue or vim.inspect(
                setting
              ))
            or setting
          table.insert(values, { name = tostring(name), value = tostring(text or "") })
        end

        if vim.islist(source) then
          for _, setting in ipairs(source) do
            if type(setting) == "table" then
              add_setting(
                setting.macroName or setting.name or setting.buildSettingName or setting.settingName or setting.key,
                setting
              )
            end
          end
        else
          for name, setting in pairs(source) do
            add_setting(name, setting)
          end
        end
      end
    end
    table.sort(values, function(left, right)
      return left.name < right.name
    end)
    local lines = {
      "Xcode Build Settings",
      string.rep("─", 56),
      "",
      "Target  " .. tostring(item and item.name or value or "unknown"),
      "",
    }
    if #values == 0 then
      table.insert(lines, vim.inspect(result))
    else
      for _, setting in ipairs(values) do
        table.insert(lines, string.format("%-36s %s", setting.name, setting.value))
      end
    end
    scratch.open("xcode.target_build_settings", "Xcode Build Settings", lines, {
      filetype = "xcode-target-build-settings",
    })
    callback(result, nil, context, item)
  end)
end

M.show_settings = M.show_build_settings

local function file_options(value, options)
  options = vim.deepcopy(options or {})
  if type(value) == "table" then
    options = vim.tbl_extend("force", options, value)
  end
  local item = {
    targetName = options.targetName or options.target_name or options.target,
    filePath = options.filePath or options.file_path or options.path,
    projectPath = options.projectPath or options.project_path,
  }
  return item, options
end

local function file_flags_call(tool, first, second, third, fourth)
  local value
  local options = {}
  local callback
  if type(first) == "function" then
    callback = first
    options = type(second) == "table" and vim.deepcopy(second) or {}
    value = options.targetName or options.target_name or options.target
  elseif type(first) == "table" then
    options = vim.deepcopy(first)
    value = options.targetName or options.target_name or options.target
    callback = type(second) == "function" and second or (type(third) == "function" and third)
  elseif type(first) == "string" then
    value = first
    if type(second) == "string" then
      options.filePath = second
      if type(third) == "function" then
        callback = third
      else
        options.compiler_flags = third
        callback = type(fourth) == "function" and fourth or nil
      end
    elseif type(second) == "table" then
      options = vim.deepcopy(second)
      callback = type(third) == "function" and third or (type(fourth) == "function" and fourth)
    else
      callback = type(second) == "function" and second
    end
  end
  if type(value) == "string" and not options.targetName and not options.target_name and not options.target then
    options.targetName = value
  end
  local item, merged = file_options(value, options)
  if type(first) == "table" then
    item, merged = file_options(first, merged)
  end
  callback = callback or function() end
  if not item.filePath or item.filePath == "" then
    callback(nil, { message = "file path is required", code = "invalid_file_path" })
    return
  end
  workspace.require_selected(function(_, workspace_err)
    if workspace_err then
      callback(nil, workspace_err)
      return
    end
    resolve_target(item.targetName, merged, function(target_item, target_err)
      if target_err then
        callback(nil, target_err)
        return
      end
      local inside, absolute_path = workspace.path_in_project(item.filePath)
      if inside ~= true then
        callback(nil, {
          message = inside == false and "file is outside the selected Xcode project root"
            or "could not determine the selected Xcode project root",
          code = "outside_project",
          path = item.filePath,
        })
        return
      end
      local file_path = workspace.relative_path(absolute_path)
      if type(file_path) ~= "string" or file_path == "" or file_path:sub(1, 1) == "/" then
        callback(nil, {
          message = "could not make the file project-relative",
          code = "outside_project",
          path = item.filePath,
        })
        return
      end

      local args = target_args(target_item, merged)
      args.filePath = file_path
      if tool == "UpdateFileCompilerFlags" then
        local flags = merged.compiler_flags or merged.compilerFlags
        if flags ~= nil and flags ~= false then
          args.compilerFlags = tostring(flags)
        end
        if merged.append_value == true or merged.appendValue == true then
          args.appendValue = true
        end
      end
      workspace.call(tool, args, function(result, call_err, context)
        if not state.matches_workspace_context(context) then
          callback(nil, state.stale_error("Xcode file compiler flags"))
          return
        end
        if call_err then
          callback(nil, call_err)
          return
        end
        callback(result, nil, context, target_item)
      end)
    end)
  end)
end

function M.get_file_compiler_flags(first, second, third, fourth)
  return file_flags_call("GetFileCompilerFlags", first, second, third, fourth)
end

M.file_compiler_flags = M.get_file_compiler_flags

function M.update_file_compiler_flags(first, second, third, fourth)
  return file_flags_call("UpdateFileCompilerFlags", first, second, third, fourth)
end

function M.complete(arglead)
  arglead = (arglead or ""):lower()
  local items = state.get().last_targets and state.get().last_targets.items or {}
  local result = {}
  for _, item in ipairs(items) do
    local name = item.targetName or item.name
    if name and (arglead == "" or name:lower():find(arglead, 1, true) == 1) then
      table.insert(result, name)
    end
  end
  table.sort(result)
  return result
end

return M
