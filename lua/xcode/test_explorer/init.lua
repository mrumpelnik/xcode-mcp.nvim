local mcp = require("xcode.mcp")
local config = require("xcode.config")
local state = require("xcode.state")
local test = require("xcode.testing.test")
local test_context = require("xcode.testing.context")
local quickfix = require("xcode.ui.quickfix")
local notify = require("xcode.ui.notify")
local workspace = require("xcode.project.workspace")

local model = require("xcode.test_explorer.model")
local M = {}

local HEADER_LINES = 4
local BUFFER_NAME = "Xcode Test Explorer"
local namespace = vim.api.nvim_create_namespace("xcode.test.explorer")

local view = {
  bufnr = nil,
  winid = nil,
  root = nil,
  items = {},
  result = nil,
  context_key = nil,
  selected = {},
  statuses = {},
  collapsed = {},
  tests_by_key = {},
  line_nodes = {},
}

local refreshing = false
local refresh_waiters = {}
local refresh_generation = 0

local function refresh_closed_error()
  return {
    code = "test_explorer_closed",
    message = "test explorer was closed before the refresh completed",
  }
end

local function cancel_refresh()
  if not refreshing and #refresh_waiters == 0 then
    return
  end
  refreshing = false
  local waiters = refresh_waiters
  refresh_waiters = {}
  local err = refresh_closed_error()
  for _, callback in ipairs(waiters) do
    callback(nil, vim.deepcopy(err))
  end
end

local function valid_buffer()
  return view.bufnr and vim.api.nvim_buf_is_valid(view.bufnr)
end

local function find_window()
  if view.winid and vim.api.nvim_win_is_valid(view.winid) then
    if vim.api.nvim_win_get_buf(view.winid) == view.bufnr then
      return view.winid
    end
  end

  if valid_buffer() then
    for _, winid in ipairs(vim.api.nvim_list_wins()) do
      if vim.api.nvim_win_get_buf(winid) == view.bufnr then
        view.winid = winid
        return winid
      end
    end
  end

  view.winid = nil
  return nil
end

function M.is_open()
  return find_window() ~= nil
end

local function set_highlights()
  local highlights = {
    { "XcodeTestExplorerTarget", "Keyword" },
    { "XcodeTestExplorerDirectory", "Directory" },
    { "XcodeTestExplorerFile", "Type" },
    { "XcodeTestExplorerClass", "Type" },
    { "XcodeTestExplorerTest", "Function" },
    { "XcodeTestExplorerFold", "Comment" },
    { "XcodeTestExplorerCursorLine", "CursorLine" },
  }
  for _, entry in ipairs(highlights) do
    vim.api.nvim_set_hl(0, entry[1], { default = true, link = entry[2] })
  end
end

local function configure_buffer(bufnr, winid)
  vim.bo[bufnr].buftype = "nofile"
  vim.bo[bufnr].bufhidden = "hide"
  vim.bo[bufnr].swapfile = false
  vim.bo[bufnr].modifiable = false
  vim.bo[bufnr].filetype = "xcode-test-explorer"

  vim.wo[winid].wrap = false
  local line_numbers = config.get().test_explorer.line_numbers ~= false
  vim.wo[winid].number = line_numbers
  if not line_numbers then
    vim.wo[winid].relativenumber = false
  end
  vim.wo[winid].signcolumn = "no"
  vim.wo[winid].foldcolumn = "0"
  vim.wo[winid].cursorline = true
  vim.wo[winid].winhighlight = "CursorLine:XcodeTestExplorerCursorLine"

  set_highlights()

  local opts = { buffer = bufnr, silent = true, nowait = true }
  vim.keymap.set("n", "q", M.close, opts)
  vim.keymap.set("n", "<Space>", M.toggle_current, opts)
  vim.keymap.set("n", "<CR>", M.toggle_current_node, opts)
  vim.keymap.set("n", "<Tab>", M.toggle_all_nodes, opts)
  vim.keymap.set("n", "a", M.select_all, opts)
  vim.keymap.set("n", "u", M.clear_selection, opts)
  vim.keymap.set("n", "t", M.run_selected, opts)
  vim.keymap.set("n", "r", M.refresh, opts)
  vim.keymap.set("n", "o", M.open_current_test, opts)
  vim.keymap.set("n", "[", function()
    M.jump_to_status("failed", false)
  end, opts)
  vim.keymap.set("n", "]", function()
    M.jump_to_status("failed", true)
  end, opts)
  vim.keymap.set("n", "g?", M.show_help, opts)
