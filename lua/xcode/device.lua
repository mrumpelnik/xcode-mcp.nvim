local mcp = require("xcode.mcp")
local operations = require("xcode.operations")
local state = require("xcode.state")
local util = require("xcode.util")
local workspace = require("xcode.project.workspace")
local notify = require("xcode.ui.notify")
local scratch = require("xcode.ui.scratch")

local M = {}
local device_starting = false

local function session_key(result)
  if type(result) ~= "table" then
    return nil
  end
  for _, key in ipairs({ "interactionSessionKey", "interactSessionKey", "sessionKey", "sessionIdentifier" }) do
    if type(result[key]) == "string" and result[key] ~= "" then
      return result[key]
    end
  end
  for _, key in ipairs({ "session", "interactionSession", "result", "data" }) do
    local nested = session_key(result[key])
    if nested then
      return nested
    end
  end
  return nil
end

local normalize_call = util.normalize_call

local function value_count(value)
  if type(value) == "table" then
    local count = 0
    for _ in pairs(value) do
      count = count + 1
    end
    return count
  end
  if type(value) == "string" and value ~= "" then
    return #vim.split(value, "%s+", { trimempty = true })
  end
  return value == nil and 0 or 1
end

local function environment_names(value)
  if type(value) ~= "table" then
    return {}
  end
  local names = {}
  local seen = {}
  local function add(name)
    if type(name) == "string" and name ~= "" and not seen[name] then
      seen[name] = true
      table.insert(names, name)
    end
  end
  if vim.islist(value) then
    for _, item in ipairs(value) do
      if type(item) == "string" then
        add(item:match("^([^=]+)=") or item)
      elseif type(item) == "table" then
        add(item.name or item.key or item.variable)
      end
    end
  else
    for name in pairs(value) do
      add(name)
    end
  end
  table.sort(names)
  return names
end

local function summarize_options(options)
  local summary = {}
  options = options or {}
  if options.workspace_session ~= nil then
    summary.workspace_session = options.workspace_session == true
  end
  for _, key in ipairs({ "device_identifier", "deviceIdentifier", "device" }) do
    if options[key] ~= nil then
      summary.device_identifier = tostring(options[key])
      break
    end
  end
  for _, key in ipairs({ "session_identifier", "sessionIdentifier" }) do
    if options[key] ~= nil then
      summary.session_identifier = tostring(options[key])
      break
    end
  end

  local arguments = options.command_line_arguments or options.commandLineArguments
  if arguments ~= nil then
    summary.command_line_argument_count = value_count(arguments)
  end
  local environment = options.environment_variables or options.environmentVariables
  if environment ~= nil then
    local names = environment_names(environment)
    summary.environment_variable_count = #names
    summary.environment_variable_names = names
  end
  return summary
end

local safe_result_keys = {
  running = true,
  ended = true,
  screenshotPath = true,
  thumbnailScreenshotPath = true,
  hierarchyPath = true,
  logsPath = true,
  logPath = true,
  applicationState = true,
}

local function safe_result(result)
  if type(result) ~= "table" then
    return nil
  end
  local summary = {}
  for key in pairs(safe_result_keys) do
    local value = result[key]
    if type(value) == "string" or type(value) == "number" or type(value) == "boolean" then
      summary[key] = value
    elseif type(value) == "table" and key == "applicationState" then
      summary[key] = vim.deepcopy(value)
    end
  end
  return next(summary) and summary or nil
end

local function begin(name, options)
  local operation, err = operations.begin(name, state.context_snapshot(), options)
  if err then
    notify.warn(err.message)
  end
  return operation, err
end

local function finish(name, operation, details)
  operations.finish(name, operation, details)
end

local function request_may_still_be_running(err)
  return mcp.may_still_be_running(err)
end

local function finish_error(operation, err, details)
  local uncertain = request_may_still_be_running(err)
  local values = vim.tbl_extend("force", {}, details or {}, {
    phase = uncertain and "uncertain" or "failed",
    uncertain = uncertain or nil,
    error = err and mcp.error_message(err) or nil,
  })
  finish("device", operation, values)
  return uncertain
