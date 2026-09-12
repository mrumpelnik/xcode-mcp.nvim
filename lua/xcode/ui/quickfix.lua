local state = require("xcode.state")
local util = require("xcode.util")

local M = {}
local owns_window = false
local owns_list = false
local owned_list_id
local owned_list_fingerprint
local saved_list
local ownership_token = tostring((vim.uv or vim.loop).hrtime()) .. ":" .. tostring({})
local virtual_line_namespace = vim.api.nvim_create_namespace("xcode.quickfix")

local function current_list()
  local ok, list = pcall(vim.fn.getqflist, { id = 0, title = 1, context = 1, items = 1 })
  return ok and type(list) == "table" and list or nil
end

local function list_fingerprint(list)
  if not list then
    return nil
  end
  local items = {}
  for _, item in ipairs(list.items or {}) do
    -- getqflist() adds/resolves volatile fields such as valid, end_lnum, and
    -- end_col as windows open. Compare the user-visible identity instead.
    table.insert(items, {
      bufnr = item.bufnr,
      col = item.col,
      lnum = item.lnum,
      module = item.module,
      pattern = item.pattern,
      text = item.text,
      type = item.type,
      user_data = item.user_data,
    })
  end
  local value = {
    title = list.title,
    context = list.context,
    items = items,
  }
  local ok, encoded = pcall(vim.json.encode, value)
  if ok then
    return encoded
  end
  return vim.inspect(value)
end

local function has_ownership_token(list)
  return list
    and type(list.context) == "table"
    and list.context.xcode_mcp == true
    and list.context.xcode_mcp_token == ownership_token
end

local function owns_current_list(list)
  list = list or current_list()
  return owns_list
    and owned_list_id ~= nil
    and list ~= nil
    and list.id == owned_list_id
    and has_ownership_token(list)
    and list_fingerprint(list) == owned_list_fingerprint
end

local function release_ownership()
  owns_window = false
  owns_list = false
  owned_list_id = nil
  owned_list_fingerprint = nil
  saved_list = nil
end

local is_global_quickfix_window

local function quickfix_windows()
  local windows = {}
  for _, win in ipairs(vim.api.nvim_list_wins()) do
    if is_global_quickfix_window(win) then
      table.insert(windows, win)
    end
  end
  return windows
end

local function snapshot_windows()
  local snapshot = {}
  for _, win in ipairs(quickfix_windows()) do
    table.insert(snapshot, {
      winid = win,
      wrap = vim.wo[win].wrap,
      linebreak = vim.wo[win].linebreak,
      breakindent = vim.wo[win].breakindent,
      showbreak = vim.wo[win].showbreak,
    })
  end
  return snapshot
end

local function snapshot_list(list)
  if not list then
    return nil
  end
  return {
    id = list.id,
    title = list.title,
    context = vim.deepcopy(list.context),
    items = vim.deepcopy(list.items or {}),
    windows = snapshot_windows(),
  }
end

local function restore_windows(snapshot)
  for _, window in ipairs(snapshot or {}) do
    if vim.api.nvim_win_is_valid(window.winid) and is_global_quickfix_window(window.winid) then
      vim.wo[window.winid].wrap = window.wrap
      vim.wo[window.winid].linebreak = window.linebreak
      vim.wo[window.winid].breakindent = window.breakindent
      vim.wo[window.winid].showbreak = window.showbreak
    end
  end
end

local function clear_virtual_lines()
  for _, win in ipairs(quickfix_windows()) do
    vim.api.nvim_buf_clear_namespace(vim.api.nvim_win_get_buf(win), virtual_line_namespace, 0, -1)
  end
end

is_global_quickfix_window = function(winid)
  if not vim.api.nvim_win_is_valid(winid) then
    return false
  end
  local buffer = vim.api.nvim_win_get_buf(winid)
  if vim.bo[buffer].buftype ~= "quickfix" then
    return false
  end
  local info = vim.fn.getwininfo(winid)[1]
  return info and info.loclist ~= 1
end

