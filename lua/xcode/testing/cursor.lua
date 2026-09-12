local quickfix = require("xcode.ui.quickfix")
local util = require("xcode.util")

local M = {}

local function error_value(code, message, candidates)
  return {
    code = code,
    message = message,
    candidates = candidates,
  }
end

local function failure(code, message, candidates)
  return nil, error_value(code, message, candidates)
end

local function normalize_name(value)
  if value == nil then
    return nil
  end
  local name = tostring(value):gsub("^`", ""):gsub("`$", ""):gsub("%b()", ""):gsub(":.*$", ""):gsub("%s+$", "")
  return name ~= "" and name or nil
end

local function absolute_path(path)
  if type(path) ~= "string" or path == "" then
    return nil
  end
  if path:sub(1, 1) == "~" then
    path = vim.fn.expand(path)
  end
  return quickfix.absolute_path(path) or vim.fs.normalize(path)
end

local function source_path(item)
  if type(item) ~= "table" then
    return nil
  end
  return item.filePath or item.sourceFilePath or item.path
end

local function source_line(item)
  if type(item) ~= "table" then
    return nil
  end
  local line = item.lineNumber or item.line
  line = tonumber(line)
  return line and line > 0 and line or nil
end

local function declaration_name(line)
  if type(line) ~= "string" then
    return nil
  end
  line = line:gsub("//.*$", "")

  local name = line:match("%f[%a_]func%s+(`[^`]+`)") or line:match("%f[%a_]func%s+([%a_][%w_]*)")
  if name then
    return normalize_name(name)
  end

  name = line:match("^%s*[%+%-]%s*%([^)]*%)%s*([%a_][%w_]*)")
  return normalize_name(name)
end

local function brace_counts(line)
  local opens = 0
  local closes = 0
  local in_string = false
  local escaped = false
  local index = 1
  while index <= #line do
    local character = line:sub(index, index)
    local next_character = line:sub(index + 1, index + 1)
    if not in_string and character == "/" and next_character == "/" then
      break
    elseif character == '"' and not escaped then
      in_string = not in_string
    elseif not in_string and character == "{" then
      opens = opens + 1
    elseif not in_string and character == "}" then
      closes = closes + 1
    end
    if character == "\\" and not escaped then
      escaped = true
    else
      escaped = false
    end
    index = index + 1
  end
  return opens, closes
end

local function function_spans(buffer)
  if not vim.api.nvim_buf_is_valid(buffer) then
    return {}
  end
  local lines = vim.api.nvim_buf_get_lines(buffer, 0, -1, false)
  local spans = {}
  local pending
  local active = {}
  local depth = 0
  for index, line in ipairs(lines) do
    local name = declaration_name(line)
    if name then
      pending = { name = name, start = index }
    end

    local opens, closes = brace_counts(line)
    if pending and opens > 0 then
      table.insert(active, {
        name = pending.name,
        start = pending.start,
        body_depth = depth + 1,
      })
      pending = nil
    end

    depth = depth + opens - closes
    for active_index = #active, 1, -1 do
      local span = active[active_index]
      if depth < span.body_depth then
        span.finish = index
        table.insert(spans, span)
        table.remove(active, active_index)
      end
    end
  end
  return spans
end

local function function_names_at_cursor(buffer, row)
  local containing = {}
  for _, span in ipairs(function_spans(buffer)) do
    if row >= span.start and row <= span.finish then
      table.insert(containing, span)
    end
  end
  table.sort(containing, function(left, right)
    local left_size = left.finish - left.start
    local right_size = right.finish - right.start
    if left_size == right_size then
      return left.start > right.start
    end
    return left_size < right_size
  end)

  local names = {}
  for _, span in ipairs(containing) do
    table.insert(names, span.name)
  end
  return names
end

local function cursor_location(options)
  options = options or {}
  local buffer = options.buffer or 0
  if not vim.api.nvim_buf_is_valid(buffer) then
    return nil, nil, nil, error_value("no_source_file", "current buffer is not a file")
  end

  local path = options.path or vim.api.nvim_buf_get_name(buffer)
  if not path or path == "" then
    return nil, nil, buffer, error_value("no_source_file", "current buffer is not a file")
  end

  local row = tonumber(options.line)
  if not row then
    local window = options.window or 0
    local ok, cursor = pcall(vim.api.nvim_win_get_cursor, window)
    if not ok or type(cursor) ~= "table" then
      return nil, nil, buffer, error_value("no_cursor", "could not determine the current cursor position")
    end
    row = cursor[1]
  end
  return path, math.max(1, row), buffer, nil
end

local function identifier_name(item)
  local identifier = item and item.testIdentifier
  if type(identifier) ~= "string" then
    return nil
  end
  return normalize_name(identifier:match("([^/]+)$"))
end

local function item_matches_name(item, name)
  name = normalize_name(name)
  if not name then
    return false
  end
  return normalize_name(item.name) == name or identifier_name(item) == name
end

local function file_candidates(items, path, row)
  local path_cache = {}
  local function canonical_source(value)
    if type(value) ~= "string" or value == "" then
      return nil
    end
    if path_cache[value] == nil then
      path_cache[value] = util.canonical_path(absolute_path(value)) or false
    end
    return path_cache[value] ~= false and path_cache[value] or nil
  end

  local requested_path = canonical_source(path)
  local candidates = {}
  local located = {}
  local best_line
  for _, item in ipairs(items or {}) do
    if
      type(item) == "table"
      and item.testIdentifier
      and requested_path ~= nil
      and canonical_source(source_path(item)) == requested_path
    then
      table.insert(candidates, item)
      local line = source_line(item)
      if line and line <= row then
        if best_line == nil or line > best_line then
          best_line = line
          located = { item }
        elseif line == best_line then
          table.insert(located, item)
        end
      end
    end
  end
  return candidates, located
end

local function ambiguous(candidates)
  return failure("ambiguous_test", "multiple tests found at cursor", candidates)
end

function M.resolve(items, options)
  local path, row, buffer, location_err = cursor_location(options)
  if location_err then
    return nil, location_err
  end

  local candidates, located = file_candidates(items, path, row)
  if #candidates == 0 then
    return failure("no_test_at_cursor", "no test found at cursor")
  end

  local function_names = function_names_at_cursor(buffer, row)
  if #function_names > 0 then
    for _, function_name in ipairs(function_names) do
      local named = {}
      for _, item in ipairs(candidates) do
        if item_matches_name(item, function_name) then
          table.insert(named, item)
        end
      end
      if #named == 1 then
        return named[1], nil
      elseif #named > 1 then
        return ambiguous(named)
      end
    end
  end

  if #function_names == 0 then
    if #located == 1 then
      return located[1], nil
    elseif #located > 1 then
      return ambiguous(located)
    end
  end

  return failure("no_test_at_cursor", "no test found at cursor")
end

return M
