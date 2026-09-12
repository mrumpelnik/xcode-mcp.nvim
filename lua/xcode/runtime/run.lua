local mcp = require("xcode.mcp")
local operations = require("xcode.operations")
local state = require("xcode.state")
local util = require("xcode.util")
local workspace = require("xcode.project.workspace")
local notify = require("xcode.ui.notify")
local artifacts = require("xcode.artifacts")

local M = {}

local function launch_reference(result)
  if type(result) ~= "table" then
    return nil
  end
  return result.launchSessionReference or result.launchSessionKey or result.sessionReference
end

local function says_nothing_running(result)
  if type(result) ~= "table" then
    return false
  end
  local message = result.stopResult or result.message or result.status or result.output
  if type(message) ~= "string" then
    return false
  end
  message = message:lower()
  return message:find("nothing", 1, true) ~= nil
    or message:find("not running", 1, true) ~= nil
    or message:find("no project is running", 1, true) ~= nil
    or message:find("no process is running", 1, true) ~= nil
end

local function build_error_count(result)
  if type(result) ~= "table" or type(result.buildErrors) ~= "table" then
    return 0
  end
  if vim.islist(result.buildErrors) then
    return #result.buildErrors
  end
  return 1
end

local function run_result_failed(result)
  if type(result) ~= "table" then
    return true
  end
  if build_error_count(result) > 0 then
    return true
  end
  if result.runResult == false then
    return true
  end
  local message = result.runResult or result.status or result.result
  if type(message) ~= "string" then
    return false
  end
  message = message:lower()
  return message:find("fail", 1, true) ~= nil
    or message:find("error", 1, true) ~= nil
    or message:find("unable", 1, true) ~= nil
    or message:find("could not", 1, true) ~= nil
    or message:find("not launched", 1, true) ~= nil
    or message:find("cancel", 1, true) ~= nil
end

local function run_failure(result)
  local errors = type(result) == "table" and result.buildErrors or nil
  local first = type(errors) == "table" and errors[1] or nil
  local message
  if first then
    if type(first) == "string" then
      message = first
    elseif type(first) == "table" then
      message = first.message or first.description or first.error or first.reason
    end
  end
  message = message or (type(result) == "table" and result.runResult)
  return {
    message = tostring(message or "Xcode could not run the project"),
    tool = "RunProject",
    raw = result,
  }
end

local function operation_error_message(label, err)
  if mcp.may_still_be_running(err) then
    return label .. " request ended before Xcode confirmed completion; the operation may still be running"
  end
  return nil
end

local function request_may_still_be_running(err)
  return mcp.may_still_be_running(err)
end

local function finish_run_operation(operation, details)
  operations.finish("run", operation, details)
end

local function mark_uncertain(operation, err, details)
  operations.uncertain("run", operation, err, details, mcp.error_message)
end

local function process_identifier(result)
  if type(result) ~= "table" then
    return nil
  end
  local identifier = result.processIdentifier
  if identifier == nil then
    return nil
  end
  local numeric = tonumber(identifier)
  if numeric and numeric > 0 and numeric % 1 == 0 then
    return numeric
  end
  return nil
end

