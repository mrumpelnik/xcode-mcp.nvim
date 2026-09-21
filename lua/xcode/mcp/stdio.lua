local M = {}
local config = require("xcode.config")
local util = require("xcode.util")
local errors = require("xcode.mcp.errors")

local Transport = {}
Transport.__index = Transport

local function make_error(message, raw, details)
  return errors.make(message, nil, raw, details)
end

local function mark_not_dispatched(err)
  return errors.mark_not_dispatched(err)
end

local function close_timer(timer)
  if not timer then
    return
  end
  timer:stop()
  timer:close()
end

local function resolve_developer_dir(transport)
  if type(transport) == "table" then
    if transport.developer_dir ~= nil then
      return transport.developer_dir
    end
    if type(transport.env) == "table" and transport.env.DEVELOPER_DIR ~= nil then
      return transport.env.DEVELOPER_DIR
    end
  end
  return config.get().developer_dir
end

local long_running_tools = {
  BuildProject = true,
  RenderPreview = true,
  RunAllTests = true,
  RunProject = true,
  RunSomeTests = true,
}

local function request_timeout(self, method, params)
  local regular_timeout = tonumber(self.request_timeout_sec)
  if method == "tools/call" and type(params) == "table" and long_running_tools[params.name] then
    local long_running_timeout = tonumber(self.long_running_request_timeout_sec)
    if long_running_timeout and long_running_timeout > 0 then
      return long_running_timeout
    end
  end
  return regular_timeout
end

function Transport:_log(message)
  if self.debug then
    vim.schedule(function()
      vim.notify("Xcode MCP: " .. message, vim.log.levels.DEBUG)
    end)
  end
end

function Transport:_trace(direction, message)
  if not self.trace then
    return
  end
  local ok, encoded = pcall(vim.json.encode, { direction = direction, message = message })
  if not ok then
    self:_log("could not encode MCP trace message: " .. tostring(encoded))
    return
  end
  local file, open_error = io.open(self.trace_path, "a")
  if not file then
    self:_log("could not open MCP trace file: " .. tostring(open_error))
    return
  end
  local write_ok, write_error = pcall(function()
    file:write(encoded, "\n")
    file:close()
  end)
  if not write_ok then
    pcall(file.close, file)
    self:_log("could not write MCP trace file: " .. tostring(write_error))
  end
end

function Transport:_fail_waiters(err)
  local waiters = self.ready_waiters
  self.ready_waiters = {}
  for _, callback in ipairs(waiters) do
    callback(nil, err)
  end
end

function Transport:_fail_pending(err)
  local pending = self.pending
  self.pending = {}
  -- Replace the index before invoking callbacks. A callback may start a new
  -- request, and that request must not be removed by this cleanup pass.
  self.pending_progress = {}
  for _, request in pairs(pending) do
    close_timer(request.timer)
    local failure = vim.deepcopy(err)
    if request.dispatched ~= nil then
      failure.dispatched = request.dispatched
    end
    if request.dispatch_state ~= nil then
      failure.dispatch_state = request.dispatch_state
    end
    if request.write_started ~= nil then
      failure.write_started = request.write_started
    end
    if
      failure.dispatched == false
      or failure.dispatch_state == "not_started"
      or failure.dispatch_state == "starting"
    then
      failure.pre_dispatch = true
      failure.operation_may_still_be_running = false
    end
    request.callback(nil, failure)
  end
end

function Transport:_reset_connection()
  self.job_id = nil
  self.initialized = false
  self.initializing = false
  self.protocol_version = nil
  self.server_info = nil
  self.stdout_line_parts = {}
  self.pending_progress = {}
end

function Transport:_on_exit(job_id, code, event)
  if self.job_id ~= job_id then
    return
  end

  local detail = self.stderr_buffer ~= "" and (": " .. vim.trim(self.stderr_buffer)) or ""
  local suffix = event and event ~= "exit" and (" (" .. tostring(event) .. ")") or ""
  local message = "mcpbridge exited with code " .. tostring(code) .. suffix .. detail
  self:_log(message)
  self:_reset_connection()
  local err = make_error(message, nil, { disconnected = true })
  self:_fail_pending(err)
  self:_fail_waiters(err)
  if self.disconnect_handler then
    pcall(self.disconnect_handler, err)
  end
