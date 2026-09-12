local config = require("xcode.config")

local M = {
  name = "xcode_lldb",
}

local function developer_dir(options)
  if options and options.developer_dir and options.developer_dir ~= "" then
    return options.developer_dir
  end
  if vim.env.DEVELOPER_DIR and vim.env.DEVELOPER_DIR ~= "" then
    return vim.env.DEVELOPER_DIR
  end

  local configured_dir = config.get().developer_dir
  if configured_dir and configured_dir ~= "" then
    return configured_dir
  end
  return nil
end

local function lldb_dap_path(options)
  local configured_dir = developer_dir(options)
  if configured_dir then
    local candidate = vim.fs.joinpath(configured_dir, "usr", "bin", "lldb-dap")
    return vim.fn.executable(candidate) == 1 and candidate or nil
  end

  local ok, paths = pcall(vim.fn.systemlist, { "xcrun", "--find", "lldb-dap" })
  local shell_error = vim.v.shell_error
  if ok and shell_error == 0 and type(paths) == "table" then
    local path = vim.trim(paths[1] or "")
    if path ~= "" and vim.fn.executable(path) == 1 then
      return path
    end
  end

  local path = vim.fn.exepath("lldb-dap")
  if path ~= "" and vim.fn.executable(path) == 1 then
    return path
  end
  return nil
end

function M.available(options)
  if not pcall(require, "dap") then
    return false, "nvim-dap is not installed"
  end
  local path = lldb_dap_path(options)
  if not path then
    return false, "Xcode lldb-dap is not available in the selected toolchain"
  end
  return true, path
end

function M.setup(options)
  options = options or {}
  local available, path_or_error = M.available(options)
  if not available then
    return nil, path_or_error
  end

  local dap = require("dap")
  local path = path_or_error
  dap.adapters[M.name] = {
    type = "executable",
    command = path,
    name = "Xcode LLDB",
    options = {
      -- Device attach can take longer than the default nvim-dap warning
      -- window while Xcode establishes its Core Device connection.
      initialize_timeout_sec = tonumber(options.initialize_timeout_sec) or 30,
      disconnect_timeout_sec = tonumber(options.disconnect_timeout_sec) or 5,
    },
  }
  return path, nil
end

return M
