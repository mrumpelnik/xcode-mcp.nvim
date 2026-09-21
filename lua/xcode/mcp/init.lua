local state = require("xcode.state")
local util = require("xcode.util")
local config = require("xcode.config")
local notify = require("xcode.ui.notify")
local errors = require("xcode.mcp.errors")

local M = {}

local transport
local capabilities
local capabilities_discovered = false
local discovered_tools
local last_error
local last_transport_error
local transport_generation = 0
local active_requests = {}
local next_progress_id = 0
local disconnecting_transport

local function schedule(callback, ...)
  if not callback then
    return
  end
  local values = { n = select("#", ...), ... }
  vim.schedule(function()
    callback(unpack(values, 1, values.n))
  end)
end

local function emit_configured_progress(progress)
  local configured_progress = config.get().ui and config.get().ui.progress
  if type(configured_progress) == "function" then
    schedule(configured_progress, vim.deepcopy(progress))
  end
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

local error_message = function(err)
  return errors.message(err, "unknown MCP error")
end

local function terminal_progress(request, status, err)
  local message
  if err then
    message = error_message(err)
  elseif status == "success" then
    message = request.tool .. " completed"
  else
    message = request.tool .. " " .. status
  end
  return {
    id = request.progress_id,
    tool = request.tool,
    status = status,
    phase = status,
    terminal = true,
    done = true,
    message = message,
  }
end

local function remember_error(err, transport_error)
  last_error = err
  if transport_error == true or (transport_error == nil and type(err) == "table" and err.disconnected == true) then
    last_transport_error = err
  end
end

local make_error = errors.make

local function approval_denied(value)
  local message = error_message(value):lower()
  return message:find("isn't approved to use xcode", 1, true) ~= nil
    or message:find("is not approved to use xcode", 1, true) ~= nil
end

local function approval_pending(result, err, tool)
  local value = err
  if value == nil and type(result) == "table" and (result.error ~= nil or result.isError) then
    value = result
  end
  local message = error_message(value):lower()
  local request_recorded = message:find("request has been recorded", 1, true) ~= nil
    and (message:find("approved", 1, true) ~= nil or message:find("approval", 1, true) ~= nil)
  return request_recorded or (tool == "XcodeOpenWorkspace" and approval_denied(value))
end

local function approval_options()
  local options = config.get().mcp_approval or {}
  return {
    timeout_sec = math.max(0, tonumber(options.timeout_sec) or 120),
    retry_interval_sec = math.max(0.05, tonumber(options.retry_interval_sec) or 1),
  }
end

local function decode_text_content(result)
  if type(result) ~= "table" or type(result.content) ~= "table" then
    return result
  end

  local text = {}
  for _, block in ipairs(result.content) do
    if type(block) == "table" and block.type == "text" and block.text then
      table.insert(text, block.text)
    end
  end
  if #text == 0 then
    return result
  end

  local joined = table.concat(text, "\n")
  local ok, decoded = pcall(vim.json.decode, joined)
  if ok then
    return decoded
  end
  return { text = joined, content = result.content }
end

function M.normalize(result, err, tool)
  if err ~= nil then
    return nil, make_error(error_message(err), tool, err)
  end
  if type(result) == "table" and result.isError then
    return nil, make_error(error_message(result), tool, result)
  end
  if
    type(result) == "table"
    and type(result.result) == "table"
    and (result.result.content or result.result.structuredContent or result.result.isError)
  then
    return M.normalize(result.result, nil, tool)
  end
  if type(result) == "table" and result.error ~= nil and result.structuredContent == nil then
    return nil, make_error(error_message(result.error), tool, result)
  end
  if type(result) == "table" and result.structuredContent ~= nil then
    return result.structuredContent
  end
  return decode_text_content(result)
end

local function capability_map(value)
  if type(value) ~= "table" then
    return nil
  end
  if type(value.tools) == "table" then
    value = value.tools
  end

  local map = {}
  for key, item in pairs(value) do
    if type(key) == "string" and type(item) == "boolean" then
      map[key] = item
    elseif type(item) == "string" then
      map[item] = true
    elseif type(item) == "table" and type(item.name) == "string" then
      map[item.name] = true
    end
  end
  return map
end

