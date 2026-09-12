local config = require("xcode.config")
local mcp = require("xcode.mcp")
local state = require("xcode.state")
local workspace = require("xcode.project.workspace")
local notify = require("xcode.ui.notify")
local scratch = require("xcode.ui.scratch")

local M = {}
local SCRATCH_ID = "xcode.console"

local polling = {
  timer = nil,
  in_flight = false,
  in_flight_token = nil,
  generation = 0,
  request_id = 0,
  context_key = nil,
  options = nil,
  blocked = false,
}

local function close_timer(timer)
  if not timer then
    return
  end
  pcall(function()
    timer:stop()
    timer:close()
  end)
end

local function polling_options(opts)
  local configured = config.get().console or {}
  opts = opts or {}
  local result = vim.tbl_extend("force", {}, configured, opts)
  result.output_type = result.output_type or result.outputType or "all"
  result.tail = tonumber(result.tail or result.tail_limit or result.tailLimit) or 500
  result.refresh_interval_sec = tonumber(result.refresh_interval_sec or result.refreshIntervalSec) or 0
  result.context_lines = tonumber(result.context_lines or result.contextLines) or 0
  if result.oslog_severity == nil then
    result.oslog_severity = result.oslogSeverity
  end
  if result.pattern == nil then
    result.pattern = result.regex
  end
  if result.include_metadata == nil then
    result.include_metadata = result.includeMetadata
  end
  return result
end

local function entry_line(entry)
  if type(entry) == "string" then
    return entry
  end
  if type(entry) ~= "table" then
    return tostring(entry)
  end
  local timestamp = entry.timestamp or entry.time or entry.date
  local message = entry.content or entry.message or entry.text or entry.output or entry.body
  local prefix = timestamp and (tostring(timestamp) .. " ") or ""
  return prefix .. tostring(message or vim.inspect(entry))
end

local function entry_lines(entries)
  local result_lines = {}
  for _, entry in ipairs(entries) do
    vim.list_extend(result_lines, vim.split(entry_line(entry), "\n", { plain = true }))
  end
  return result_lines
end

local function lines(result)
  if type(result) == "string" then
    return vim.split(result, "\n", { plain = true })
  end
  if type(result) ~= "table" then
    return {}
  end
  if type(result.units) == "table" then
    return entry_lines(result.units)
  end
  if result.stdout ~= nil or result.stderr ~= nil then
    local result_lines = {}
    if result.stdout ~= nil then
      vim.list_extend(result_lines, vim.split(tostring(result.stdout), "\n", { plain = true }))
    end
    if result.stderr ~= nil then
      vim.list_extend(result_lines, vim.split(tostring(result.stderr), "\n", { plain = true }))
    end
    return result_lines
  end
  for _, key in ipairs({ "output", "consoleOutput", "text", "stdout", "stderr", "lines", "entries", "messages" }) do
    if result[key] ~= nil then
      if type(result[key]) == "table" then
        return entry_lines(result[key])
      end
      return vim.split(tostring(result[key]), "\n", { plain = true })
    end
  end
  return vim.split(vim.inspect(result), "\n", { plain = true })
end

local function update_result_state(result, context, opts)
  if type(result) == "table" then
    local cached = vim.deepcopy(result)
    cached.context = context
    cached.options = vim.deepcopy(opts)
    state.update({ last_console = cached })
  else
    state.update({ last_console = result })
  end
end

local function request_may_still_be_running(err)
  return mcp.may_still_be_running(err)
end

local function request(callback, opts, from_poll)
  opts = polling_options(opts)
  -- Manual refreshes and timer refreshes share the same in-flight request.
  -- Xcode does not promise that a timed-out request was cancelled.
  if polling.in_flight then
    local err = {
      message = "Xcode console output request is already in progress",
      code = "operation_in_flight",
    }
    vim.schedule(function()
      callback(nil, err)
    end)
    return false
  end
  polling.request_id = polling.request_id + 1
  local token = {
    generation = polling.generation,
    request_id = polling.request_id,
  }
  polling.in_flight = true
  polling.in_flight_token = token
  local request_context = state.context_key()
  local run = state.get().run or {}
  local args = {
    outputType = opts.output_type,
    tailLimit = math.max(0, math.floor(opts.tail)),
  }
  if opts.pattern then
    args.pattern = opts.pattern
  end
  if opts.oslog_severity ~= nil then
    if type(opts.oslog_severity) == "table" then
      args.oslogSeverity = vim.deepcopy(opts.oslog_severity)
    else
      args.oslogSeverity = { tostring(opts.oslog_severity) }
    end
  end
  if opts.context_lines ~= nil then
    args.contextLines = math.max(0, math.floor(opts.context_lines))
  end
  if opts.include_metadata ~= nil then
    args.includeMetadata = opts.include_metadata
  end
  if run.launch_session_reference then
    args.launchSessionReference = run.launch_session_reference
  end

  workspace.call("GetConsoleOutput", args, function(result, err, context)
    local current_request = polling.in_flight_token == token
    local current_generation = token.generation == polling.generation
    if current_request then
      polling.in_flight = false
      polling.in_flight_token = nil
    end
    if not current_request or not current_generation then
      callback(nil, state.stale_error("Xcode console request"))
      return
    end
    if not state.matches_workspace_context(context or request_context) then
      if request_may_still_be_running(err) then
        callback(nil, err)
        return
      end
      callback(nil, state.stale_error("Xcode console request"))
      return
    end
    if err then
      if not from_poll then
        notify.error("could not retrieve console output: " .. mcp.error_message(err))
      end
      callback(nil, err)
      return
    end
    update_result_state(result, context or request_context, opts)
    callback(result, nil)
  end)
  return true
