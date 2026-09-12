local adapter = require("xcode.dap.adapter")
local session_scope = require("xcode.dap.session")

local M = {}

local meaningful_stop_reasons = {
  breakpoint = true,
  exception = true,
  step = true,
  ["goto"] = true,
  ["function breakpoint"] = true,
  ["data breakpoint"] = true,
  ["instruction breakpoint"] = true,
  ["user request"] = true,
}

local function clear_attach_timer(session)
  local timer = session and session.xcode_dap_attach_timer
  if not timer then
    return
  end
  timer:stop()
  timer:close()
  session.xcode_dap_attach_timer = nil
end

local function clear_stop_timer(session)
  local timer = session and session.xcode_dap_stop_timer
  if not timer then
    return
  end
  pcall(function()
    timer:stop()
    timer:close()
  end)
  session.xcode_dap_stop_timer = nil
end

local function disconnect_session(session)
  if not session or session.closed then
    return
  end
  local ok = pcall(function()
    session:disconnect({ terminateDebuggee = true })
  end)
  if not ok and not session.closed then
    pcall(session.close, session)
  end
end

local function mark_initial_attach(session)
  if not session or not session.config then
    return
  end
  if session.config.type ~= adapter.name or session.config.request ~= "attach" then
    return
  end
  if session.xcode_dap_initial_attach_stop == nil then
    session.xcode_dap_initial_attach_stop = session.config.stopOnEntry ~= true
  end
end

local function attach_stop_details(stopped)
  return table
    .concat({
      tostring(stopped.description or ""),
      tostring(stopped.text or ""),
    }, " ")
    :lower()
end

local function is_transient_initial_stop(stopped)
  local hit_breakpoint = type(stopped.hitBreakpointIds) == "table" and #stopped.hitBreakpointIds > 0
  local details = attach_stop_details(stopped)
  local attach_signal = stopped.reason == "exception"
    and (details:find("sigstop", 1, true) ~= nil or details:find("signal", 1, true) ~= nil)

  if
    meaningful_stop_reasons[stopped.reason]
    and (stopped.reason ~= "breakpoint" or hit_breakpoint)
    and not attach_signal
  then
    return false
  end
  return true
end

local function configure_initial_stop_listener(dap)
  dap.listeners.before.initialize.xcode_dap_initial_attach = function(session, err)
    if not err then
      mark_initial_attach(session)
    end
  end
  dap.listeners.before.attach.xcode_dap_initial_attach = function(session, err)
    if not err then
      mark_initial_attach(session)
    end
  end
  dap.listeners.before.event_stopped.xcode_dap_initial_attach = function(session, stopped)
    if not session_scope.is_xcode(session) or not session.xcode_dap_initial_attach_stop then
      return
    end
    session.xcode_dap_initial_attach_stop = false
    if stopped and is_transient_initial_stop(stopped) then
      -- Device attach can report a transient stop at the current run-loop
      -- instruction even with stopOnEntry=false. Keep it out of dap-asm.
      stopped.preserveFocusHint = true
      stopped.xcode_dap_initial_attach = true
    end
  end
end

local function configure_attach_timeout(dap, options, notify)
  dap.listeners.after.initialize.xcode_dap_attach_timeout = function(session, err)
    if err or not session_scope.is_xcode(session) or session.config.request ~= "attach" then
      return
    end

    clear_attach_timer(session)
    local timer = vim.uv.new_timer()
    session.xcode_dap_attach_timer = timer
    timer:start((tonumber(options.attach_timeout_sec) or 30) * 1000, 0, function()
      vim.schedule(function()
        if session.xcode_dap_attach_timer ~= timer then
          return
        end
        clear_attach_timer(session)
        if session.closed then
          return
        end
        notify("error", "lldb-dap attach timed out; confirm that the selected destination is available and unlocked")
        disconnect_session(session)
      end)
    end)
  end

  dap.listeners.after.attach.xcode_dap_attached = function(session, err)
    if not session_scope.is_xcode(session) then
      return
    end
    clear_attach_timer(session)
    if err then
      notify("error", "lldb-dap attach failed: " .. tostring(err.message or err))
    else
      notify("info", "lldb-dap attached")
    end
  end

  dap.listeners.after.event_terminated.xcode_dap_attach_timeout = clear_attach_timer
  dap.listeners.after.event_exited.xcode_dap_attach_timeout = clear_attach_timer
  dap.listeners.after.disconnect = dap.listeners.after.disconnect or {}
  dap.listeners.after.disconnect.xcode_dap_attach_timeout = clear_attach_timer
end

local function configure_exception_info(dap, options)
  dap.listeners.before.event_stopped.xcode_dap_exception_info = function(session, stopped)
    if options.request_exception_info == true then
      return
    end
    if not session_scope.is_xcode(session) then
      return
    end
    if stopped and stopped.reason == "exception" then
      -- Xcode's device exception stops can return an empty exceptionInfo
      -- error. Stack frames and scopes remain available without this request.
      session.capabilities = session.capabilities or {}
      session.capabilities.supportsExceptionInfoRequest = false
    end
  end
end

local function report_stop(notify, session, attempt, max_attempts)
  if not session_scope.is_xcode(session) or session.closed then
    clear_stop_timer(session)
    return
  end
  local frame = session and session.current_frame
  local source = frame and frame.source
  if not frame or not source or not source.path then
    if attempt < max_attempts then
      clear_stop_timer(session)
      local timer = vim.uv.new_timer()
      timer:start(25, 0, function()
        vim.schedule(function()
          if session.xcode_dap_stop_timer ~= timer then
            return
          end
          session.xcode_dap_stop_timer = nil
          pcall(function()
            timer:stop()
            timer:close()
          end)
          report_stop(notify, session, attempt + 1, max_attempts)
        end)
      end)
      session.xcode_dap_stop_timer = timer
    end
    return
  end

  clear_stop_timer(session)
  local file = vim.fn.fnamemodify(source.path, ":~:.")
  notify("info", string.format("Stopped at %s:%d", file, frame.line or 0))
end

local function configure_stop_notifications(dap, options, notify)
  local timeout = tonumber(options.stop_frame_timeout_sec) or 5
  local max_attempts = math.max(1, math.ceil(timeout / 0.025))
  dap.listeners.after.event_stopped.xcode_dap_notification = function(session, stopped)
    if not session_scope.is_xcode(session) then
      return
    end
    clear_stop_timer(session)
    if stopped and stopped.xcode_dap_initial_attach then
      notify("info", "lldb-dap attached; waiting for a breakpoint")
      return
    end
    report_stop(notify, session, 0, max_attempts)
  end
  dap.listeners.after.event_terminated.xcode_dap_notification = clear_stop_timer
  dap.listeners.after.event_exited.xcode_dap_notification = clear_stop_timer
  dap.listeners.after.disconnect.xcode_dap_notification = clear_stop_timer
end

function M.setup(dap, options, notify)
  options = options or {}
  configure_initial_stop_listener(dap)
  configure_attach_timeout(dap, options, notify)
  configure_exception_info(dap, options)
  configure_stop_notifications(dap, options, notify)
end

return M
