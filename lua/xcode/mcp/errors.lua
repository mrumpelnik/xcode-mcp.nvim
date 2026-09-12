local util = require("xcode.util")

local M = {}

local dispatch_fields = {
  "timeout",
  "disconnected",
  "operation_may_still_be_running",
  "dispatched",
  "dispatch_state",
  "write_started",
  "pre_dispatch",
}

local function copy_fields(target, source)
  if type(source) ~= "table" then
    return
  end
  for _, key in ipairs(dispatch_fields) do
    if source[key] ~= nil then
      target[key] = source[key]
    end
  end
end

function M.message(err, fallback)
  return util.error_message(err, fallback or "unknown MCP error")
end

function M.make(message, tool, raw, details)
  local result = {
    message = message,
    tool = tool,
    raw = raw,
  }
  copy_fields(result, raw)
  copy_fields(result, details)

  local pre_dispatch = result.pre_dispatch == true
    or result.dispatched == false
    or result.dispatch_state == "not_started"
    or result.dispatch_state == "starting"
  if pre_dispatch then
    result.pre_dispatch = true
  end

  local lowered = tostring(message or ""):lower()
  if not pre_dispatch and (lowered:find("timed out", 1, true) or lowered:find("timeout", 1, true)) then
    result.timeout = true
    result.operation_may_still_be_running = true
  end
  if
    lowered:find("connection lost", 1, true)
    or lowered:find("connection closed", 1, true)
    or lowered:find("disconnected", 1, true)
    or lowered:find("connection unavailable", 1, true)
    or lowered:find("not connected", 1, true)
    or lowered:find("mcpbridge exited", 1, true)
    or lowered:find("mcpbridge is not running", 1, true)
    or lowered:find("could not start mcpbridge", 1, true)
    or lowered:find("could not write to mcpbridge", 1, true)
  then
    result.disconnected = true
    if not pre_dispatch then
      result.operation_may_still_be_running = true
    end
  end
  if pre_dispatch then
    result.operation_may_still_be_running = false
  end
  return result
end

function M.mark_not_dispatched(err)
  local result = type(err) == "table" and vim.deepcopy(err) or M.make(tostring(err))
  result.dispatched = false
  result.dispatch_state = "not_started"
  result.write_started = false
  result.pre_dispatch = true
  result.operation_may_still_be_running = false
  return result
end

function M.with_dispatch(err, request)
  if err == nil then
    return nil
  end
  local result = type(err) == "table" and vim.deepcopy(err) or {
    message = M.message(err),
    raw = err,
  }
  request = request or {}
  result.dispatched = result.dispatched == nil and request.dispatched or result.dispatched
  result.dispatch_state = result.dispatch_state == nil and request.dispatch_state or result.dispatch_state
  result.write_started = result.write_started == nil and request.write_started or result.write_started
  if result.pre_dispatch == true or result.dispatched == false then
    result.pre_dispatch = true
    result.operation_may_still_be_running = false
  end
  return result
end

function M.may_still_be_running(err)
  return type(err) == "table"
    and err.pre_dispatch ~= true
    and err.dispatched ~= false
    and err.dispatch_state ~= "not_started"
    and err.dispatch_state ~= "starting"
    and (err.timeout == true or err.disconnected == true or err.operation_may_still_be_running == true)
end

return M