end

local function remember(result, options, key, ended, session_context)
  local previous = vim.deepcopy(state.get().last_device or {})
  if previous.ended == true and not ended then
    previous = {}
  end
  local workspace_session = options.workspace_session
  if workspace_session == nil then
    workspace_session = previous.workspace_session
  end
  if workspace_session == nil then
    workspace_session = true
  end
  local result_summary = safe_result(result)
  if result_summary then
    result_summary = vim.tbl_extend("force", previous.result or {}, result_summary)
  else
    result_summary = previous.result
  end
  local value = vim.tbl_extend("force", previous, {
    context = vim.deepcopy(session_context or previous.context or state.context_snapshot()),
    result = result_summary,
    options = summarize_options(options),
    session_key = key or previous.session_key,
    workspace_session = workspace_session == true,
    ended = ended,
  })
  state.update({ last_device = value })
  return value
end

local function active_session_error()
  local session = state.get().last_device
  if type(session) ~= "table" or session.ended == true then
    return nil
  end
  return {
    message = "a device interaction session is already active",
    code = "device_session_active",
  }
end

local function current_key(options)
  options = options or {}
  return options.interaction_session_key
    or options.interactionSessionKey
    or options.session_key
    or (state.get().last_device and not state.get().last_device.ended and state.get().last_device.session_key)
end

local function session_workspace_key(session)
  local context = type(session) == "table" and session.context or nil
  if type(context) ~= "table" then
    return nil
  end
  if context.workspace_key then
    return context.workspace_key
  end
  return state.workspace_key({
    id = context.workspace_id or context.workspaceIdentifier,
    path = context.workspace_path or context.workspacePath,
  })
end

local function session_matches_workspace(session)
  local current_workspace = state.get().workspace
  if type(current_workspace) ~= "table" then
    return false
  end
  local current_key = state.workspace_key(current_workspace)
  local saved_key = session_workspace_key(session)
  return current_key ~= nil and saved_key ~= nil and current_key == saved_key
end

local function display_result(result)
  if type(result) ~= "table" then
    return
  end
  local lines = vim.split(vim.inspect(safe_result(result) or {}), "\n", { plain = true })
  scratch.open("xcode.device_inspection", "Xcode Device Inspection", lines, {
    filetype = "xcode-device-inspection",
  })
end

function M.start(first, second)
  local options, callback = normalize_call(first, second)
  if device_starting then
    local err = { message = "device session start is already in progress", code = "operation_in_flight" }
    notify.warn(err.message)
    callback(nil, err)
    return
  end
  local existing_error = active_session_error()
  if existing_error then
    notify.warn(existing_error.message)
    callback(nil, existing_error)
    return
  end
  device_starting = true

  local args = {
    sessionIdentifier = options.session_identifier or options.sessionIdentifier or "Neovim Device Session",
  }
  local device_identifier = options.device_identifier or options.deviceIdentifier or options.device
  if device_identifier and device_identifier ~= "" then
    args.deviceIdentifier = tostring(device_identifier)
  end
  if options.workspace_session == false and not args.deviceIdentifier then
    device_starting = false
    local err = {
      message = "a device identifier is required for a workspace-free device session",
      code = "invalid_device_identifier",
    }
    notify.warn(err.message)
    callback(nil, err)
    return
  end

  local function done(result, err, context, operation, session_context, workspace_bound)
    device_starting = false
    local stale = workspace_bound and not state.matches_workspace_context(context or session_context)
    local key = session_key(result)
    if stale then
      if not err and key then
        remember(result, options, key, false, session_context)
      elseif request_may_still_be_running(err) then
        finish_error(operation, err, { stale = true })
      else
        finish("device", operation, { phase = "stale", stale = true })
      end
      callback(nil, state.stale_error("Xcode device session"))
      return
    end
    if err then
      finish_error(operation, err)
      callback(nil, err)
      return
    end
    if not key then
      local missing_key_error = {
        message = "Xcode returned no device interaction session key",
        code = "device_session_key_missing",
      }
      finish("device", operation, { phase = "failed", error = missing_key_error.message })
      notify.error(missing_key_error.message)
      callback(nil, missing_key_error)
      return
    end
    remember(result, options, key, false, session_context)
    finish("device", operation, {
      phase = "completed",
      result = safe_result(result),
    })
    notify.info("Device interaction session started")
    callback(result, nil, context)
  end

  local function start_request(tool, use_workspace)
    local existing = active_session_error()
    if existing then
      device_starting = false
      notify.warn(existing.message)
      callback(nil, existing)
      return
    end
    local operation, operation_err = begin("device", { mode = "start", options = summarize_options(options) })
    if operation_err then
      device_starting = false
      callback(nil, operation_err)
      return
    end
    if use_workspace then
      local session_context = state.context_snapshot()
      workspace.call(tool, args, function(result, err, context)
        done(result, err, context, operation, session_context, true)
      end)
    else
      mcp.call(tool, args, function(result, err)
        done(result, err, nil, operation, { workspace_independent = true }, false)
      end)
    end
  end

  if options.workspace_session ~= false then
    workspace.require_selected(function(_, selection_err)
      if selection_err then
        device_starting = false
        callback(nil, selection_err)
        return
      end
      start_request("DeviceInteractionStartWorkspaceSession", true)
    end)
  else
    start_request("DeviceInteractionStartSession", false)
  end