local function render_virtual_lines(winid)
  if not owns_current_list() or not is_global_quickfix_window(winid) then
    return
  end
  local buffer = vim.api.nvim_win_get_buf(winid)

  vim.api.nvim_buf_clear_namespace(buffer, virtual_line_namespace, 0, -1)

  local quickfix_list = current_list()
  if not quickfix_list then
    return
  end

  for index, item in ipairs(quickfix_list.items or {}) do
    local user_data = item.user_data
    local lines = type(user_data) == "table" and user_data.xcode_virtual_lines or nil
    if type(lines) == "table" and #lines > 0 then
      local virtual_lines = {}
      for _, line in ipairs(lines) do
        table.insert(virtual_lines, { { "  " .. tostring(line), "Normal" } })
      end

      if index <= vim.api.nvim_buf_line_count(buffer) then
        vim.api.nvim_buf_set_extmark(buffer, virtual_line_namespace, index - 1, 0, {
          virt_lines = virtual_lines,
        })
      end
    end
  end
end

local function configure_windows()
  if not owns_current_list() then
    return
  end
  for _, win in ipairs(vim.api.nvim_list_wins()) do
    if is_global_quickfix_window(win) then
      vim.wo[win].wrap = true
      vim.wo[win].linebreak = true
      vim.wo[win].breakindent = true
      vim.wo[win].showbreak = "  "
      render_virtual_lines(win)
    end
  end
end

local direct_issue_keys = {
  "issues",
  "diagnostics",
  "buildIssues",
  "errors",
  "warnings",
  "failures",
  "emittedIssues",
}

local nested_result_keys = {
  "buildLogEntries",
  "entries",
  "result",
  "structuredContent",
  "data",
}

local function looks_like_issue(value)
  if
    type(value) ~= "table"
    or (value.message == nil and value.description == nil and value.text == nil and value.title == nil)
  then
    return false
  end
  return value.severity ~= nil
    or value.level ~= nil
    or value.kind ~= nil
    or value.type ~= nil
    or value.path ~= nil
    or value.file ~= nil
    or value.filePath ~= nil
    or value.line ~= nil
    or value.lineNumber ~= nil
    or value.description ~= nil
    or value.text ~= nil
    or value.title ~= nil
end

local function issue_lists(result)
  local issues = {}
  local seen_containers = {}
  local seen_issues = {}

  local function add_issue(issue)
    if type(issue) == "string" and issue ~= "" then
      issue = { message = issue }
    end
    if type(issue) ~= "table" or seen_issues[issue] then
      return
    end
    seen_issues[issue] = true
    table.insert(issues, issue)
  end

  local function collect(value)
    if type(value) ~= "table" or seen_containers[value] then
      return
    end
    seen_containers[value] = true

    if vim.islist(value) then
      for _, item in ipairs(value) do
        if type(item) == "table" and (item.emittedIssues or item.issues or item.diagnostics) then
          collect(item)
        else
          add_issue(item)
        end
      end
      return
    end

    for _, key in ipairs(direct_issue_keys) do
      if type(value[key]) == "table" then
        for _, issue in ipairs(value[key]) do
          add_issue(issue)
        end
      end
    end

    for _, key in ipairs(nested_result_keys) do
      if type(value[key]) == "table" then
        collect(value[key])
      end
    end

    if looks_like_issue(value) then
      add_issue(value)
    end
  end

  collect(result)
  return issues
end

local function workspace_root()
  local workspace = state.get().workspace
  if not workspace or not workspace.path then
    return nil
  end
  if workspace.path:match("%.xcodeproj$") or workspace.path:match("%.xcworkspace$") then
    return vim.fs.dirname(workspace.path)
  end
  return workspace.path
end

