local config = require("xcode.config")
local state = require("xcode.state")
local operations = require("xcode.operations")
local server = require("xcode.build.server")

local M = {}
local active_request
local KILL_GRACE_MS = 1000

local function make_result(target, status, values)
  local result = vim.tbl_extend("force", {
    status = status,
    ok = status == "success",
    path = target and target.path or nil,
    root = target and target.root or nil,
    scheme = target and target.scheme or nil,
  }, values or {})
  result.ok = result.status == "success"
  return result
end

local function close_timer(timer)
  if timer and not timer:is_closing() then
    timer:stop()
    timer:close()
  end
end

local function report_callback(request, result, err)
  if request.callback_reported then
    return
  end
  request.callback_reported = true
  request.callback(result, err)
end

local function result_error(result)
  return { message = result.error, result = vim.deepcopy(result) }
end

local function signal_process(request, signal)
  local process = request.process
  if type(process) ~= "table" or type(process.kill) ~= "function" then
    return false
  end
  local ok, result = pcall(process.kill, process, signal)
  return ok and result ~= false
end

local function start_kill_escalation(request)
  if request.kill_timer or request.exit_result then
    return
  end
  local timer = (vim.uv or vim.loop).new_timer()
  request.kill_timer = timer
  timer:start(KILL_GRACE_MS, 0, function()
    vim.schedule(function()
      if active_request ~= request or request.exit_result or request.kill_timer ~= timer then
        close_timer(timer)
        return
      end
      close_timer(timer)
      request.kill_timer = nil
      signal_process(request, 9)
    end)
  end)
end

local function stop_process(request, reason)
  if active_request ~= request or request.exit_result or request.stop_reason then
    return false
  end

  request.stop_reason = reason
  operations.update("build", request.operation, {
    phase = reason == "cancelled" and "cancelling" or "terminating",
    stop_reason = reason,
  })
  signal_process(request, 15)
  start_kill_escalation(request)

  local timeout = request.timeout_sec
  local message = reason == "timeout"
      and ("xcodebuild clean timed out after " .. tostring(timeout) .. " seconds; waiting for process termination")
    or "xcodebuild clean cancellation requested; waiting for process termination"
  local result = make_result(request.target, reason, {
    reason = reason,
    command = request.executable,
    args = request.args,
    timeout_sec = reason == "timeout" and timeout or nil,
    error = message,
  })
  report_callback(request, result, result_error(result))
  return true
end

local function process_exited(request, process)
  if active_request ~= request or request.finished then
    return
  end

  request.finished = true
  close_timer(request.timeout_timer)
  close_timer(request.kill_timer)
  active_request = nil

  local code = type(process) == "table" and process.code or nil
  local stdout = type(process) == "table" and process.stdout or nil
  local stderr = type(process) == "table" and process.stderr or nil
  local result
  local err
  if request.stop_reason then
    local reason = request.stop_reason
    local message = reason == "timeout"
        and ("xcodebuild clean timed out after " .. tostring(request.timeout_sec) .. " seconds")
      or "xcodebuild clean was cancelled"
    result = make_result(request.target, reason, {
      reason = reason,
      command = request.executable,
      args = request.args,
      timeout_sec = reason == "timeout" and request.timeout_sec or nil,
      code = code,
      stdout = stdout,
      stderr = stderr,
      error = message,
    })
    err = result_error(result)
  elseif not state.matches_workspace_context(request.context_key) then
    result = make_result(request.target, "skipped", {
      reason = "context_changed",
      stale = true,
      code = code,
      stdout = stdout,
      stderr = stderr,
      error = "Xcode clean completed after the active Xcode context changed",
    })
    err = result_error(result)
  elseif code ~= 0 then
    local message = vim.trim(stderr or "")
    if message == "" then
      message = vim.trim(stdout or "")
    end
    if message == "" then
      message = "xcodebuild clean exited with code " .. tostring(code)
    end
    result = make_result(request.target, "failure", {
      reason = "command_failed",
      command = request.executable,
      args = request.args,
      code = code,
      stdout = stdout,
      stderr = stderr,
      error = message,
    })
    err = result_error(result)
  else
    result = make_result(request.target, "success", {
      command = request.executable,
      args = request.args,
      code = code,
      stdout = stdout,
      stderr = stderr,
    })
  end

  operations.finish("build", request.operation, {
    phase = result.ok and "completed" or "failed",
    success = result.ok,
  })
  report_callback(request, result, err)