end

function M.start_session(first, second)
  if type(first) == "string" then
    return M.start({ workspace_session = false, device_identifier = first }, second)
  end
  local options, callback = normalize_call(first, second)
  options.workspace_session = false
  return M.start(options, callback)
end

M.start_workspace_session = function(options, callback)
  if type(options) == "function" then
    callback = options
    options = {}
  end
  options = vim.tbl_extend("force", {}, options or {}, { workspace_session = true })
  return M.start(options, callback)
end

function M.install_and_run(first, second)
  local options, callback = normalize_call(first, second)
  local key = current_key(options)
  if not key then
    local err = { message = "start a device interaction session first", code = "no_device_session" }
    notify.warn(err.message)
    callback(nil, err)
    return
  end
  local session = state.get().last_device or {}
  if session.workspace_session == false then
    local err = {
      message = "device install and run requires a workspace-bound device session",
      code = "workspace_session_required",
    }
    notify.warn(err.message)
    callback(nil, err)
    return
  end
  if not session_matches_workspace(session) then
    local err = {
      message = "device install and run requires the workspace that owns the active device session",
      code = "stale_device_session",
      session_context = vim.deepcopy(session.context),
    }
    notify.warn(err.message)
    callback(nil, err)
    return
  end
  local operation, operation_err = begin("device", { mode = "install_and_run" })
  if operation_err then
    callback(nil, operation_err)
    return
  end
  local args = { interactionSessionKey = key }
  if options.command_line_arguments or options.commandLineArguments then
    args.commandLineArguments = options.command_line_arguments or options.commandLineArguments
  end
  if options.environment_variables or options.environmentVariables then
    args.environmentVariables = options.environment_variables or options.environmentVariables
  end
  workspace.call("DeviceInteractionInstallAndRun", args, function(result, err, context)
    if not state.matches_workspace_context(context) then
      if request_may_still_be_running(err) then
        finish_error(operation, err, { stale = true })
      else
        finish("device", operation, { phase = "stale", stale = true })
      end
      callback(nil, state.stale_error("Xcode device install and run"))
      return
    end
    if err then
      local uncertain = finish_error(operation, err)
      if uncertain then
        notify.warn(
          "Device install and run ended before Xcode confirmed completion; the operation may still be running"
        )
      end
      callback(nil, err)
      return
    end
    remember(result, options, session_key(result) or key, false)
    finish("device", operation, { phase = "completed", result = safe_result(result) })
    notify.info("Device app installed and running")
    callback(result, nil, context)
  end)