local function tool_names(value)
  if type(value) ~= "table" then
    return nil
  end
  if type(value.tools) == "table" then
    value = value.tools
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
        add(item)
      elseif type(item) == "table" then
        add(item.name or item.toolName)
      end
    end
  else
    for key, item in pairs(value) do
      if type(item) == "string" then
        add(item)
      elseif type(item) == "table" then
        add(item.name or item.toolName or (type(key) == "string" and key or nil))
      elseif type(key) == "string" and item ~= false then
        add(key)
      end
    end
  end
  table.sort(names)
  return names
end

local function transport_method(value, names)
  if type(value) == "function" then
    return value
  end
  if type(value) ~= "table" then
    return nil
  end
  for _, name in ipairs(names) do
    if type(value[name]) == "function" then
      return value[name]
    end
  end
  return nil
end

local function method(names)
  return transport_method(transport, names)
end

local function disconnect_transport(value)
  if type(value) ~= "table" then
    return
  end
  local disconnect = transport_method(value, { "disconnect", "stop", "close" })
  if disconnect then
    pcall(disconnect, function() end)
  end
end

local function cancel_active_requests(message, terminal_status)
  local requests = {}
  for _, request in pairs(active_requests) do
    table.insert(requests, request)
  end
  for _, request in ipairs(requests) do
    request.cancel(message, terminal_status)
  end
end

local function handle_transport_loss(value, err)
  if transport ~= value then
    return
  end
  local intentional = disconnecting_transport == value
  disconnecting_transport = nil
  transport_generation = transport_generation + 1
  cancel_active_requests("MCP connection lost", "disconnected")
  capabilities = nil
  capabilities_discovered = false
  discovered_tools = nil
  local loss_error = intentional and nil
    or (err and make_error(error_message(err), "connection", err) or make_error("MCP connection lost", "connection"))
  last_error = loss_error
  last_transport_error = loss_error
  state.reset()
  state.set_capabilities(nil)
  if err then
    notify.debug("MCP connection lost: " .. error_message(err))
  end
end

local function bind_transport_loss_handler(value)
  if type(value) ~= "table" then
    return
  end
  local set_handler = transport_method(value, { "set_disconnect_handler" })
  if not set_handler then
    return
  end
  pcall(set_handler, function(err)
    handle_transport_loss(value, err)
  end)
end

local function has_capabilities(value)
  return type(value) == "table" and next(value) ~= nil
end

function M.set_transport(value)
  disconnecting_transport = nil
  if transport ~= value then
    transport_generation = transport_generation + 1
    cancel_active_requests("MCP transport changed", "cancelled")
    disconnect_transport(transport)
    transport = value
    state.reset()
  else
    state.set_run({ running = false })
  end

  local declared_capabilities = capability_map(type(value) == "table" and value.capabilities or nil) or {}
  local declared_tools = type(value) == "table" and tool_names(value.tools) or nil
  local tool_capabilities = capability_map(type(value) == "table" and value.tools or nil) or {}
  for name, supported in pairs(tool_capabilities) do
    if declared_capabilities[name] == nil then
      declared_capabilities[name] = supported
    end
  end
  capabilities = next(declared_capabilities) and declared_capabilities or nil
  discovered_tools = declared_tools
  capabilities_discovered = (discovered_tools ~= nil) or (type(capabilities) == "table" and next(capabilities) ~= nil)
  last_error = nil
  last_transport_error = nil
  state.set_capabilities(capabilities)
  bind_transport_loss_handler(value)
end

function M.get_transport()
  return transport
end

function M.connect(callback)
  callback = callback or function() end
  local connect = method({ "connect", "start", "open" })
  if not connect then
    local err = make_error("MCP client does not expose connect", "connect")
    remember_error(err, true)
    schedule(callback, nil, err)
    return nil
  end

  local request_transport = transport
  local request_generation = transport_generation
  local function transport_is_current()
    return transport == request_transport and transport_generation == request_generation
  end

  local done = false
  local function finish(result, err)
    if done then
      return
    end
    done = true
    if not transport_is_current() then
      schedule(callback, nil, make_error("MCP transport changed while connecting", "connect"))
      return
    end
    if err then
      remember_error(err, true)
      schedule(callback, nil, err)
      return
    end

    -- In headless Xcode, XcodeListWorkspaces is refused until a workspace has
    -- been opened. Keep connection setup independent from that workspace
    -- permission handshake; XcodeOpenWorkspace is the call that can request
    -- approval for a known project path.
    local list_tools = transport_method(request_transport, { "list_tools", "tools_list", "list" })
    if not list_tools or has_capabilities(capabilities) then
      schedule(callback, result, nil)
      return
    end

    M.refresh_capabilities(function(_, capabilities_err)
      -- A live transport is useful even when tools/list is temporarily
      -- unavailable (for example before a headless workspace is open).
      -- Keep the discovery error visible in status without making connect
      -- look like it failed.
      if capabilities_err then
        remember_error(capabilities_err)
      end
      schedule(callback, result, nil)
    end)
  end

  local ok, returned = pcall(connect, function(result, err)
    if err then
      finish(nil, err)
      return
    end
    finish(result, nil)
  end)
  if not ok then
    local err = make_error(error_message(returned), "connect", returned)
    remember_error(err, true)
    schedule(callback, nil, err)
    return nil
  end
  return returned
