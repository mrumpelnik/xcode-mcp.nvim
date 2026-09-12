local adapter = require("xcode.dap.adapter")
local command = require("xcode.dap.commands")
local dap_events = require("xcode.dap.events")
local dap_ui = require("xcode.dap.ui")
local session_scope = require("xcode.dap.session")
local target = require("xcode.dap.target")
local notify_backend = require("xcode.ui.notify")
local operations = require("xcode.operations")
local state = require("xcode.state")

local M = {}
local configured = false
local setup_options = {}
local dap_starting = false
local dap_start_generation = 0
local pending_start

local function notify(level, message)
  notify_backend[level](message)
end

local function close_timer(timer)
  if not timer then
    return
  end
  pcall(function()
    timer:stop()
    timer:close()
  end)
end

local function refuse_active_session(dap, action)
  if not dap.session() then
    return false
  end
  notify("warn", "a DAP session is already active; stop it before " .. action)
  return true
end

local function cancelled_start_error()
  return {
    message = "DAP startup was cancelled",
    code = "operation_cancelled",
    operation = "dap",
  }
end

local function finish_pending_start(request, result, err)
  if pending_start ~= request or request.completed then
    return false
  end
  request.completed = true
  close_timer(request.timer)
  request.timer = nil
  pending_start = nil
  dap_starting = false
  request.callback(result, err)
  return true
end

local function release_pending_start(request)
  if pending_start ~= request or request.completed then
    return false
  end
  request.completed = true
  close_timer(request.timer)
  request.timer = nil
  pending_start = nil
  dap_starting = false
  return true
end

local function cancel_pending_start()
  local request = pending_start
  if not request then
    dap_starting = false
    dap_start_generation = dap_start_generation + 1
    return false
  end
  dap_start_generation = dap_start_generation + 1
  finish_pending_start(request, nil, cancelled_start_error())
  return true
end

local function attach(dap, selected, result, operation, callback)
  local process_id = tonumber(result and result.processIdentifier) or target.process_identifier()
  if type(process_id) ~= "number" or process_id <= 0 or process_id % 1 ~= 0 then
    operations.finish("dap", operation, { phase = "failed", error = "missing process identifier" })
    notify("error", "Xcode did not return a process identifier for lldb-dap")
    if callback then
      callback(nil, { message = "Xcode did not return a process identifier for lldb-dap" })
    end
    return
  end

  notify("info", "Xcode launched; preparing lldb-dap attach...")
  local configuration, configuration_error = target.configuration(process_id, selected, setup_options)
  if not configuration then
    operations.finish("dap", operation, { phase = "failed", error = configuration_error })
    notify("error", configuration_error)
    if callback then
      callback(nil, { message = configuration_error })
    end
    return
  end

  local listener_name = "xcode_mcp_attach_" .. tostring(operation.id)
  dap.listeners = dap.listeners or {}
  dap.listeners.after = dap.listeners.after or {}
  dap.listeners.after.initialize = dap.listeners.after.initialize or {}
  dap.listeners.after.attach = dap.listeners.after.attach or {}
  dap.listeners.after.disconnect = dap.listeners.after.disconnect or {}
  local after_initialize = dap.listeners.after.initialize
  local after_attach = dap.listeners.after.attach
  local after_disconnect = dap.listeners.after.disconnect
  local attach_timer
  local done = false

  local function clear_attach_timer()
    close_timer(attach_timer)
    attach_timer = nil
  end

  local function matches_session(session)
    if not session_scope.is_xcode(session) then
      return false
    end
    local session_config = session.config or {}
    return session_config.name == configuration.name
      or tostring(session_config.pid or "") == tostring(configuration.pid or "") and configuration.pid ~= nil
      or (session_config.attachCommands and configuration.attachCommands and vim.deep_equal(
        session_config.attachCommands,
        configuration.attachCommands
      ))
      or (session_config.request == configuration.request and session_config.type == configuration.type)
  end

  local function remove_listeners()
    if after_initialize[listener_name] then
      after_initialize[listener_name] = nil
    end
    if after_attach[listener_name] then
      after_attach[listener_name] = nil
    end
    if after_disconnect[listener_name] then
      after_disconnect[listener_name] = nil
    end
  end

  local function disconnect_if_current(session)
    if not session or session.closed or not matches_session(session) then
      return
    end
    pcall(function()
      session:disconnect({ terminateDebuggee = false })
    end)
  end

  local function finish_attach(session, attach_error)
    if done or (session and not matches_session(session)) or (not session and not attach_error) then
      return
    end
    done = true
    clear_attach_timer()
    remove_listeners()
    if attach_error then
      local message = type(attach_error) == "table" and tostring(attach_error.message or attach_error)
        or tostring(attach_error)
      operations.finish("dap", operation, { phase = "failed", error = message })
      notify("error", "lldb-dap attach failed: " .. message)
      if callback then
        callback(nil, {
          message = message,
          code = (type(attach_error) == "table" and attach_error.code) or "dap_attach_failed",
          raw = attach_error,
        })
      end
      return
    end

    state.update({
      last_dap = {
        context = state.context_snapshot(),
        destination = vim.deepcopy(selected),
        configuration = vim.deepcopy(configuration),
      },
    })
    operations.finish("dap", operation, { phase = "completed", destination = selected })
    if callback then
      callback(configuration, nil)
    end
  end

  after_initialize[listener_name] = function(session, initialize_error)
    if initialize_error then
      finish_attach(session, initialize_error)
      disconnect_if_current(session)
    end
  end
  after_attach[listener_name] = function(session, attach_error)
    finish_attach(session, attach_error)
    if attach_error then
      disconnect_if_current(session)
    end
  end
  after_disconnect[listener_name] = function(session)
    finish_attach(session, { message = "lldb-dap disconnected before attach completed" })
  end

  local process_label = selected.kind == "device" and "device process " or "process "
  notify("info", "Attaching lldb-dap to " .. process_label .. tostring(process_id) .. "...")

  local attach_timeout = tonumber(setup_options.attach_timeout_sec) or 30
  if attach_timeout <= 0 then
    attach_timeout = 30
  end
  attach_timer = vim.uv.new_timer()
  attach_timer:start(attach_timeout * 1000, 0, function()
    vim.schedule(function()
      if done or not attach_timer then
        return
      end
      local session = session_scope.current(dap)
      local timeout_error = {
        message = "lldb-dap attach timed out",
        code = "dap_attach_timeout",
        timeout = true,
      }
      finish_attach(nil, timeout_error)
      disconnect_if_current(session)
    end)
  end)

  local ok, run_result, returned_error = pcall(dap.run, configuration)
  if not ok or run_result == false or returned_error ~= nil then
    local raw_error = not ok and run_result or returned_error or "dap.run failed"
    local session = session_scope.current(dap)
    finish_attach(nil, {
      message = type(raw_error) == "table" and tostring(raw_error.message or raw_error) or tostring(raw_error),
      code = "dap_attach_failed",
      raw = raw_error,
    })
    disconnect_if_current(session)
  end