end

function Transport:set_disconnect_handler(callback)
  self.disconnect_handler = type(callback) == "function" and callback or nil
end

function Transport:_on_stderr(data)
  if type(data) ~= "table" then
    return
  end
  local text = table.concat(data, "\n")
  if text ~= "" then
    self.stderr_buffer = self.stderr_buffer .. text
    if #self.stderr_buffer > self.max_stderr_length then
      self.stderr_buffer = self.stderr_buffer:sub(-self.max_stderr_length)
    end
  end
end

function Transport:_on_stdout(data)
  if type(data) ~= "table" or #data == 0 then
    return
  end

  for index, part in ipairs(data) do
    table.insert(self.stdout_line_parts, part)
    if index < #data then
      local line = table.concat(self.stdout_line_parts)
      self.stdout_line_parts = {}
      if line ~= "" then
        self:_on_message(line)
      end
    end
  end
end

function Transport:_on_message(line)
  local ok, message = pcall(vim.json.decode, line)
  if not ok or type(message) ~= "table" then
    self:_log("received invalid JSON-RPC message: " .. line)
    return
  end
  self:_trace("receive", message)

  if message.id ~= nil then
    local callback = self.pending[message.id]
    if not callback then
      self:_log("received a response for an unknown request: " .. tostring(message.id))
      return
    end
    self.pending[message.id] = nil
    if callback.progress_token then
      self.pending_progress[callback.progress_token] = nil
    end
    close_timer(callback.timer)
    if message.error ~= nil then
      callback.callback(nil, make_error(errors.message(message.error, "unknown MCP transport error"), message.error))
    else
      callback.callback(message.result, nil)
    end
    return
  end

  if message.method == "notifications/progress" then
    local params = message.params
    local token = type(params) == "table" and params.progressToken or nil
    local request = token ~= nil and self.pending_progress[token] or nil
    if not request then
      self:_log("received progress for an unknown request")
      return
    end
    if request.on_progress then
      pcall(request.on_progress, params)
    end
    return
  end

  if message.method then
    self:_log("ignoring server notification: " .. tostring(message.method))
  end
end

function Transport:_send(message)
  if not self.job_id then
    return nil,
      make_error("mcpbridge is not running", nil, {
        dispatched = false,
        dispatch_state = "not_started",
        write_started = false,
        pre_dispatch = true,
      })
  end

  local encoded = vim.json.encode(message) .. "\n"
  local offset = 1
  while offset <= #encoded do
    local chunk = encoded:sub(offset)
    local ok, sent = pcall(vim.fn.chansend, self.job_id, chunk)
    if not ok or type(sent) ~= "number" or sent <= 0 then
      if offset == 1 then
        return nil,
          make_error("could not write to mcpbridge", sent, {
            dispatched = false,
            dispatch_state = "not_started",
            write_started = true,
            pre_dispatch = true,
          })
      end
      -- Some bytes reached the channel, but the JSON-RPC frame was not
      -- complete. Do not report this as a retryable pre-dispatch failure:
      -- the server may already have buffered enough of the request to act on
      -- it when the channel recovers.
      return nil,
        make_error("could not write to mcpbridge", sent, {
          dispatched = true,
          dispatch_state = "partial",
          write_started = true,
        })
    end
    if sent > #chunk then
      sent = #chunk
    end
    offset = offset + sent
  end

  self:_trace("send", message)
  return true, nil, {
    dispatched = true,
    dispatch_state = "sent",
    write_started = true,
  }
end