end

function M.disconnect(callback)
  disconnecting_transport = transport
  transport_generation = transport_generation + 1
  cancel_active_requests("MCP connection disconnected", "disconnected")
  state.reset()
  capabilities = nil
  capabilities_discovered = false
  discovered_tools = nil
  last_error = nil
  last_transport_error = nil
  state.set_capabilities(nil)
  local disconnect = method({ "disconnect", "stop", "close" })
  if not disconnect then
    disconnecting_transport = nil
    local err = make_error("MCP client does not expose disconnect", "disconnect")
    remember_error(err, true)
    schedule(callback, nil, err)
    return nil
  end

  local ok, returned = pcall(disconnect, callback or function() end)
  if not ok then
    disconnecting_transport = nil
    local err = make_error(error_message(returned), "disconnect", returned)
    remember_error(err, true)
    schedule(callback, nil, err)
    return nil
  end
  return returned
end

function M.is_connected()
  local connected = method({ "is_connected", "connected" })
  if not connected then
    return nil
  end
  local ok, result = pcall(connected)
  return ok and result or false
end

function M.supports(tool)
  if not capabilities or not capabilities_discovered then
    return nil
  end
  if capabilities[tool] == nil then
    return nil
  end
  return capabilities[tool] == true
end

function M.capability_status(tool)
  if not capabilities_discovered then
    return "unknown"
  end
  return capabilities and capabilities[tool] == true and "supported" or "unsupported"
end

M.capability_state = M.capability_status

function M.capabilities_discovered()
  return capabilities_discovered
end

function M.refresh_capabilities(callback)
  if not transport then
    local err = make_error("MCP connection unavailable", "tools/list")
    remember_error(err, true)
    schedule(callback, nil, err)
    return
  end

  local request_transport = transport
  local request_generation = transport_generation
  local function transport_is_current()
    return transport == request_transport and transport_generation == request_generation
  end

  local declared = capability_map(type(request_transport) == "table" and request_transport.capabilities or nil) or {}
  local declared_tools = type(request_transport) == "table" and tool_names(request_transport.tools) or nil
  local tool_capabilities = capability_map(type(request_transport) == "table" and request_transport.tools or nil) or {}
  for name, supported in pairs(tool_capabilities) do
    if declared[name] == nil then
      declared[name] = supported
    end
  end
  if has_capabilities(declared) or declared_tools ~= nil then
    if not transport_is_current() then
      schedule(callback, nil, make_error("MCP transport changed while listing capabilities", "tools/list"))
      return
    end
    capabilities = declared
    capabilities_discovered = true
    discovered_tools = declared_tools
    state.set_capabilities(capabilities)
    schedule(callback, capabilities, nil)
    return
  end

  local list = method({ "list_tools", "tools_list", "list" })
  if not list then
    local err = make_error("MCP client does not expose tools/list", "tools/list")
    remember_error(err, true)
    schedule(callback, nil, err)
    return
  end

  local done = false
  local function finish(result, err)
    if done then
      return
    end
    done = true
    if not transport_is_current() then
      schedule(callback, nil, make_error("MCP transport changed while listing capabilities", "tools/list"))
      return
    end
    local normalized, normalize_err = M.normalize(result, err, "tools/list")
    if normalize_err then
      remember_error(normalize_err)
      schedule(callback, nil, normalize_err)
      return
    end
    capabilities = capability_map(normalized) or {}
    capabilities_discovered = true
    discovered_tools = tool_names(normalized)
    state.set_capabilities(capabilities)
    last_error = nil
    last_transport_error = nil
    schedule(callback, capabilities, nil)
  end

  local ok, returned = pcall(list, finish)
  if not ok then
    finish(nil, returned)
  elseif returned ~= nil then
    finish(returned, nil)
  end