end

local function launch(xcode, dap, selected, operation, callback)
  notify("info", "Launching Xcode target for lldb-dap...")
  xcode.run(function(result, err)
    if err then
      operations.finish("dap", operation, { phase = "failed", error = tostring(err.message or err) })
      notify("error", "Xcode launch failed: " .. tostring(err.message or err))
      if callback then
        callback(nil, err)
      end
      return
    end
    operations.update("dap", operation, { phase = "attaching" })
    attach(dap, selected, result, operation, callback)
  end, { unlock_device = selected.kind == "device" })
end

local function start_target(xcode, dap, selected, was_running, operation, callback)
  if not was_running then
    launch(xcode, dap, selected, operation, callback)
    return
  end

  notify("info", "Stopping the existing Xcode target...")
  xcode.stop(function(_, err)
    if err then
      operations.finish("dap", operation, { phase = "failed", error = tostring(err.message or err) })
      notify("error", "could not stop the existing Xcode target: " .. tostring(err.message or err))
      if callback then
        callback(nil, err)
      end
      return
    end
    launch(xcode, dap, selected, operation, callback)
  end)
end

function M.available(options)
  return adapter.available(options)
end

function M.setup(options)
  if configured then
    return M, nil
  end

  setup_options = vim.deepcopy(options or {})
  local path, setup_error = adapter.setup(setup_options)
  if not path then
    return nil, setup_error
  end

  local dap = require("dap")
  dap_ui.setup(dap)
  dap_events.setup(dap, setup_options, notify)
  local actions = require("xcode.dap.actions")
  command.register({
    start = M.start,
    stop = M.stop,
    restart = M.restart,
    repeat_last = M.repeat_last,
    continue = actions.continue,
    step_over = actions.step_over,
    step_in = actions.step_in,
    step_out = actions.step_out,
    pause = actions.pause,
    toggle_breakpoint = actions.toggle_breakpoint,
    print_at_cursor = actions.print_at_cursor,
    variables = actions.variables,
    evaluate = actions.evaluate,
    toggle_ui = actions.toggle_ui,
    repl = actions.repl,
  })
  configured = true
  return M, nil
end

