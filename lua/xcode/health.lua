local mcp = require("xcode.mcp")
local mcp_stdio = require("xcode.mcp.stdio")
local state = require("xcode.state")
local scratch = require("xcode.ui.scratch")
local notify = require("xcode.ui.notify")
local util = require("xcode.util")

local M = {}
local SCRATCH_ID = "xcode.health"

local function status_command()
  local command = { "xcrun", "mcp-server", "status" }
  local developer_dir = mcp_stdio.resolve_developer_dir(mcp.get_transport())
  if developer_dir ~= nil then
    command = { "env", "DEVELOPER_DIR=" .. tostring(developer_dir), unpack(command) }
  end
  return command, developer_dir
end

local function local_status(callback)
  local status = {
    command = "xcrun mcp-server status",
    exit_code = nil,
    stdout = nil,
    stderr = nil,
  }
  local _, developer_dir = status_command()
  local options = { text = true }
  if developer_dir ~= nil then
    options.env = util.inherited_environment({ DEVELOPER_DIR = developer_dir })
  end
  if type(vim.system) == "function" then
    vim.system({ "xcrun", "mcp-server", "status" }, options, function(result)
      status.exit_code = result.code
      status.stdout = result.stdout
      status.stderr = result.stderr
      vim.schedule(function()
        callback(status)
      end)
    end)
    return
  end

  local command = status_command()
  local output = vim.fn.system(command)
  status.exit_code = vim.v.shell_error
  status.stdout = output
  callback(status)
end

local function connection_hint(error)
  local message = tostring(error or ""):lower()
  if message:find("approv", 1, true) or message:find("permission", 1, true) then
    return "Approve the pending request in Xcode, then retry :XcodeMCPConnect."
  end
  if message:find("not available", 1, true) or message:find("unavailable", 1, true) then
    return "Check that Xcode 27 headless MCP is enabled and xcrun resolves the intended toolchain."
  end
  if message:find("lost", 1, true) or message:find("closed", 1, true) then
    return "Reconnect with :XcodeMCPConnect; an in-flight Xcode operation may still be running."
  end
  return "Retry the connection and inspect `xcrun mcp-server status` if it persists."
end

function M.lines(server_status, mcp_status)
  mcp_status = mcp_status or mcp.status()
  local project_status = state.status()
  local connected = mcp_status.connected
  local connection = connected == true and "connected" or (connected == false and "disconnected" or "unknown")
  local lines = {
    "Xcode Health",
    string.rep("─", 48),
    "MCP          " .. connection,
    "Workspace    " .. tostring(project_status.workspace or "none"),
    "Scheme       " .. tostring(project_status.scheme or "none"),
    "Destination  " .. tostring(project_status.destination or "none"),
    "Tools        " .. tostring(#(mcp_status.tools or {})) .. " discovered",
  }
  if mcp_status.transport_error then
    table.insert(lines, "MCP error    " .. mcp.error_message(mcp_status.transport_error))
    table.insert(lines, "Next step    " .. connection_hint(mcp.error_message(mcp_status.transport_error)))
  elseif mcp_status.last_error then
    table.insert(lines, "Last error   " .. mcp.error_message(mcp_status.last_error))
  elseif mcp_status.connected == false then
    table.insert(lines, "Next step    Reconnect with :XcodeMCPConnect.")
  elseif mcp_status.connected == nil then
    table.insert(lines, "Next step    Reconnect and use a transport that reports connection state.")
  end
  if server_status then
    table.insert(lines, "")
    table.insert(lines, "xcrun mcp-server status")
    table.insert(lines, "Exit code    " .. tostring(server_status.exit_code))
    for _, value in ipairs({ server_status.stdout, server_status.stderr }) do
      if value and vim.trim(value) ~= "" then
        for _, line in ipairs(vim.split(vim.trim(value), "\n", { plain = true })) do
          table.insert(lines, line)
        end
      end
    end
  end
  return lines
end

local function check_result(server_status)
  local mcp_status = mcp.status()
  local server_ok = server_status.exit_code == 0
  local client_connected = mcp_status.connected
  local last_error = mcp_status.last_error
  local transport_error = mcp_status.transport_error
  local result = {
    mcp = mcp_status,
    state = state.status(),
    server = server_status,
    server_ok = server_ok,
    client_connected = client_connected,
    last_error = last_error,
    transport_error = transport_error,
    ok = server_ok and client_connected == true,
  }
  local health_error
  if not result.ok then
    health_error = {
      message = not server_ok and "Xcode MCP server status is unhealthy"
        or client_connected == false and "Xcode MCP client is disconnected; reconnect with :XcodeMCPConnect"
        or client_connected == nil and "Xcode MCP client connection state is unknown; reconnect and verify the transport"
        or "Xcode MCP health check reported a problem",
      code = "health_check_failed",
      server = server_status,
      mcp = mcp_status,
      server_ok = server_ok,
      client_connected = client_connected,
      last_error = last_error,
      transport_error = transport_error,
    }
  end
  return result, health_error
end

local function native_check()
  local command, developer_dir = status_command()
  local output = vim.fn.system(command)
  local server_status = {
    command = "xcrun mcp-server status",
    exit_code = vim.v.shell_error,
    stdout = output,
    stderr = "",
  }
  local result = check_result(server_status)
  vim.health.start("xcode-mcp.nvim")
  if result.server_ok then
    vim.health.ok("Xcode MCP server is available")
  else
    vim.health.error("Xcode MCP server is unavailable; run `xcrun mcp-server status`")
  end
  if result.client_connected == true then
    vim.health.ok("MCP transport is connected")
  elseif result.client_connected == false then
    vim.health.warn("MCP transport is disconnected; use :XcodeMCPConnect")
  else
    vim.health.warn("MCP transport connection state is unknown")
  end
  if developer_dir ~= nil then
    vim.health.info("Using DEVELOPER_DIR=" .. tostring(developer_dir))
  end
end

function M.check(callback)
  if callback == nil then
    return native_check()
  end
  local_status(function(server_status)
    local result, health_error = check_result(server_status)
    callback(result, health_error)
  end)
end

function M.show(callback)
  callback = callback or function() end
  M.check(function(result, err)
    scratch.open(SCRATCH_ID, "Xcode Health", M.lines(result.server, result.mcp), { filetype = "xcode-health" })
    if err then
      notify.warn(err.message)
    else
      notify.info("Xcode MCP health check passed")
    end
    callback(result, err)
  end)
end

function M.toggle()
  return scratch.toggle(SCRATCH_ID, M.show)
end

return M
