local mcp = require("xcode.mcp")
local state = require("xcode.state")

local M = {}

local function module_call(module_name, method_name)
  return function(...)
    return require(module_name)[method_name](...)
  end
end

local function workspace_open_action(...)
  local workspace = require("xcode.project.workspace")
  local first = select(1, ...)
  if type(first) == "function" then
    return workspace.open(nil, first)
  end
  return workspace.open(...)
end

local definitions = {
  {
    id = "workspace.open",
    description = "Open or select an Xcode workspace",
    category = "workspace",
    callback = workspace_open_action,
    tools = { "XcodeListWorkspaces", "XcodeOpenWorkspace" },
    available = function()
      return true
    end,
  },
  {
    id = "workspace.close",
    description = "Close the selected Xcode workspace",
    category = "workspace",
    callback = module_call("xcode.project.workspace", "close"),
    tools = { "XcodeCloseWorkspace" },
    available = function()
      return state.get().workspace ~= nil
    end,
  },
  {
    id = "scheme.select",
    description = "Select the active Xcode scheme",
    category = "workspace",
    callback = module_call("xcode.project.scheme", "select_scheme"),
    tools = { "XcodeListSchemes", "XcodeSwitchScheme" },
    available = function()
      return state.get().workspace ~= nil
    end,
  },
  {
    id = "destination.select",
    description = "Select the active Xcode run destination",
    category = "workspace",
    callback = module_call("xcode.project.destination", "select_destination"),
    tools = { "XcodeListRunDestinations", "XcodeSwitchRunDestination" },
    available = function()
      return state.get().workspace ~= nil
    end,
  },
  {
    id = "build.run",
    description = "Build the active Xcode scheme",
    category = "build",
    callback = module_call("xcode.build", "build"),
    tools = { "BuildProject" },
    available = function()
      return state.get().workspace ~= nil
    end,
  },
  {
    id = "build.for_testing",
    description = "Build the active Xcode scheme for testing",
    category = "build",
    callback = module_call("xcode.build", "build_for_testing"),
    tools = { "BuildProject" },
    available = function()
      return state.get().workspace ~= nil
    end,
  },
  {
    id = "build.repeat",
    description = "Repeat the last build in the selected context",
    category = "build",
    callback = module_call("xcode.build", "repeat_last"),
    tools = { "BuildProject" },
    available = function()
      return state.get().last_build ~= nil
    end,
  },
  {
    id = "run.start",
    description = "Run the active Xcode scheme",
    category = "run",
    callback = module_call("xcode.runtime.run", "run"),
    tools = { "RunProject" },
    available = function()
      return state.get().workspace ~= nil
    end,
  },
  {
    id = "run.stop",
    description = "Stop the plugin-owned Xcode run",
    category = "run",
    callback = module_call("xcode.runtime.run", "stop"),
    tools = { "StopProject" },
    available = function()
      return state.get().workspace ~= nil
    end,
  },
  {
    id = "run.repeat",
    description = "Repeat the last run in the selected context",
    category = "run",
    callback = module_call("xcode.runtime.run", "repeat_last"),
    tools = { "RunProject" },
    available = function()
      return state.get().last_run ~= nil
    end,
  },
  {
    id = "console.show",
    description = "Show the active Xcode console output",
    category = "run",
    callback = module_call("xcode.runtime.console", "show"),
    tools = { "GetConsoleOutput" },
    available = function()
      return state.get().workspace ~= nil
    end,
  },
  {
    id = "test.all",
    description = "Run all enabled Xcode tests",
    category = "test",
    callback = module_call("xcode.testing.test", "all"),
    tools = { "XcodeListTestPlans", "RunAllTests" },
    available = function()
      return state.get().workspace ~= nil
    end,
  },
  {
    id = "test.repeat",
    description = "Repeat the last Xcode test run",
    category = "test",
    callback = module_call("xcode.testing.test", "repeat_last"),
    tools = { "XcodeListTestPlans", "RunAllTests", "RunSomeTests" },
    available = function()
      local last = state.get().last_test_run
      return last ~= nil and last.completed == true and (last.context == nil or state.matches_context(last.context))
    end,
  },
  {
    id = "test.cursor",
    description = "Run the Xcode test at the cursor",
    category = "test",
    callback = module_call("xcode.testing.test", "at_cursor"),
    tools = { "XcodeListTestPlans", "GetTestList", "RunSomeTests" },
    available = function()
      return state.get().workspace ~= nil
    end,
  },
  {
    id = "preview.render",
    description = "Render the SwiftUI preview in the current buffer",
    category = "preview",
    callback = module_call("xcode.runtime.preview", "preview"),
    tools = { "RenderPreview" },
    available = function()
      return state.get().workspace ~= nil
    end,
  },
  {
    id = "preview.refresh",
    description = "Refresh the last SwiftUI preview",
    category = "preview",
    callback = module_call("xcode.runtime.preview", "refresh_last"),
    tools = { "RenderPreview" },
    available = function()
      return state.get().last_preview ~= nil
    end,
  },
  {
    id = "diagnostics.refresh",
    description = "Refresh compiler issues for the current file",
    category = "diagnostics",
    callback = module_call("xcode.diagnostics", "refresh"),
    tools = { "XcodeRefreshCodeIssuesInFile" },
    available = function()
      return state.get().workspace ~= nil
    end,
  },
  {
    id = "device.inspect",
    description = "Capture a device screenshot and UI hierarchy",
    category = "device",
    callback = module_call("xcode.device", "inspect"),
    tools = {
      "DeviceInteractionStartWorkspaceSession",
      "DeviceInteractionSynthesize",
      "DeviceInteractionEndSession",
    },
    available = function()
      return state.get().workspace ~= nil
    end,
  },
  {
    id = "device.start",
    description = "Start an Xcode device interaction session",
    category = "device",
    callback = module_call("xcode.device", "start"),
    tools = { "DeviceInteractionStartWorkspaceSession" },
    available = function()
      return state.get().workspace ~= nil
    end,
  },
  {
    id = "device.end",
    description = "End the active Xcode device interaction session",
    category = "device",
    callback = module_call("xcode.device", "end_session"),
    tools = { "DeviceInteractionEndSession" },
    available = function()
      local session = state.get().last_device
      return session ~= nil and session.ended ~= true and session.session_key ~= nil
    end,
  },
}