end

local function ensure_window()
  local winid = find_window()
  if winid then
    return winid
  end

  local options = config.get().test_explorer
  if type(options) ~= "table" then
    options = {}
  end
  local split = options.split == "horizontal" and "split" or "vsplit"
  local size_key = split == "split" and "height" or "width"
  local configured_size = tonumber(options[size_key])
  local default_size = split == "split" and 12 or 42
  local size = math.max(1, math.floor(configured_size or default_size))
  vim.cmd("botright " .. size .. split)
  winid = vim.api.nvim_get_current_win()
  view.winid = winid

  if not valid_buffer() then
    view.bufnr = vim.api.nvim_create_buf(false, true)
    vim.api.nvim_win_set_buf(winid, view.bufnr)
    pcall(vim.api.nvim_buf_set_name, view.bufnr, BUFFER_NAME)
  else
    vim.api.nvim_win_set_buf(winid, view.bufnr)
  end

  configure_buffer(view.bufnr, winid)
  return winid
end

function M.buffer()
  return valid_buffer() and view.bufnr or nil
end

function M.close()
  refresh_generation = refresh_generation + 1
  cancel_refresh()
  local winid = find_window()
  if winid then
    vim.api.nvim_win_close(winid, true)
  end
  view.winid = nil
end

function M.toggle()
  if M.is_open() then
    return M.close()
  end
  return M.open()
end