function M.start(callback)
  callback = callback or function() end
  local dap = require("dap")
  if refuse_active_session(dap, "starting another session") then
    callback(nil, { message = "a DAP session is already active", code = "operation_in_flight" })
    return
  end
  local existing_operation = operations.current("dap")
  if dap_starting or existing_operation then
    local operation_err = {
      message = "dap is already in progress",
      code = "operation_in_flight",
      operation = "dap",
    }
    notify("warn", operation_err.message)
    callback(nil, operation_err)
    return
  end
  dap_starting = true
  dap_start_generation = dap_start_generation + 1
  local generation = dap_start_generation
  local request = {
    callback = callback,
    completed = false,
    generation = generation,
  }
  pending_start = request

  local startup_timeout = tonumber(setup_options.initialize_timeout_sec) or 30
  if startup_timeout <= 0 then
    startup_timeout = 30
  end
  request.timer = vim.uv.new_timer()
  request.timer:start(startup_timeout * 1000, 0, function()
    vim.schedule(function()
      if pending_start ~= request or request.completed then
        return
      end
      finish_pending_start(request, nil, {
        message = "timed out while preparing Xcode lldb-dap session",
        code = "dap_start_timeout",
        timeout = true,
      })
    end)
  end)

  local xcode = require("xcode")
  notify("info", "Preparing Xcode lldb-dap session...")

  local function is_current()
    return pending_start == request
      and request.completed ~= true
      and dap_starting
      and generation == dap_start_generation
  end

  local function prepare()
    target.active_destination(function(selected, err)
      if not is_current() then
        return
      end
      if err then
        notify("error", err.message or err)
        finish_pending_start(request, nil, err)
        return
      end
      local operation, operation_err = operations.begin("dap", state.context_snapshot())
      if operation_err then
        notify("warn", operation_err.message)
        finish_pending_start(request, nil, operation_err)
        return
      end
      release_pending_start(request)
      local was_running = (require("xcode.state").get().run or {}).running == true
      operations.update("dap", operation, { phase = was_running and "stopping" or "launching" })
      start_target(xcode, dap, selected, was_running, operation, callback)
    end)
  end

  require("xcode.project.workspace").require_selected(function(_, err)
    if not is_current() then
      return
    end
    if err then
      finish_pending_start(request, nil, err)
      return
    end
    prepare()
  end)
end

local function stop_xcode(xcode, callback)
  xcode.stop(function(result, err)
    if err then
      notify("error", "Xcode stop failed: " .. tostring(err.message or err))
    else
      notify("info", "Xcode lldb-dap session stopped")
    end
    if callback then
      callback(result, err)
    end
  end)
end

function M.stop(callback)
  callback = callback or function() end
  local dap = require("dap")
  local xcode = require("xcode")
  if dap_starting then
    cancel_pending_start()
    notify("info", "Cancelling pending Xcode lldb-dap startup...")
    callback(nil, cancelled_start_error())
    return
  end
  local pending_operation = operations.current("dap")
  if pending_operation then
    local err = {
      message = "dap is already in progress",
      code = "operation_in_flight",
      operation = "dap",
    }
    notify("warn", err.message)
    callback(nil, err)
    return
  end
  local session = session_scope.current(dap)
  if not session then
    if dap.session() then
      notify("warn", "no active Xcode lldb-dap session; refusing to stop another DAP session")
      callback(nil, { message = "no active Xcode lldb-dap session", code = "no_dap_session" })
      return
    end
    stop_xcode(xcode, callback)
    return
  end

  notify("info", "Stopping lldb-dap...")
  local operation, operation_err = operations.begin("dap", state.context_snapshot(), { phase = "stopping" })
  if operation_err then
    notify("warn", operation_err.message)
    callback(nil, operation_err)
    return
  end
  local done = false
  local function finish()
    if done then
      return
    end
    done = true
    stop_xcode(xcode, function(result, stop_err)
      operations.finish("dap", operation, {
        phase = stop_err and (stop_err.timeout and "timed out" or "failed") or "completed",
        error = stop_err and tostring(stop_err.message or stop_err) or nil,
      })
      callback(result, stop_err)
    end)
  end

  local ok, err = pcall(dap.terminate, { on_done = finish })
  if not ok then
    notify("warn", "lldb-dap terminate failed: " .. tostring(err))
    finish()
  end
end

function M.restart(callback)
  callback = callback or function() end
  M.stop(function(_, stop_err)
    if stop_err then
      callback(nil, stop_err)
      return
    end
    M.start(callback)
  end)
end

M.rerun = M.restart

function M.repeat_last(callback)
  callback = callback or function() end
  local last = state.get().last_dap
  if not last then
    return M.start(callback)
  end
  if last.context and not state.matches_workspace_context(last.context) then
    callback(nil, state.stale_error("Xcode repeated DAP session"))
    return
  end
  return M.restart(callback)
end

return M