local function absolute_path(path)
  if not path or path == "" then
    return nil
  end
  local uv = vim.uv or vim.loop
  local function normalize_existing(value)
    local normalized = vim.fs.normalize(value)
    if uv and uv.fs_stat(normalized) then
      return uv.fs_realpath and uv.fs_realpath(normalized) or normalized
    end
    return nil
  end

  if path:sub(1, 1) == "/" then
    return normalize_existing(path) or vim.fs.normalize(path)
  end

  local candidates = {}
  local seen = {}
  local function add_candidate(base, relative)
    if not base or not relative then
      return
    end
    local candidate = vim.fs.normalize(base .. "/" .. relative)
    if not seen[candidate] then
      seen[candidate] = true
      table.insert(candidates, candidate)
    end
  end

  local root = workspace_root()
  if root then
    add_candidate(root, path)
    local root_name = vim.fs.basename(root)
    local prefix = root_name .. "/"
    if path == root_name then
      add_candidate(root, ".")
    elseif vim.startswith(path, prefix) then
      add_candidate(root, path:sub(#prefix + 1))
    end
  end

  add_candidate(vim.fs.normalize(vim.fn.getcwd()), path)
  for _, candidate in ipairs(candidates) do
    local existing = normalize_existing(candidate)
    if existing then
      return existing
    end
  end
  return candidates[1] or path
end

M.absolute_path = absolute_path

local function text_items(text, default_path)
  local items = {}
  local severities = {
    error = "E",
    warning = "W",
    note = "I",
    remark = "I",
  }
  if type(text) ~= "string" then
    return items
  end
  for _, line in ipairs(vim.split(text, "\n", { plain = true })) do
    local path, line_number, column, severity, message = line:match("^(.+):(%d+):(%d+):%s*(%a+):%s*(.*)$")
    severity = severity and severity:lower() or nil
    if not severity or not severities[severity] then
      path, line_number, severity, message = line:match("^(.+):(%d+):%s*(%a+):%s*(.*)$")
      severity = severity and severity:lower() or nil
    end
    if not severity or not severities[severity] then
      path, line_number, severity, message = nil, nil, nil, nil
      local short_severity, short_message = line:match("^%s*(%a+):%s*(.*)$")
      short_severity = short_severity and short_severity:lower() or nil
      if short_severity and severities[short_severity] then
        severity, message = short_severity, short_message
      end
    end
    if message and vim.trim(message) ~= "" then
      local item = {
        text = vim.trim(message),
        type = severities[severity],
      }
      local resolved_path = path and vim.trim(path) or default_path
      if resolved_path and resolved_path ~= "" then
        item.filename = absolute_path(resolved_path)
      end
      if line_number then
        item.lnum = math.max(1, tonumber(line_number) or 1)
      end
      if column then
        item.col = math.max(1, tonumber(column) or 1)
      end
      table.insert(items, item)
    end
  end
  return items
end

M.text_items = text_items

local function issue_type(issue)
  local severity =
    tostring(util.first(issue, { "severity", "classification", "level", "kind", "type" }) or "error"):lower()
  if severity:find("warn", 1, true) then
    return "W"
  end
  if severity:find("note", 1, true) or severity:find("remark", 1, true) or severity:find("info", 1, true) then
    return "I"
  end
  return "E"
end

local function issue_item(issue, path_cache)
  if type(issue) ~= "table" then
    return nil
  end

  local location = issue.location or issue.sourceLocation or issue.position or {}
  local path = util.first(issue, { "path", "file", "filePath", "sourceFilePath", "filename" })
    or util.first(location, { "path", "file", "filePath", "sourceFilePath", "filename" })
  local line = util.first(issue, { "line", "lineNumber", "lnum" })
    or util.first(location, { "line", "lineNumber", "lnum" })
  local column = util.first(issue, { "column", "columnNumber", "col" })
    or util.first(location, { "column", "columnNumber", "col" })
  local message = util.first(issue, { "message", "description", "text", "title" }) or vim.inspect(issue)

  if path and path_cache[path] == nil then
    path_cache[path] = absolute_path(path)
  end
  local item = {
    text = tostring(message),
    type = issue_type(issue),
  }
  if path and path_cache[path] then
    item.filename = path_cache[path]
  end
  if line then
    item.lnum = math.max(1, tonumber(line) or 1)
    if column then
      item.col = math.max(1, tonumber(column) or 1)
    end
  end
  return item
end

function M.analyze(result)
  local analysis = {
    items = {},
    errors = 0,
    warnings = 0,
    total = 0,
  }
  local path_cache = {}
  if type(result) == "table" and type(result.content) == "string" then
    for _, item in ipairs(text_items(result.content, result.filePath)) do
      table.insert(analysis.items, item)
      analysis.total = analysis.total + 1
      if item.type == "W" then
        analysis.warnings = analysis.warnings + 1
      elseif item.type == "E" then
        analysis.errors = analysis.errors + 1
      end
    end
  elseif type(result) == "string" then
    for _, item in ipairs(text_items(result)) do
      table.insert(analysis.items, item)
      analysis.total = analysis.total + 1
      if item.type == "W" then
        analysis.warnings = analysis.warnings + 1
      elseif item.type == "E" then
        analysis.errors = analysis.errors + 1
      end
    end
  end
  for _, issue in ipairs(issue_lists(result)) do
    analysis.total = analysis.total + 1
    local kind = issue_type(issue)
    if kind == "W" then
      analysis.warnings = analysis.warnings + 1
    elseif kind == "E" then
      analysis.errors = analysis.errors + 1
    end
    local item = issue_item(issue, path_cache)
    if item then
      table.insert(analysis.items, item)
    end
  end
  return analysis
end

function M.to_items(result)
  return M.analyze(result).items
end

function M.count(items)
  local errors = 0
  local warnings = 0
  for _, item in ipairs(items or {}) do
    if item.type == "W" then
      warnings = warnings + 1
    elseif item.type == "E" then
      errors = errors + 1
    end
  end
  return errors, warnings
end

function M.count_result(result)
  local analysis = M.analyze(result)
  return analysis.errors, analysis.warnings, analysis.total
end

function M.set(items, title, open)
  local list = current_list()
  if owns_list and not owns_current_list(list) then
    -- The user replaced or edited the plugin list. Their list is now outside
    -- our ownership boundary and must not be overwritten by a later result.
    release_ownership()
    return false
  end

  if not owns_list then
    saved_list = snapshot_list(list)
  end

  local context = {
    xcode_mcp = true,
    xcode_mcp_token = ownership_token,
  }
  local what = {
    title = title or "Xcode",
    items = items or {},
    context = context,
  }
  local ok
  if owns_list and owned_list_id then
    ok = pcall(vim.fn.setqflist, {}, "r", vim.tbl_extend("force", what, { id = owned_list_id }))
  elseif list and list.id then
    ok = pcall(vim.fn.setqflist, {}, "r", vim.tbl_extend("force", what, { id = list.id }))
  else
    ok = pcall(vim.fn.setqflist, {}, " ", what)
  end
  if not ok then
    release_ownership()
    return false
  end
  local list = current_list()
  owned_list_id = list and list.id or nil
  owns_list = true
  owned_list_fingerprint = list_fingerprint(list)
  if open and #(items or {}) > 0 then
    local had_quickfix_window = #quickfix_windows() > 0
    local had_owned_window = owns_window
    vim.cmd("copen")
    configure_windows()
    owns_window = had_owned_window or not had_quickfix_window
  elseif open then
    M.clear(true)
  end
  return true
end

function M.clear(close)
  if not owns_list then
    return false
  end
  local list = current_list()
  if not owns_current_list(list) then
    -- Do not clear a list that the user edited while it was displayed.
    release_ownership()
    return false
  end

  local closes_owned_window = close and owns_window
  if owned_list_id and saved_list then
    local ok = pcall(vim.fn.setqflist, {}, "r", {
      id = owned_list_id,
      title = saved_list.title or "",
      items = vim.deepcopy(saved_list.items or {}),
      context = vim.deepcopy(saved_list.context or {}),
    })
    if not ok then
      release_ownership()
      return false
    end
  end
  clear_virtual_lines()
  restore_windows(saved_list and saved_list.windows)
  if closes_owned_window then
    pcall(vim.cmd, "cclose")
  end
  release_ownership()
  return true
end

local group = vim.api.nvim_create_augroup("XcodeQuickfixDisplay", { clear = true })
vim.api.nvim_create_autocmd({ "BufWinEnter", "FileType" }, {
  group = group,
  pattern = "qf",
  callback = function()
    if owns_current_list() then
      vim.schedule(configure_windows)
    end
  end,
})

function M.from_result(result, title, open)
  local items = M.to_items(result)
  M.set(items, title, open)
  return items
end

return M
