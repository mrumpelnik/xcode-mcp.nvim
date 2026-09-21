local state = require("xcode.state")
local mcp = require("xcode.mcp")
local scratch = require("xcode.ui.scratch")

local M = {}
local STATUS_ID = "xcode.status"
local TEST_STATUS_ID = "xcode.test_status"

local function value(value, fallback)
  if value == nil or value == "" then
    return fallback
  end
  return tostring(value)
end

local function test_plan_value(status)
  if status.test_plan and status.test_plan ~= "" then
    return status.test_plan
  end
  if status.uses_test_plans == false then
    return "scheme test settings"
  end
  return "unknown"
end

local function progress_label(progress)
  if progress.message ~= nil and tostring(progress.message) ~= "" then
    return tostring(progress.message)
  end
  local labels = {
    BuildProject = "Building",
    RenderPreview = "Rendering preview",
    RunAllTests = "Running tests",
    RunSomeTests = "Running tests",
    RunProject = "Running",
  }
  return labels[progress.tool] or progress.tool or "Working"
end

function M.activity()
  local current = state.get().mcp_progress
  if current then
    return progress_label(current)
  end

  local operations = state.get().operations or {}
  local names = { "build", "test", "run", "preview", "device", "dap" }
  for _, name in ipairs(names) do
    local operation = operations[name]
    if operation then
      local phase = operation.phase or "in progress"
      return name .. " · " .. phase
    end
  end
  return ""
end

local function connection_hint(error)
  local message = tostring(error or ""):lower()
  if message:find("approv", 1, true) or message:find("permission", 1, true) then
    return "approve the request in Xcode and retry"
  end
  if message:find("unavailable", 1, true) or message:find("not available", 1, true) then
    return "check Xcode 27 headless MCP and the selected toolchain"
  end
  if message:find("lost", 1, true) or message:find("closed", 1, true) then
    return "reconnect; an in-flight Xcode operation may still be running"
  end
  return "retry the connection or inspect xcrun mcp-server status"
end

function M.test_lines(status)
  status = status or state.status({ details = false })
  local tests = (status.test_total or 0) > 0
      and (status.test_enabled .. " enabled / " .. status.test_total .. " listed")
    or "unknown"
  local last_tests = status.last_tests or {}
  local last_run = "unknown"
  if last_tests.passed ~= nil or last_tests.failed ~= nil then
    last_run = (last_tests.passed or 0) .. " passed / " .. (last_tests.failed or 0) .. " failed"
    if (last_tests.skipped or 0) > 0 then
      last_run = last_run .. " / " .. last_tests.skipped .. " skipped"
    end
    if (last_tests.not_run or 0) > 0 then
      last_run = last_run .. " / " .. last_tests.not_run .. " not run"
    end
  end
  return {
    "Test Plan    " .. test_plan_value(status),
    "Tests        " .. tests,
    "Selected     " .. tostring(status.test_selected or 0),
    "Last Test    " .. last_run,
  }
end

function M.lines(status)
  status = status or state.status({ details = false })
  local mcp_status = mcp.status()
  local connected = mcp_status.connected == true and "connected"
    or (mcp_status.connected == false and "disconnected" or "unknown")
  local workspace_name = status.workspace and vim.fn.fnamemodify(status.workspace, ":t") or "none"
  local lines = {
    "Xcode",
    string.rep("─", 32),
    "Workspace    " .. workspace_name,
    "Workspace ID " .. value(status.workspace_id, "none"),
    "Scheme       " .. value(status.scheme, "none"),
    "Destination  " .. value(status.destination, "none"),
  }
  vim.list_extend(lines, M.test_lines(status))
  vim.list_extend(lines, {
    "Build        "
      .. (
        status.building and "building"
        or (status.last_build and (status.last_build.success and "✓" or "failed") or "unknown")
      ),
    "Run          " .. (status.running and "running" or "stopped"),
    "MCP          " .. connected,
    "Tools        " .. tostring(#(mcp_status.tools or {})) .. " discovered",
  })
  for name, operation in pairs(status.operations or {}) do
    local label = string.format("%s #%s", name, tostring(operation.id or "?"))
    local phase = operation.phase or "in progress"
    if operation.error and phase == "uncertain" then
      phase = phase .. " — " .. tostring(operation.error)
    end
    table.insert(lines, string.format("%-12s %s", label, phase))
  end
  if mcp_status.transport_error then
    table.insert(lines, "MCP error    " .. mcp.error_message(mcp_status.transport_error))
    table.insert(lines, "Next step    " .. connection_hint(mcp.error_message(mcp_status.transport_error)))
  elseif mcp_status.last_error then
    table.insert(lines, "MCP error    " .. mcp.error_message(mcp_status.last_error))
  elseif mcp_status.connected == false then
    table.insert(lines, "Next step    Reconnect with :XcodeMCPConnect.")
  end
  return lines
end

function M.show()
  local status = state.status({ details = false })
  scratch.open(STATUS_ID, "Xcode Status", M.lines(status), { filetype = "xcode-status" })
  return status
end

function M.show_test()
  local status = state.status({ details = false })
  scratch.open(TEST_STATUS_ID, "Xcode Test Status", M.test_lines(status), { filetype = "xcode-test-status" })
  return status
end

function M.toggle()
  return scratch.toggle(STATUS_ID, M.show)
end

function M.toggle_test()
  return scratch.toggle(TEST_STATUS_ID, M.show_test)
end

return M
