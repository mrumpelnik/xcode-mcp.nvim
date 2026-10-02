local config = require("xcode.config")
local notify = require("xcode.ui.notify")
local util = require("xcode.util")

local M = {}

local function contains_path(path, root)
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

local function sourcekit_client(client)
  return client.name == "sourcekit" or client.name == "sourcekit-lsp"
end

local function client_matches_root(client, project_root)
  local target_root = util.canonical_path(project_root)
  if not target_root then
    return false
  end

  local roots = {}
  if client.config then
    table.insert(roots, client.config.root_dir)
  end
  table.insert(roots, client.root_dir)

  for _, root in ipairs(roots) do
    root = util.canonical_path(root)
    if root and (contains_path(target_root, root) or contains_path(root, target_root)) then
      return true
    end
  end

  for bufnr in pairs(client.attached_buffers or {}) do
    if vim.api.nvim_buf_is_valid(bufnr) then
      local filename = util.canonical_path(vim.api.nvim_buf_get_name(bufnr))
      if contains_path(filename, target_root) then
        return true
      end
    end
  end

  return false
end

local function matching_clients(project_root)
  local clients = {}
  for _, client in ipairs(vim.lsp.get_clients()) do
    if sourcekit_client(client) and client_matches_root(client, project_root) then
      table.insert(clients, client)
    end
  end
  return clients
end

local function restart_client(client)
  if type(client.stop) ~= "function" or type(vim.lsp.start) ~= "function" then
    return false, "this Neovim version has no project-scoped LSP restart API"
  end

  local buffers = {}
  for bufnr in pairs(client.attached_buffers or {}) do
    if vim.api.nvim_buf_is_valid(bufnr) then
      table.insert(buffers, bufnr)
    end
  end
  if #buffers == 0 then
    return false, "SourceKit-LSP has no attached buffers to restart"
  end

  local client_config = vim.deepcopy(client.config or {})
  client_config.name = client_config.name or client.name
  client_config.root_dir = client_config.root_dir or client.root_dir
  if type(client_config.cmd) ~= "table" and type(client_config.cmd) ~= "function" then
    return false, "SourceKit-LSP has no reusable client configuration"
  end

  local first_buffer = table.remove(buffers, 1)
  local started, client_id = pcall(vim.lsp.start, client_config, {
    bufnr = first_buffer,
    reuse_client = function()
      return false
    end,
    silent = true,
  })
  if not started or type(client_id) ~= "number" then
    return false, client_id or "could not start SourceKit-LSP"
  end

  local function stop_replacement()
    if type(vim.lsp.stop_client) == "function" then
      pcall(vim.lsp.stop_client, client_id, true)
      return
    end
    local replacement = type(vim.lsp.get_client_by_id) == "function" and vim.lsp.get_client_by_id(client_id) or nil
    if replacement and type(replacement.stop) == "function" then
      pcall(replacement.stop, replacement, true)
    end
  end

  for _, bufnr in ipairs(buffers) do
    local attached, attach_result = pcall(vim.lsp.buf_attach_client, bufnr, client_id)
    if not attached or attach_result == false then
      stop_replacement()
      return false, attached and "could not attach SourceKit-LSP to a project buffer" or attach_result
    end
  end

  -- Keep the old client attached until the replacement has been created and
  -- attached everywhere. A failed restart must not strand project buffers
  -- without SourceKit-LSP.
  local stopped, stop_error = pcall(client.stop, client, true)
  if not stopped or stop_error == false then
    stop_replacement()
    return false, stopped and "could not stop the previous SourceKit-LSP client" or stop_error
  end

  return true
end

function M.reload(project_root, reload_options)
  local options = config.get().build_server or {}
  reload_options = reload_options or {}
  if options.restart_sourcekit == false and reload_options.force ~= true then
    return { status = "disabled", restarted = 0 }
  end

  if not vim.lsp or type(vim.lsp.get_clients) ~= "function" then
    return {
      status = "unavailable",
      restarted = 0,
      error = "Neovim does not provide the LSP client API",
    }
  end

  local clients = matching_clients(project_root)
  if #clients == 0 then
    return { status = "skipped", reason = "no_sourcekit_clients", restarted = 0 }
  end

  local failures = {}
  local restarted = 0
  for _, client in ipairs(clients) do
    local ok, err = restart_client(client)
    if ok then
      restarted = restarted + 1
    else
      table.insert(failures, err or ("could not restart " .. client.name))
    end
  end

  if #failures > 0 then
    local message = "Could not reload SourceKit-LSP: " .. table.concat(failures, "; ")
    notify.warn(message)
    return {
      status = "failure",
      restarted = restarted,
      clients = #clients,
      error = message,
    }
  end

  return {
    status = "success",
    restarted = restarted,
    clients = #clients,
  }
end

return M
