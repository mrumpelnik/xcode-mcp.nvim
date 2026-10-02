local mcp = require("xcode.mcp")
local operations = require("xcode.operations")
local state = require("xcode.state")
local status = require("xcode.ui.status")
local notify = require("xcode.ui.notify")
local select = require("xcode.ui.select")
local command_factory = require("xcode.commands.create")
local command_args = require("xcode.commands.args")
local health = require("xcode.health")

local M = {}

local create = command_factory.create

local function uncertain_operations(name)
  local operations = {}
  for operation_name, operation in pairs(state.get().operations or {}) do
    if operation.uncertain == true or operation.phase == "uncertain" then
      if not name or name == "" or name == operation_name then
        table.insert(operations, vim.deepcopy(operation))
      end
    end
  end
  local build_guard = state.build_guard()
  if
    build_guard
    and (build_guard.uncertain == true or build_guard.phase == "uncertain")
    and (not name or name == "" or name == "build")
  then
    local already_listed = false
    for _, operation in ipairs(operations) do
      if operation.name == "build" and operation.id == build_guard.id then
        already_listed = true
        break
      end
    end
    if not already_listed then
      table.insert(operations, build_guard)
    end
  end
  table.sort(operations, function(left, right)
    return left.id < right.id
  end)
  return operations
end

local function reconcile_operation(args)
  local name = command_args.value(args)
  local uncertain = uncertain_operations(name ~= "" and name or nil)
  if #uncertain == 0 then
    notify.warn(name ~= "" and ("no uncertain Xcode operation named " .. name) or "no uncertain Xcode operations")
    return
  end

  local function reconcile(operation)
    if not args.bang then
      local answer = vim.fn.confirm(
        string.format("Clear local retry guard for %s #%d?", operation.name, operation.id),
        "&Yes\n&No",
        2
      )
      if answer ~= 1 then
        notify.info("Xcode operation reconciliation cancelled")
        return
      end
    end
    local ok, err = operations.reconcile(operation.name, operation.id)
    if not ok then
      notify.error(err.message)
      return
    end
    notify.info(string.format("Cleared local retry guard for %s #%d", operation.name, operation.id))
  end

  if #uncertain == 1 then
    reconcile(uncertain[1])
    return
  end
  select.select(uncertain, {
    prompt = "Reconcile Xcode operation",
    kind = "xcode-operation",
    format_item = function(operation)
      return string.format("%s #%d — %s", operation.name, operation.id, operation.error or "uncertain")
    end,
  }, function(operation)
    if operation then
      reconcile(operation)
    end
  end)
end

function M.setup()
  create("XcodeMCPConnect", function()
    mcp.connect(function(_, err)
      if err then
        notify.error("MCP connection failed: " .. mcp.error_message(err))
        return
      end
      notify.info("MCP connected")
    end)
  end, { desc = "Connect to Xcode MCP" })
  create("XcodeMCPDisconnect", function()
    mcp.disconnect(function(_, err)
      if err then
        notify.error("MCP disconnect failed: " .. mcp.error_message(err))
        return
      end
      notify.info("MCP disconnected")
    end)
  end, { desc = "Disconnect from Xcode MCP" })
  create("XcodeReconcileOperation", reconcile_operation, {
    nargs = "?",
    bang = true,
    desc = "Clear the local retry guard for an uncertain Xcode operation",
  })
  create("XcodeStatus", function()
    status.show()
  end, { desc = "Show Xcode workspace status" })
  create("XcodeToggleStatus", function()
    status.toggle()
  end, { desc = "Toggle Xcode workspace status" })
  create("XcodeHealth", function()
    health.show()
  end, { desc = "Check Xcode MCP service health" })
  create("XcodeToggleHealth", function()
    health.toggle()
  end, { desc = "Toggle Xcode MCP health" })
end

return M