local function apply_render(winid, lines, line_nodes, highlights, current_id)
  vim.bo[view.bufnr].modifiable = true
  vim.api.nvim_buf_set_lines(view.bufnr, 0, -1, false, lines)
  vim.bo[view.bufnr].modifiable = false
  vim.api.nvim_buf_clear_namespace(view.bufnr, namespace, 0, -1)
  for _, highlight in ipairs(highlights) do
    vim.api.nvim_buf_add_highlight(view.bufnr, namespace, highlight[4], highlight[1], highlight[2], highlight[3])
  end
  view.line_nodes = line_nodes

  local target_line = HEADER_LINES + 1
  if current_id then
    for row, node in ipairs(line_nodes) do
      if node.id == current_id then
        target_line = HEADER_LINES + row
        break
      end
    end
  end
  target_line = math.min(math.max(1, target_line), #lines)
  vim.api.nvim_win_set_cursor(winid, { target_line, 0 })
end

local function render()
  if not valid_buffer() then
    return
  end
  local winid = find_window()
  if not winid then
    return
  end

  local old_line = vim.api.nvim_win_get_cursor(winid)[1]
  local old_node = view.line_nodes[old_line - HEADER_LINES]
  local current_id = old_node and old_node.id or nil
  local lines, line_nodes, highlights = model.render(view)
  apply_render(winid, lines, line_nodes, highlights, current_id)
end

local function selection_snapshot()
  local items = model.selected_items(view)
  return {
    count = #items,
    items = items,
  }
end

local function sync_selection()
  state.set_test_selection(selection_snapshot())
end

function M.selected_tests()
  return vim.deepcopy(model.selected_items(view))
end

function M.selection_summary()
  return vim.deepcopy(selection_snapshot())
end

function M.context()
  return test_context.snapshot(view.result, {
    items = view.items,
    selected = selection_snapshot(),
  })
end

function M.select_all()
  for _, item in ipairs(view.items) do
    if item.isEnabled ~= false then
      view.selected[model.item_key(item)] = true
    end
  end
  sync_selection()
  render()
end

function M.clear_selection()
  view.selected = {}
  sync_selection()
  render()
end

local function current_node()
  local winid = find_window()
  if not winid then
    return nil
  end
  local row = vim.api.nvim_win_get_cursor(winid)[1] - HEADER_LINES
  return view.line_nodes[row]
end

local function set_node_selection(node, value)
  if node.kind == "test" then
    if node.item.isEnabled ~= false then
      view.selected[node.id] = value
    end
    return
  end
  for _, leaf in ipairs(model.leaf_nodes(node, {})) do
    if leaf.item.isEnabled ~= false then
      view.selected[leaf.id] = value
    end
  end
end

function M.toggle_current()
  local node = current_node()
  if not node then
    return
  end
  local selection = model.node_selection(node, view)
  set_node_selection(node, selection ~= model.icons.checked)
  sync_selection()
  render()
end

function M.toggle_current_node()
  local node = current_node()
  if not node or node.kind == "test" or #node.children == 0 then
    return
  end
  view.collapsed[node.id] = not view.collapsed[node.id]
  render()
end

function M.toggle_all_nodes()
  local should_collapse = false
  for _, node in ipairs(view.line_nodes) do
    if node.kind ~= "test" and not view.collapsed[node.id] then
      should_collapse = true
      break
    end
  end

  local function set_collapsed(node)
    if node.kind ~= "test" then
      view.collapsed[node.id] = should_collapse
    end
    for _, child in ipairs(node.children) do
      set_collapsed(child)
    end
  end
  if view.root then
    set_collapsed(view.root)
  end
  render()
end

local function apply_run_result(summary, err, active_ids)
  if (summary and summary.stale) or (err and err.stale) then
    return
  end
  local raw = summary and summary.result
  if err then
    for _, key in ipairs(active_ids) do
      view.statuses[key] = "error"
    end
  else
    for _, item in ipairs(test.result_items(raw)) do
      if type(item) == "table" then
        local identifier = item.testIdentifier or item.identifier or item.id or item.testID
        local key = model.find_test_key(view, item.targetName or item.target, identifier)
        if key then
          local status = model.normalize_status(item.state or item.status or item.outcome or item.result)
          if type(item.errorMessages) == "table" and #item.errorMessages > 0 then
            status = "failed"
          end
          view.statuses[key] = status
        end
      end
    end
    for _, key in ipairs(active_ids) do
      if view.statuses[key] == "running" then
        view.statuses[key] = "not_executed"
      end
    end
  end
  render()
end

local function begin_run(items)
  local active_ids = {}
  for _, item in ipairs(items) do
    local key = model.item_key(item)
    view.statuses[key] = "running"
    table.insert(active_ids, key)
  end
  render()
  return active_ids
end

function M.run_selected(callback)
  callback = callback or function() end
  local items = model.selected_items(view)
  if #items == 0 then
    notify.warn("no tests selected")
    callback(nil, { message = "no tests selected" })
    return
  end

  local active_ids = begin_run(items)
  test.some(items, function(result, err)
    apply_run_result(result, err, active_ids)
    callback(result, err)
  end)
end

function M.run_all(callback)
  callback = callback or function() end
  local items = {}
  for _, item in ipairs(view.items) do
    if item.isEnabled ~= false then
      table.insert(items, item)
    end
  end
  if #items == 0 then
    notify.warn("no enabled tests found")
    callback(nil, { message = "no enabled tests found" })
    return
  end

  local active_ids = begin_run(items)
  test.all(function(result, err)
    apply_run_result(result, err, active_ids)
    callback(result, err)
  end)
end

function M.open_current_test()
  local node = current_node()
  if not node or node.kind ~= "test" then
    return
  end
  local path = node.item.filePath
  local line = tonumber(node.item.lineNumber)
  if not path or path == "" then
    notify.warn("source location unavailable for " .. node.name)
    return
  end
  local inside, absolute_path = workspace.path_in_project(path)
  path = inside and absolute_path or nil
  local uv = vim.uv or vim.loop
  local stat = path and uv and uv.fs_stat(path) or nil
  if not path or not stat or stat.type ~= "file" then
    notify.warn("source location is not a readable local file for " .. node.name)
    return
  end

  local explorer_win = find_window()
  if explorer_win then
    vim.api.nvim_set_current_win(explorer_win)
    vim.cmd("wincmd p")
  end
  vim.cmd("edit " .. vim.fn.fnameescape(path))
  if line then
    vim.api.nvim_win_set_cursor(0, { math.max(1, line), 0 })
  end
end

function M.jump_to_status(target, next)
  local winid = find_window()
  if not winid then
    return
  end
  local current = vim.api.nvim_win_get_cursor(winid)[1] - HEADER_LINES
  local start = next and current + 1 or current - 1
  local count = #view.line_nodes
  for offset = 0, count - 1 do
    local index = ((start + (next and offset or -offset) - 1) % count) + 1
    local node = view.line_nodes[index]
    if node and node.kind == "test" and model.node_status(node, view) == target then
      vim.api.nvim_win_set_cursor(winid, { HEADER_LINES + index, 0 })
      return
    end
  end
  notify.info("no " .. target .. " tests")
end

function M.show_help()
  notify.info("Space select · Enter expand · Tab expand all · t run selected · r refresh · o open · q close")
end

local function finish_refresh(items, err, result)
  local waiters = refresh_waiters
  refresh_waiters = {}
  for _, callback in ipairs(waiters) do
    callback(items, err, result)
  end
end

local start_refresh

start_refresh = function()
  local generation = refresh_generation
  refreshing = true
  test.list(function(items, err, result)
    if generation ~= refresh_generation then
      return
    end
    if err then
      refreshing = false
      if err.stale then
        vim.schedule(function()
          if not refreshing and #refresh_waiters > 0 then
            start_refresh()
          end
        end)
        return
      end
      notify.error("could not retrieve test list: " .. mcp.error_message(err))
      finish_refresh(nil, err, result)
      return
    end
    refreshing = false
    model.rebuild(view, items, result and result.result or result)
    sync_selection()
    ensure_window()
    render()
    if #view.items == 0 then
      notify.warn("No tests found")
    else
      notify.info(#view.items .. " test" .. (#view.items == 1 and "" or "s") .. " available")
    end
    finish_refresh(view.items, nil, result)
  end)
end

function M.refresh(callback)
  table.insert(refresh_waiters, callback or function() end)
  if refreshing then
    return
  end
  start_refresh()
end

function M.open(callback)
  callback = callback or function() end
  local generation = refresh_generation
  workspace.require_selected(function(_, err)
    if generation ~= refresh_generation then
      callback(nil, refresh_closed_error())
      return
    end
    if err then
      callback(nil, err)
      return
    end
    M.refresh(callback)
  end)
end

local last_context_key = test_context.key(test_context.current())
local state_group = vim.api.nvim_create_augroup("XcodeTestExplorerState", { clear = true })
vim.api.nvim_create_autocmd("User", {
  group = state_group,
  pattern = "XcodeStateChanged",
  callback = function()
    local current_key = test_context.key(test_context.current())
    if last_context_key ~= nil and last_context_key ~= current_key then
      view.items = {}
      view.result = nil
      view.root = nil
      view.context_key = nil
      view.selected = {}
      view.statuses = {}
      view.collapsed = {}
      view.tests_by_key = {}
      view.line_nodes = {}
      if valid_buffer() then
        render()
        if not refreshing then
          vim.schedule(function()
            if M.is_open() and not refreshing then
              M.refresh()
            end
          end)
        end
      end
    end
    last_context_key = current_key
  end,
})

return M
