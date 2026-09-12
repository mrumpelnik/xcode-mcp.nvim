local M = {}

local inherited_environment_names = {
  "DEVELOPER_DIR",
  "HOME",
  "LANG",
  "LC_ALL",
  "LC_CTYPE",
  "LOGNAME",
  "MCP_XCODE_PID",
  "MCP_XCODE_SESSION_ID",
  "PATH",
  "TMPDIR",
  "USER",
}

local error_keys = { "message", "error", "reason", "description", "details", "raw", "data" }

function M.normalize_path(path, base)
  if type(path) ~= "string" or path == "" then
    return nil
  end
  if path:sub(1, 1) == "~" then
    path = vim.fn.expand(path)
  elseif path:sub(1, 1) ~= "/" then
    path = vim.fs.joinpath(base or vim.fn.getcwd(), path)
  end
  return vim.fs.normalize(vim.fn.fnamemodify(path, ":p"))
end

function M.canonical_path(path, base)
  local normalized = M.normalize_path(path, base)
  if not normalized then
    return nil
  end

  local uv = vim.uv or vim.loop
  if uv and type(uv.fs_realpath) == "function" then
    local realpath = uv.fs_realpath(normalized)
    if realpath then
      return realpath
    end
  end
  if type(vim.fn.resolve) == "function" then
    local resolved = vim.fn.resolve(normalized)
    if type(resolved) == "string" and resolved ~= "" then
      return resolved
    end
  end
  return normalized
end

function M.same_path(left, right, base)
  left = M.canonical_path(left, base)
  right = M.canonical_path(right, base)
  return left ~= nil and left == right
end

local function path_is_within(path, root)
  if not path or not root then
    return false
  end
  if path == root then
    return true
  end
  if root == "/" then
    return path:sub(1, 1) == "/"
  end
  return path:sub(1, #root + 1) == root .. "/"
end

M.path_is_within = path_is_within

function M.validated_path(path, base)
  if type(path) ~= "string" or path == "" then
    return nil, nil
  end
  if path:find("[%z%c]") or path:match("^[%a][%w+.-]*://") or path:sub(1, 1) == "-" then
    return nil, nil
  end

  local normalized = M.normalize_path(path, base or vim.fn.getcwd())
  local canonical = M.canonical_path(normalized)
  if not normalized or not canonical then
    return nil, nil
  end
  return normalized, canonical
end

function M.inherited_environment(overrides)
  local environment = {}
  for _, name in ipairs(inherited_environment_names) do
    local value = vim.env[name]
    if value and value ~= "" then
      environment[name] = value
    end
  end
  for name, value in pairs(overrides or {}) do
    if value ~= nil then
      environment[name] = tostring(value)
    end
  end
  return next(environment) and environment or nil
end

local function error_message(err, fallback, seen)
  if type(err) == "string" then
    return err
  end
  if type(err) ~= "table" then
    return tostring(err or fallback)
  end

  seen = seen or {}
  if seen[err] then
    return fallback
  end
  seen[err] = true

  if type(err.content) == "table" then
    for _, block in ipairs(err.content) do
      local text = type(block) == "table" and block.text or nil
      if type(text) == "string" and text ~= "" then
        local ok, decoded = pcall(vim.json.decode, text)
        if ok and type(decoded) == "table" then
          local message = error_message(decoded, fallback, seen)
          if message ~= "" and message ~= fallback then
            return message
          end
        end
        return text
      end
    end
  end

  for _, key in ipairs(error_keys) do
    local value = err[key]
    if value ~= nil and value ~= err then
      local message = error_message(value, fallback, seen)
      if message ~= "" and message ~= fallback then
        return message
      end
    end
  end

  local ok, inspected = pcall(vim.inspect, err)
  if ok and inspected ~= "" then
    return inspected
  end
  return fallback
end

function M.error_message(err, fallback)
  return error_message(err, fallback or "unknown error")
end

-- Normalize the common options/callback calling convention used by public
-- asynchronous helpers. Specialized APIs can layer their positional parsing
-- on top of this helper.
function M.normalize_call(first, second)
  if type(first) == "function" then
    return type(second) == "table" and second or {}, first
  end
  return type(first) == "table" and first or {}, type(second) == "function" and second or function() end
end

function M.first(value, keys)
  if type(value) ~= "table" then
    return nil
  end
  for _, key in ipairs(keys) do
    if value[key] ~= nil then
      return value[key]
    end
  end
  return nil
end

function M.list(value, keys)
  if type(value) ~= "table" then
    return {}
  end

  if vim.islist(value) then
    return value
  end

  if keys then
    local found
    for _, key in ipairs(keys) do
      if type(value[key]) == "table" then
        value = value[key]
        found = true
        break
      end
    end
    if not found then
      return {}
    end
  end

  if vim.islist(value) then
    return value
  end
  return vim.tbl_values(value)
end

return M