end

function M.fetch(callback, opts)
  callback = callback or function() end
  return request(callback, opts, false)
end

local function display(result)
  local options = polling_options(polling.options)
  if scratch.is_open(SCRATCH_ID) then
    scratch.update(SCRATCH_ID, lines(result), {
      filetype = "xcode-console",
      auto_scroll = options.auto_scroll,
    })
    return
  end
  scratch.open(SCRATCH_ID, "Xcode Console", lines(result), {
    filetype = "xcode-console",
    auto_scroll = options.auto_scroll,
  })
end

local function stop_polling()
  polling.generation = polling.generation + 1
  polling.request_id = polling.request_id + 1
  close_timer(polling.timer)
  polling.timer = nil
  -- Invalidate the logical request before allowing a new one. The token check
  -- below makes a late callback harmless even if Xcode still has the old
  -- request in flight. Keep the request slot occupied until that callback
  -- arrives so a restart cannot overlap it.
  polling.context_key = nil
  polling.options = nil
end

local function poll_once(generation)
  if generation ~= polling.generation or not scratch.is_open(SCRATCH_ID) then
    return
  end
  local run = state.get().run or {}
  if not run.launch_session_reference or not state.matches_workspace_context(polling.context_key) then
    stop_polling()
    return
  end
  request(function(result, err)
    if generation ~= polling.generation then
      return
    end
    if err then
      if request_may_still_be_running(err) then
        polling.blocked = true
        stop_polling()
      elseif err.stale or err.disconnected then
        stop_polling()
      end
      return
    end
    if scratch.is_open(SCRATCH_ID) then
      display(result)
    else
      stop_polling()
    end
  end, polling.options, true)
end

function M.start_polling(opts)
  stop_polling()
  if not scratch.is_open(SCRATCH_ID) then
    return false
  end
  opts = polling_options(opts)
  local run = state.get().run or {}
  if polling.in_flight or opts.refresh_interval_sec <= 0 or not run.launch_session_reference then
    return false
  end

  polling.blocked = false
  polling.context_key = state.context_key()
  polling.options = vim.deepcopy(opts)
  local generation = polling.generation
  local timer = vim.uv.new_timer()
  polling.timer = timer
  timer:start(math.max(1, opts.refresh_interval_sec * 1000), math.max(1, opts.refresh_interval_sec * 1000), function()
    vim.schedule(function()
      poll_once(generation)
    end)
  end)
  return true
end

function M.stop_polling()
  stop_polling()
end

function M.is_polling()
  return polling.timer ~= nil
end

function M.refresh_open(opts)
  if not scratch.is_open(SCRATCH_ID) or polling.in_flight then
    return false
  end
  local requested = polling_options(opts or polling.options)
  request(function(result, err)
    if err then
      if request_may_still_be_running(err) then
        polling.blocked = true
        stop_polling()
      elseif err.stale or err.disconnected then
        stop_polling()
      end
      return
    end
    if scratch.is_open(SCRATCH_ID) then
      display(result)
    end
    if requested.refresh_interval_sec > 0 then
      M.start_polling(requested)
    end
  end, requested, true)
  return true
end

function M.show(callback, opts)
  if type(callback) == "table" then
    callback, opts = opts, callback
  end
  callback = callback or function() end
  M.fetch(function(result, err)
    if err then
      callback(nil, err)
      return
    end
    polling.options = polling_options(opts)
    display(result)
    M.start_polling(polling.options)
    callback(result, nil)
  end, opts)
end

function M.toggle(callback, opts)
  if type(callback) == "table" then
    callback, opts = opts, callback
  end
  if scratch.is_open(SCRATCH_ID) then
    stop_polling()
    return scratch.close(SCRATCH_ID)
  end
  return scratch.toggle(SCRATCH_ID, function()
    return M.show(callback, opts)
  end)
end

function M.clear()
  stop_polling()
  local bufnr = scratch.find(SCRATCH_ID)
  if bufnr and vim.api.nvim_buf_is_valid(bufnr) then
    vim.api.nvim_buf_delete(bufnr, { force = true })
  end
end

local state_group = vim.api.nvim_create_augroup("XcodeConsolePolling", { clear = true })
vim.api.nvim_create_autocmd("User", {
  group = state_group,
  pattern = "XcodeStateChanged",
  callback = function()
    if polling.context_key and not state.matches_workspace_context(polling.context_key) then
      stop_polling()
    end
  end,
})
vim.api.nvim_create_autocmd({ "BufWipeout", "BufHidden" }, {
  group = state_group,
  callback = function(args)
    if vim.b[args.buf].xcode_scratch_id == SCRATCH_ID and not scratch.is_open(SCRATCH_ID) then
      stop_polling()
    end
  end,
})

M.lines = lines
return M