function M.run(callback, opts)
  opts, callback = util.normalize_call(callback, opts)
  workspace.require_selected(function(current, err)
    if err then
      callback(nil, err)
      return
    end
    workspace.warn_if_buffer_outside()
    local run_context = state.context_snapshot()
    local operation, operation_err = operations.begin("run", run_context, { args = vim.deepcopy(opts) })
    if operation_err then
      notify.warn(operation_err.message)
      callback(nil, operation_err)
      return
    end
    local request_context = run_context.key
    local unlock_hint = opts.unlock_device == true and " (unlock the device)" or ""
    notify.info("Running " .. (current.scheme or "project") .. "…" .. unlock_hint)
    operations.update("run", operation, { phase = "running" })
    workspace.call("RunProject", { attachDebugger = false }, function(result, call_err, context)
      if not state.matches_workspace_context(context or request_context) then
        if request_may_still_be_running(call_err) then
          mark_uncertain(operation, call_err)
          notify.warn(operation_error_message("Run", call_err))
          callback(result, call_err)
          return
        end
        callback(nil, state.stale_error("Xcode run"))
        return
      end
      if call_err then
        local previous = vim.deepcopy(state.get().run or {})
        if not request_may_still_be_running(call_err) then
          previous.running = false
        end
        previous.last_error = mcp.error_message(call_err)
        state.set_run(previous)
        state.update({
          last_run = {
            context = vim.deepcopy(run_context),
            args = vim.deepcopy(opts),
            result = result,
            error = mcp.error_message(call_err),
          },
        })
        if request_may_still_be_running(call_err) then
          mark_uncertain(operation, call_err)
        else
          finish_run_operation(operation, {
            phase = "failed",
            error = mcp.error_message(call_err),
          })
        end
        local uncertain = operation_error_message("Run", call_err)
        if uncertain then
          notify.warn(uncertain)
        end
        notify.error("run failed: " .. mcp.error_message(call_err))
        callback(nil, call_err)
        return
      end
      if run_result_failed(result) then
        local run_err = run_failure(result)
        local run_artifacts = artifacts.collect(result)
        state.set_run(vim.tbl_extend("force", vim.deepcopy(state.get().run or {}), {
          launch_session_reference = launch_reference(result),
          process_identifier = nil,
          full_log_path = run_artifacts.full_log_path,
          result = result,
          running = false,
        }))
        state.update({
          last_run = {
            context = vim.deepcopy(run_context),
            args = vim.deepcopy(opts),
            result = result,
            error = run_err.message,
          },
        })
        finish_run_operation(operation, { phase = "failed", error = run_err.message })
        notify.error("run failed: " .. mcp.error_message(run_err))
        callback(result, run_err)
        return
      end
      local pid = process_identifier(result)
      local run_artifacts = artifacts.collect(result)
      state.set_run(vim.tbl_extend("force", vim.deepcopy(state.get().run or {}), {
        launch_session_reference = launch_reference(result),
        process_identifier = pid,
        full_log_path = run_artifacts.full_log_path,
        result = result,
        running = true,
        last_error = nil,
      }))
      state.update({
        last_run = {
          context = vim.deepcopy(run_context),
          args = vim.deepcopy(opts),
          result = result,
          error = nil,
        },
      })
      finish_run_operation(operation, { phase = "completed", result = result })
      notify.info("Run started")
      local console = require("xcode.runtime.console")
      console.refresh_open()
      callback(result, nil)
    end)
  end)
end

function M.stop(callback)
  callback = callback or function() end
  if not state.get().workspace then
    state.set_run({ running = false })
    notify.info("Nothing is running")
    callback(nil, nil)
    return
  end

  workspace.warn_if_buffer_outside()
  local run_context = state.context_snapshot()
  local operation, operation_err = operations.begin("run", run_context, { mode = "stop" })
  if operation_err then
    notify.warn(operation_err.message)
    callback(nil, operation_err)
    return
  end
  operations.update("run", operation, { phase = "stopping" })
  local request_context = run_context.key
  workspace.call("StopProject", {}, function(result, err, context)
    if not state.matches_workspace_context(context or request_context) then
      if request_may_still_be_running(err) then
        notify.warn(operation_error_message("Stop", err))
        callback(result, err)
        return
      end
      finish_run_operation(operation, { phase = "stale", stale = true })
      callback(result, state.stale_error("Xcode stop"))
      return
    end
    if err then
      local previous = vim.deepcopy(state.get().run or {})
      previous.result = result
      previous.last_error = mcp.error_message(err)
      state.set_run(previous)
      if request_may_still_be_running(err) then
        mark_uncertain(operation, err)
      else
        finish_run_operation(operation, {
          phase = "failed",
          error = mcp.error_message(err),
        })
      end
      local uncertain = operation_error_message("Stop", err)
      if uncertain then
        notify.warn(uncertain)
      end
      notify.error("could not stop project: " .. mcp.error_message(err))
      callback(nil, err)
      return
    end
    state.set_run(vim.tbl_extend("force", vim.deepcopy(state.get().run or {}), {
      running = false,
      result = result,
      last_error = nil,
    }))
    finish_run_operation(operation, { phase = "completed", result = result })
    if says_nothing_running(result) then
      notify.info("Nothing is running")
    else
      notify.info("Run stopped")
    end
    require("xcode.runtime.console").refresh_open()
    callback(result, nil)
  end)
end

function M.repeat_last(callback)
  callback = callback or function() end
  local last = state.get().last_run
  if type(last) ~= "table" then
    local err = { message = "no previous Xcode run to repeat", code = "no_previous_operation" }
    notify.warn(err.message)
    callback(nil, err)
    return
  end
  if last.context and not state.matches_workspace_context(last.context) then
    callback(nil, state.stale_error("Xcode repeated run"))
    return
  end
  return M.run(callback, last.args or {})
end

M.launch_reference = launch_reference
M.run_result_failed = run_result_failed
return M