end

M.install_run = M.install_and_run

function M.synthesize(first, second, third)
  local options, callback
  local command
  if type(first) == "string" then
    command = first
    options = type(second) == "table" and second or {}
    callback = type(second) == "function" and second or (type(third) == "function" and third)
  else
    options, callback = normalize_call(first, second)
    command = options.interaction_command or options.interactionCommand or options.command
  end
  callback = callback or function() end
  options = options or {}
  local key = current_key(options)
  local session = state.get().last_device or {}
  local workspace_bound = options.workspace_session ~= false and session.workspace_session ~= false
  if not key then
    local err = { message = "start a device interaction session first", code = "no_device_session" }
    notify.warn(err.message)
    callback(nil, err)
    return
  end
  if not command or command == "" then
    command = ""
  end
  local operation, operation_err = begin("device", { mode = "synthesize" })
  if operation_err then
    callback(nil, operation_err)
    return
  end
  local args = {
    interactSessionKey = key,
    interactionCommand = command,
  }
  local bundle_id = options.activation_bundle_id or options.activationBundleId
  if bundle_id then
    args.activationBundleId = bundle_id
  end
  local request_context = state.context_key()
  mcp.call("DeviceInteractionSynthesize", args, function(result, err)
    if workspace_bound and not state.matches_workspace_context(request_context) then
      if request_may_still_be_running(err) then
        finish_error(operation, err, { stale = true })
      else
        finish("device", operation, { phase = "stale", stale = true })
      end
      callback(nil, state.stale_error("Xcode device interaction"))
      return
    end
    if err then
      local uncertain = finish_error(operation, err)
      if uncertain then
        notify.warn("Device interaction ended before Xcode confirmed completion; the operation may still be running")
      end
      callback(nil, err)
      return
    end
    remember(result, options, key, false)
    finish("device", operation, { phase = "completed", result = safe_result(result) })
    display_result(result)
    callback(result, nil)
  end)
end

M.interact = M.synthesize

function M.end_session(first, second)
  local options, callback = normalize_call(first, second)
  local key = current_key(options)
  if not key then
    local err = { message = "no device interaction session to close", code = "no_device_session" }
    callback(nil, err)
    return
  end
  local operation, operation_err = begin("device", { mode = "end" })
  if operation_err then
    callback(nil, operation_err)
    return
  end
  local request_context = state.context_key()
  mcp.call("DeviceInteractionEndSession", { interactionSessionKey = key }, function(result, err)
    if err then
      local uncertain = finish_error(operation, err)
      if uncertain then
        notify.warn("Device session end ended before Xcode confirmed completion; the session may still be active")
      end
      callback(nil, err)
      return
    end
    remember(result, options, key, true)
    finish("device", operation, {
      phase = "completed",
      result = safe_result(result),
      context = request_context,
    })
    notify.info("Device interaction session closed")
    callback(result, nil)
  end)
end

M.close_session = M.end_session

function M.inspect(first, second)
  local options, callback = normalize_call(first, second)
  local existing_key = current_key(options)
  local function synthesize_and_close(key)
    options = vim.tbl_extend("force", {}, options, { interaction_session_key = key })
    M.synthesize(options.interaction_command or options.interactionCommand or "", options, function(result, err)
      if existing_key or options.close_session == false then
        callback(result, err)
        return
      end
      M.end_session(options, function(_, end_err)
        callback(result, err or end_err)
      end)
    end)
  end
  if existing_key then
    synthesize_and_close(existing_key)
    return
  end
  M.start(options, function(result, err)
    if err then
      callback(nil, err)
      return
    end
    local key = session_key(result) or current_key(options)
    if not key then
      callback(nil, { message = "Xcode returned no device interaction session key" })
      return
    end
    synthesize_and_close(key)
  end)
end

M.screenshot = M.inspect
M.hierarchy = M.inspect

function M.session()
  return vim.deepcopy(state.status().last_device)
end

M.session_key = session_key

return M