function Transport:_request(method, params, callback, options)
  self.next_id = self.next_id + 1
  local id = self.next_id
  options = options or {}
  local progress_token = "xcode-mcp.nvim:" .. tostring(id)
  local request = {
    callback = callback,
    on_progress = options.on_progress,
    progress_token = progress_token,
  }
  self.pending[id] = request
  self.pending_progress[progress_token] = request
  local request_params = vim.deepcopy(params or {})
  request_params._meta = type(request_params._meta) == "table" and request_params._meta or {}
  request_params._meta.progressToken = progress_token

  local timeout = request_timeout(self, method, params)
  if timeout and timeout > 0 then
    local timer = vim.uv.new_timer()
    request.timer = timer
    timer:start(timeout * 1000, 0, function()
      vim.schedule(function()
        if self.pending[id] ~= request then
          return
        end
        self.pending[id] = nil
        self.pending_progress[progress_token] = nil
        close_timer(timer)
        callback(
          nil,
          make_error("MCP request timed out: " .. method, nil, {
            dispatched = request.dispatched,
            dispatch_state = request.dispatch_state,
            write_started = request.write_started,
          })
        )
      end)
    end)
  end

  local send_ok, ok, err, dispatch = pcall(self._send, self, {
    jsonrpc = "2.0",
    id = id,
    method = method,
    params = request_params,
  })
  if not send_ok then
    local send_error = ok
    ok = nil
    err = make_error("could not write to mcpbridge: " .. tostring(send_error), send_error, {
      dispatched = false,
      dispatch_state = "not_started",
      write_started = false,
      pre_dispatch = true,
    })
  end
  if dispatch then
    request.dispatched = dispatch.dispatched
    request.dispatch_state = dispatch.dispatch_state
    request.write_started = dispatch.write_started
    if type(options) == "table" and type(options.on_dispatch) == "function" then
      pcall(options.on_dispatch, dispatch)
    end
  elseif type(err) == "table" then
    request.dispatched = err.dispatched
    request.dispatch_state = err.dispatch_state
    request.write_started = err.write_started
    if type(options) == "table" and type(options.on_dispatch) == "function" then
      pcall(options.on_dispatch, err)
    end
  end
  if not ok then
    self.pending[id] = nil
    self.pending_progress[progress_token] = nil
    close_timer(request.timer)
    callback(nil, err)
  end
end

function Transport:_notify(method, params)
  local message = {
    jsonrpc = "2.0",
    method = method,
  }
  if params ~= nil then
    message.params = params
  end

  local ok, err = self:_send(message)
  if not ok then
    self:_log(errors.message(err, "unknown MCP transport error"))
  end
end

function Transport:_start()
  if self.job_id then
    return true, nil
  end

  local command = { self.command }
  for _, arg in ipairs(self.args) do
    table.insert(command, arg)
  end

  local env = self.env and vim.deepcopy(self.env) or nil
  local developer_dir = resolve_developer_dir(self)
  if developer_dir then
    env = env or {}
    env.DEVELOPER_DIR = developer_dir
  end

  self.stderr_buffer = ""
  local ok, job_id = pcall(vim.fn.jobstart, command, {
    cwd = self.cwd,
    env = env,
    clear_env = true,
    rpc = false,
    stdin = "pipe",
    stdout_buffered = false,
    stderr_buffered = false,
    on_stdout = function(id, data)
      self:_on_stdout(data)
    end,
    on_stderr = function(id, data)
      self:_on_stderr(data)
    end,
    on_exit = function(id, code, event)
      self:_on_exit(id, code, event)
    end,
  })

  if not ok or type(job_id) ~= "number" or job_id <= 0 then
    return nil,
      make_error("could not start mcpbridge", job_id, {
        dispatched = false,
        dispatch_state = "not_started",
        write_started = false,
        pre_dispatch = true,
      })
  end

  self.job_id = job_id
  self:_log("started " .. table.concat(command, " "))
  return true, nil
end

function Transport:_initialize()
  if self.initializing or self.initialized then
    return
  end
  self.initializing = true
  self:_request("initialize", {
    protocolVersion = self.protocol_version_preference,
    capabilities = {},
    clientInfo = {
      name = "xcode-mcp.nvim",
      version = self.client_version,
    },
  }, function(result, err)
    if err then
      self.initializing = false
      local job_id = self.job_id
      self:_reset_connection()
      if job_id then
        pcall(vim.fn.jobstop, job_id)
      end
      self:_fail_waiters(err)
      if self.disconnect_handler then
        pcall(self.disconnect_handler, err)
      end
      return
    end

    self.initializing = false
    self.initialized = true
    self.protocol_version = type(result) == "table" and result.protocolVersion or nil
    self.server_info = type(result) == "table" and vim.deepcopy(result.serverInfo) or nil
    self:_notify("notifications/initialized")

    local waiters = self.ready_waiters
    self.ready_waiters = {}
    for _, callback in ipairs(waiters) do
      callback(true, nil)
    end
  end)