local by_id = {}
for _, definition in ipairs(definitions) do
  -- `tools` is the single source of truth. Keep `tool` as derived metadata
  -- for consumers that use the primary tool name for display or logging.
  definition.tool = definition.tools and definition.tools[1] or nil
  by_id[definition.id] = definition
end

function M.list()
  local result = {}
  for _, definition in ipairs(definitions) do
    table.insert(result, definition)
  end
  return result
end

M.all = M.list

function M.get(id)
  return by_id[id]
end

function M.is_available(id)
  local definition = by_id[id]
  if not definition then
    return false, "unknown Xcode action: " .. tostring(id)
  end
  local required = definition.tools
  if type(required) ~= "table" and definition.tool then
    required = { definition.tool }
  end
  for _, tool in ipairs(required or {}) do
    -- Capability discovery is intentionally optimistic until tools/list (or
    -- explicit transport metadata) has completed. Once discovered, every
    -- capability required by a composite action must be present.
    if mcp.capability_status(tool) == "unsupported" then
      return false, tool .. " is not available in this Xcode version"
    end
  end
  local ok, available = pcall(definition.available or function()
    return true
  end)
  if not ok then
    return false, tostring(available)
  end
  return available ~= false, available == false and "action is not available in the current context" or nil
end

M.available = M.is_available

function M.run(id, ...)
  local definition = by_id[id]
  if not definition then
    return nil, { message = "unknown Xcode action: " .. tostring(id), code = "unknown_action" }
  end
  local available, reason = M.is_available(id)
  if not available then
    return nil, { message = reason, code = "action_unavailable" }
  end
  return definition.callback(...)
end

return M