end

function M.call(tool, args, callback, options)
  callback = callback or function() end
  next_progress_id = next_progress_id + 1
  local progress_id = next_progress_id
  local request = {
    progress_id = progress_id,
    tool = tool,
  }
  local call = method({ "call", "call_tool", "invoke" })
  if not call then
    local err = make_error("MCP connection unavailable", tool, nil, {
      dispatched = false,
      dispatch_state = "not_started",
      pre_dispatch = true,
    })
    remember_error(err, true)
    emit_configured_progress(terminal_progress(request, "failure", err))
    schedule(callback, nil, err)
    return nil
  end
  if capabilities and capabilities[tool] == false then
    local err = make_error(tool .. " is not available in this Xcode version", tool, nil, {
      dispatched = false,
      dispatch_state = "not_started",
      pre_dispatch = true,
    })
    remember_error(err, false)
    emit_configured_progress(terminal_progress(request, "failure", err))
    schedule(callback, nil, err)
    return nil
  end

  local request_transport = transport
  local request_generation = transport_generation
  local approval = approval_options()
  local approval_started
  local approval_waiting = false
  local done = false
  local immediate_return
  local has_dispatch_provenance = type(request_transport) == "table" and request_transport.dispatch_provenance == true
  request.dispatched = has_dispatch_provenance and false or nil
  request.dispatch_state = has_dispatch_provenance and "starting" or "unknown"
  request.write_started = false

  local function update_dispatch(info)
    if type(info) ~= "table" then
      return false
    end
    local changed = false
    if info.dispatched == nil and info.dispatch_state ~= nil then
      if info.dispatch_state == "sent" or info.dispatch_state == "partial" then
        request.dispatched = true
      elseif info.dispatch_state == "not_started" or info.dispatch_state == "starting" then
        request.dispatched = false
      end
    end
    for _, key in ipairs({ "dispatched", "dispatch_state", "write_started" }) do
      if info[key] ~= nil then
        request[key] = info[key]
        changed = true
      end
    end
    return changed
  end

  local function finish(result, err, terminal_status)
    if done then
      return
    end
    done = true
    active_requests[request] = nil
    state.clear_mcp_progress(request.progress_id)
    close_timer(request.retry_timer)
    request.retry_timer = nil
    close_timer(request.approval_timer)
    request.approval_timer = nil
    local normalized, normalize_err = M.normalize(result, errors.with_dispatch(err, request), tool)
    if not terminal_status then
      terminal_status = normalize_err and (normalize_err.disconnected and "disconnected" or "failure") or "success"
    end
    emit_configured_progress(terminal_progress(request, terminal_status, normalize_err))
    schedule(callback, normalized, normalize_err)
    if normalize_err then
      remember_error(normalize_err)
    else
      last_error = nil
      last_transport_error = nil
    end
  end

  request.cancel = function(message, terminal_status)
    finish(
      nil,
      make_error(message, tool, nil, {
        dispatched = request.dispatched,
        dispatch_state = request.dispatch_state,
        write_started = request.write_started,
      }),
      terminal_status or "cancelled"
    )
  end
  active_requests[request] = request
  if type(options) == "table" and type(options.on_start) == "function" then
    options.on_start(request.cancel)
  end

  local function retry_later(attempt)
    close_timer(request.retry_timer)
    local delay = approval.retry_interval_sec
    if approval_started and approval.timeout_sec > 0 then
      local elapsed = (vim.uv.hrtime() - approval_started) / 1000000000
      local remaining = approval.timeout_sec - elapsed
      if remaining <= 0 then
        attempt()
        return
      end
      delay = math.min(delay, remaining)
    end
    local timer = vim.uv.new_timer()
    request.retry_timer = timer
    timer:start(math.max(1, delay * 1000), 0, function()
      vim.schedule(function()
        if request.retry_timer ~= timer then
          close_timer(timer)
          return
        end
        request.retry_timer = nil
        close_timer(timer)
        attempt()
      end)
    end)
  end

  local function attempt()
    if done then
      return
    end
    if transport ~= request_transport or transport_generation ~= request_generation then
      finish(
        nil,
        make_error("MCP transport changed while waiting for Xcode approval", tool, nil, {
          dispatched = request.dispatched,
          dispatch_state = request.dispatch_state,
          write_started = request.write_started,
        })
      )
      return
    end
    if approval_started and approval.timeout_sec > 0 then
      local elapsed = (vim.uv.hrtime() - approval_started) / 1000000000
      if elapsed >= approval.timeout_sec then
        finish(
          nil,
          make_error(
            "Xcode MCP permission was not approved before the timeout; approve the request in Xcode and retry",
            tool
          )
        )
        return
      end
    end

    if request.dispatched ~= true and request.dispatch_state ~= "unknown" then
      request.dispatched = false
      request.dispatch_state = "starting"
      request.write_started = false
    end
    if not has_dispatch_provenance and M.is_connected() == false then
      request.dispatched = false
      request.dispatch_state = "not_started"
      request.write_started = false
    end
    local transport_options = {
      on_dispatch = function(info)
        update_dispatch(info)
      end,
      on_progress = function(progress)
        if done then
          return
        end
        local values = type(progress) == "table" and vim.deepcopy(progress) or {}
        values.id = request.progress_id
        values.tool = request.tool
        state.set_mcp_progress(values)
        emit_configured_progress(values)
        if type(options) == "table" and type(options.on_progress) == "function" then
          schedule(options.on_progress, vim.deepcopy(values))
        end
      end,
    }
    local ok, returned = pcall(call, tool, args or {}, function(result, err, dispatch)
      if done then
        return
      end
      local had_dispatch = update_dispatch(dispatch)
      if type(err) == "table" then
        had_dispatch = update_dispatch(err) or had_dispatch
      end
      if not had_dispatch and not err and request.dispatched ~= true then
        request.dispatched = true
        request.dispatch_state = "sent"
      end
      if not approval_pending(result, err, tool) then
        local has_error = err ~= nil or (type(result) == "table" and (result.error ~= nil or result.isError))
        if approval_waiting and not has_error then
          notify.info("Xcode MCP permission approved")
        end
        finish(result, err)
        return
      end

      approval_started = approval_started or vim.uv.hrtime()
      if approval.timeout_sec > 0 and not request.approval_timer then
        local timer = vim.uv.new_timer()
        request.approval_timer = timer
        timer:start(approval.timeout_sec * 1000, 0, function()
          vim.schedule(function()
            if request.approval_timer ~= timer then
              close_timer(timer)
              return
            end
            request.approval_timer = nil
            close_timer(timer)
            finish(
              nil,
              make_error(
                "Xcode MCP permission was not approved before the timeout; approve the request in Xcode and retry",
                tool,
                result or err
              )
            )
          end)
        end)
      end
      local elapsed = (vim.uv.hrtime() - approval_started) / 1000000000
      if approval.timeout_sec <= 0 or elapsed >= approval.timeout_sec then
        finish(
          nil,
          make_error(
            "Xcode MCP permission was not approved before the timeout; approve the request in Xcode and retry",
            tool,
            err or result
          )
        )
        return
      end

      if not approval_waiting then
        approval_waiting = true
        notify.info("Waiting for Xcode MCP permission…")
      end
      retry_later(attempt)
    end, transport_options)
    immediate_return = returned
    if not ok then
      finish(
        nil,
        make_error(error_message(returned), tool, returned, {
          dispatched = request.dispatched,
          dispatch_state = request.dispatch_state,
          write_started = request.write_started,
        })
      )
    elseif returned ~= nil then
      finish(returned, nil)
    end
  end
  attempt()
  return immediate_return
end

function M.error_message(err)
  return error_message(err)
end

function M.is_approval_denied(err)
  return approval_denied(err)
end

M.may_still_be_running = errors.may_still_be_running
M.request_may_still_be_running = errors.may_still_be_running

function M.capabilities()
  return vim.deepcopy(capabilities)
end

function M.tools()
  if discovered_tools then
    return vim.deepcopy(discovered_tools)
  end
  local names = {}
  for name in pairs(capabilities or {}) do
    table.insert(names, name)
  end
  table.sort(names)
  return names
end

function M.status()
  local value = type(transport) == "table" and transport or {}
  return {
    connected = M.is_connected(),
    capabilities = vim.deepcopy(capabilities),
    capabilities_discovered = capabilities_discovered,
    tools = M.tools(),
    last_error = vim.deepcopy(last_error),
    transport_error = vim.deepcopy(last_transport_error),
    transport = {
      command = value.command,
      protocol_version = value.protocol_version,
      server_info = vim.deepcopy(value.server_info),
    },
  }
end

return M