end

function Transport:_ready(callback)
  if self.initialized then
    callback(true, nil)
    return
  end

  table.insert(self.ready_waiters, callback)
  if self.job_id then
    self:_initialize()
    return
  end

  local ok, err = self:_start()
  if not ok then
    self:_fail_waiters(err)
    return
  end
  self:_initialize()
end

function Transport:connect(callback)
  self:_ready(callback or function() end)
end

function Transport:is_connected()
  return self.initialized == true
end

function Transport:call(tool, args, callback, options)
  callback = callback or function() end
  if type(options) == "table" and type(options.on_dispatch) == "function" then
    pcall(options.on_dispatch, {
      dispatched = false,
      dispatch_state = "starting",
      write_started = false,
    })
  end
  self:_ready(function(_, ready_err)
    if ready_err then
      if type(options) == "table" and type(options.on_dispatch) == "function" then
        pcall(options.on_dispatch, {
          dispatched = false,
          dispatch_state = "not_started",
          write_started = false,
        })
      end
      callback(nil, mark_not_dispatched(ready_err))
      return
    end
    self:_request("tools/call", {
      name = tool,
      arguments = args or {},
    }, callback, options)
  end)
end

function Transport:list_tools(callback)
  callback = callback or function() end
  self:_ready(function(_, ready_err)
    if ready_err then
      callback(nil, ready_err)
      return
    end
    self:_request("tools/list", {}, callback)
  end)
end

function Transport:disconnect(callback)
  local job_id = self.job_id
  self:_reset_connection()
  local err = make_error("MCP connection closed", nil, { disconnected = true })
  self:_fail_pending(err)
  self:_fail_waiters(err)
  if self.disconnect_handler then
    pcall(self.disconnect_handler, err)
  end
  if job_id then
    pcall(vim.fn.jobstop, job_id)
  end
  if callback then
    callback(true, nil)
  end
end

function M.new(opts)
  opts = opts or {}
  local env = util.inherited_environment(opts.env)
  local transport = setmetatable({
    dispatch_provenance = true,
    command = opts.command or "xcrun",
    args = opts.args or { "mcpbridge" },
    developer_dir = opts.developer_dir,
    cwd = opts.cwd,
    env = env,
    debug = opts.debug == true,
    trace = opts.trace == true,
    trace_path = opts.trace_path or (vim.fn.stdpath("log") .. "/xcode-mcp.jsonl"),
    client_version = opts.client_version or "0.1.0",
    protocol_version_preference = opts.protocol_version or "2025-06-18",
    max_stderr_length = opts.max_stderr_length or 2000,
    request_timeout_sec = tonumber(opts.request_timeout_sec) or 120,
    long_running_request_timeout_sec = tonumber(opts.long_running_request_timeout_sec) or 0,
    job_id = nil,
    next_id = 0,
    pending = {},
    pending_progress = {},
    ready_waiters = {},
    initialized = false,
    initializing = false,
    protocol_version = nil,
    server_info = nil,
    stdout_line_parts = {},
    stderr_buffer = "",
    disconnect_handler = nil,
  }, Transport)

  -- xcode.mcp accepts the deliberately small dot-call interface
  -- `client.call(tool, args, callback)`. Keep the implementation methods
  -- colon-based while exposing bound closures to that interface.
  transport.connect = function(callback)
    return Transport.connect(transport, callback)
  end
  transport.disconnect = function(callback)
    return Transport.disconnect(transport, callback)
  end
  transport.set_disconnect_handler = function(callback)
    return Transport.set_disconnect_handler(transport, callback)
  end
  transport.is_connected = function()
    return Transport.is_connected(transport)
  end
  transport.call = function(tool, args, callback, options)
    return Transport.call(transport, tool, args, callback, options)
  end
  transport.list_tools = function(callback)
    return Transport.list_tools(transport, callback)
  end

  return transport
end

M.resolve_developer_dir = resolve_developer_dir

return M
