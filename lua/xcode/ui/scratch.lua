local M = {}

local function find_window(bufnr)
  local current = vim.api.nvim_get_current_win()
  if vim.api.nvim_win_is_valid(current) and vim.api.nvim_win_get_buf(current) == bufnr then
    return current
  end

  for _, winid in ipairs(vim.api.nvim_list_wins()) do
    if vim.api.nvim_win_get_buf(winid) == bufnr then
      return winid
    end
  end

  return nil
end

local function set_options(bufnr, filetype)
  vim.bo[bufnr].buftype = "nofile"
  vim.bo[bufnr].bufhidden = "wipe"
  vim.bo[bufnr].swapfile = false
  vim.bo[bufnr].buflisted = false
  vim.bo[bufnr].modifiable = false
  if filetype then
    vim.bo[bufnr].filetype = filetype
  end
end

function M.find(id)
  for _, bufnr in ipairs(vim.api.nvim_list_bufs()) do
    if vim.api.nvim_buf_is_valid(bufnr) and vim.b[bufnr].xcode_scratch_id == id then
      return bufnr
    end
  end
  return nil
end

function M.is_open(id)
  local bufnr = M.find(id)
  return bufnr ~= nil and find_window(bufnr) ~= nil
end

function M.update(id, lines, opts)
  opts = opts or {}
  local bufnr = M.find(id)
  if not bufnr then
    return nil
  end

  set_options(bufnr, opts.filetype)
  vim.bo[bufnr].modifiable = true
  vim.api.nvim_buf_set_lines(bufnr, 0, -1, false, lines or {})
  vim.bo[bufnr].modifiable = opts.modifiable == true

  local winid = find_window(bufnr)
  if winid then
    if opts.auto_scroll then
      vim.api.nvim_win_set_cursor(winid, { math.max(1, vim.api.nvim_buf_line_count(bufnr)), 0 })
    end
    if opts.cursorline ~= nil then
      vim.wo[winid].cursorline = opts.cursorline
    end
  end

  return bufnr, winid
end

function M.open(id, title, lines, opts)
  opts = opts or {}
  local bufnr = M.find(id)
  local winid = bufnr and find_window(bufnr) or nil

  if not winid then
    vim.cmd("botright new")
    winid = vim.api.nvim_get_current_win()
    if bufnr then
      vim.api.nvim_win_set_buf(winid, bufnr)
    else
      bufnr = vim.api.nvim_get_current_buf()
      vim.b[bufnr].xcode_scratch_id = id
    end
  end

  pcall(vim.api.nvim_buf_set_name, bufnr, title)
  local keymap_opts = { buffer = bufnr, silent = true, nowait = true }
  vim.keymap.set("n", "q", function()
    M.close(id)
  end, keymap_opts)
  M.update(id, lines, opts)
  return bufnr, winid
end

function M.close(id)
  local bufnr = M.find(id)
  if not bufnr then
    return false
  end

  local windows = {}
  for _, winid in ipairs(vim.api.nvim_list_wins()) do
    if vim.api.nvim_win_get_buf(winid) == bufnr then
      table.insert(windows, winid)
    end
  end

  if #windows == 0 then
    pcall(vim.api.nvim_buf_delete, bufnr, { force = true })
    return true
  end

  for _, winid in ipairs(windows) do
    if vim.api.nvim_win_is_valid(winid) then
      if #vim.api.nvim_list_wins() > 1 then
        pcall(vim.api.nvim_win_close, winid, true)
      else
        pcall(vim.api.nvim_buf_delete, bufnr, { force = true })
      end
    end
  end

  if vim.api.nvim_buf_is_valid(bufnr) and not find_window(bufnr) then
    pcall(vim.api.nvim_buf_delete, bufnr, { force = true })
  end
  return true
end

function M.toggle(id, open_callback)
  if M.is_open(id) then
    return M.close(id)
  end
  if open_callback then
    return open_callback()
  end
  return nil
end

function M.lines(value)
  if type(value) == "string" then
    return vim.split(value, "\n", { plain = true })
  end
  if type(value) == "table" then
    local lines = {}
    for _, item in ipairs(value) do
      if type(item) == "string" then
        table.insert(lines, item)
      else
        table.insert(lines, vim.inspect(item))
      end
    end
    return lines
  end
  return {}
end

return M
