local M = {}

local defaults = {
  project = nil,
  -- Let xcrun use the active Xcode selected by the host environment.
  developer_dir = nil,
  mcp = nil,
  mcp_stdio = {
    request_timeout_sec = 120,
    long_running_request_timeout_sec = 0,
    trace = false,
    trace_path = nil,
  },
  mcp_approval = {
    timeout_sec = 120,
    retry_interval_sec = 1,
  },
  build_server = {
    -- Running a command discovered on PATH is an explicit opt-in.
    enabled = false,
    command = "xcode-build-server",
    sync_on_workspace_open = true,
    sync_on_scheme_change = true,
    restart_sourcekit = true,
    timeout_sec = 120,
  },
  startup = nil,
  quickfix = {
    open_on_error = true,
  },
  artifacts = {
    -- Additional artifact roots are opt-in because MCP results are local
    -- paths supplied by another process.
    roots = {},
  },
  console = {
    tail = 500,
    auto_scroll = true,
    refresh_interval_sec = 0,
    output_type = "all",
    oslog_severity = nil,
    pattern = nil,
    context_lines = 0,
    include_metadata = false,
  },
  test_explorer = {
    split = "vertical",
    width = 72,
    height = 12,
    line_numbers = true,
  },
  preview = {
    handler = nil,
    definition_index = nil,
    color_scheme = nil,
    orientation = nil,
    variant_overrides = nil,
    refresh_on_save = false,
    refresh_debounce_ms = 250,
  },
  dap = {
    attach_timeout_sec = 30,
    disconnect_timeout_sec = 5,
    initialize_timeout_sec = 30,
    stop_frame_timeout_sec = 5,
    stop_on_entry = false,
    request_exception_info = false,
  },
  ui = {
    select = nil,
    notify = nil,
    -- Optional callback for live MCP progress. The plugin does not choose a
    -- notification or statusline implementation by default.
    progress = nil,
  },
  notify = true,
  debug = false,
}

local function merge(base, overrides)
  local result = vim.deepcopy(base)
  for key, value in pairs(overrides or {}) do
    if type(value) == "table" and type(result[key]) == "table" and key ~= "mcp" then
      result[key] = merge(result[key], value)
    else
      -- Transport objects may carry metatables or state. Keep them intact.
      result[key] = value
    end
  end
  return result
end

local current = vim.deepcopy(defaults)

function M.setup(opts)
  current = merge(defaults, opts)
  return current
end

function M.get()
  return current
end

function M.defaults()
  return vim.deepcopy(defaults)
end

return M