end

local function timeout_seconds()
  local options = config.get().build_server or {}
  local value = tonumber(options.timeout_sec)
  if value and value > 0 then
    return value
  end
  local mcp_options = config.get().mcp_stdio or {}
  value = tonumber(mcp_options.request_timeout_sec)
  if value and value > 0 then
    return value
  end
  return 120
end

local function start_timeout(request)
  if request.timeout_sec <= 0 or request.exit_result then
    return
  end
  local timer = (vim.uv or vim.loop).new_timer()
  request.timeout_timer = timer
  timer:start(math.max(1, math.floor(request.timeout_sec * 1000)), 0, function()
    vim.schedule(function()
      if active_request ~= request or request.exit_result or request.timeout_timer ~= timer then
        close_timer(timer)
        return
      end
      close_timer(timer)
      request.timeout_timer = nil
      stop_process(request, "timeout")
    end)
  end)
end

function M.is_running()
  return active_request ~= nil
end

function M.cancel()
  if not active_request then
    return false
  end
  return stop_process(active_request, "cancelled")
end

function M.run(callback)
  callback = callback or function() end

  if active_request then
    local result = make_result(nil, "failure", {
      reason = "clean_in_progress",
      error = "an xcodebuild clean is already in progress",
    })
    callback(result, result_error(result))
    return nil
  end

  local current_state = state.get()
  if
    current_state.building
    or (current_state.operations and current_state.operations.build)
    or operations.build_guard()
  then
    local result = make_result(nil, "failure", {
      reason = "build_in_progress",
      error = "cannot clean build products while an Xcode MCP build is in progress",
    })
    callback(result, result_error(result))
    return nil
  end

  local target, target_error = server.current_target()
  if target_error then
    local result = make_result(target, target_error.status, {
      reason = target_error.reason,
      error = target_error.error,
    })
    callback(result, result_error(result))
    return nil
  end

  local executable = vim.fn.exepath("xcodebuild")
  if type(executable) ~= "string" or executable == "" then
    local result = make_result(target, "unavailable", {
      reason = "executable_missing",
      error = "could not find executable xcodebuild",
    })
    callback(result, result_error(result))
    return nil
  end

  local args = {
    executable,
    target.kind == "project" and "-project" or "-workspace",
    target.path,
    "-scheme",
    target.scheme,
  }
  local build_root = server.status().build_root
  if build_root then
    vim.list_extend(args, { "-derivedDataPath", build_root })
  end
  table.insert(args, "clean")
  local operation, operation_error = operations.begin("build", state.context_snapshot(), {
    phase = "cleaning",
    kind = "clean",
  })
  if operation_error then
    callback(nil, operation_error)
    return nil
  end
  local context_key = state.context_key()
  local env
  local developer_dir = config.get().developer_dir
  if type(developer_dir) == "string" and developer_dir ~= "" then
    env = { DEVELOPER_DIR = developer_dir }
  end
  local request = {
    callback = callback,
    operation = operation,
    target = target,
    executable = executable,
    args = args,
    context_key = context_key,
    timeout_sec = timeout_seconds(),
  }
  active_request = request
  local ok, process_or_error = pcall(vim.system, args, {
    cwd = target.root,
    env = env,
    text = true,
  }, function(process)
    request.exit_result = process
    vim.schedule(function()
      process_exited(request, process)
    end)
  end)

  if not ok then
    active_request = nil
    operations.finish("build", operation, { phase = "failed", success = false })
    local result = make_result(target, "failure", {
      reason = "could_not_start",
      command = executable,
      args = args,
      error = "could not start xcodebuild clean: " .. tostring(process_or_error),
    })
    callback(result, result_error(result))
    return nil
  end

  request.process = process_or_error
  start_timeout(request)
  return process_or_error
end

return M
