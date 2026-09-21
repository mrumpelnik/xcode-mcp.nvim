local commands = require("xcode.commands")
local config = require("xcode.config")
local mcp = require("xcode.mcp")
local mcp_stdio = require("xcode.mcp.stdio")
local state = require("xcode.state")
local startup = require("xcode.startup")
local workspace = require("xcode.project.workspace")
local scheme = require("xcode.project.scheme")
local destination = require("xcode.project.destination")
local dap = require("xcode.dap")
local build = require("xcode.build")
local build_server = require("xcode.build.server")
local run = require("xcode.runtime.run")
local console = require("xcode.runtime.console")
local test = require("xcode.testing.test")
local test_explorer = require("xcode.test_explorer")
local test_plans = require("xcode.testing.plans")
local status = require("xcode.ui.status")
local targets = require("xcode.project.targets")
local preview = require("xcode.runtime.preview")
local diagnostics = require("xcode.diagnostics")
local device = require("xcode.device")
local health = require("xcode.health")
local actions = require("xcode.actions")

local M = {}

local function dap_options()
  local options = vim.deepcopy(config.get().dap or {})
  options.developer_dir = options.developer_dir or config.get().developer_dir
  return options
end

local function mcp_transport()
  if config.get().mcp ~= nil then
    return config.get().mcp
  end
  return mcp_stdio.new(config.get().mcp_stdio)
end

function M.setup(opts)
  config.setup(opts)
  mcp.set_transport(mcp_transport())
  commands.setup()
  dap.setup(dap_options())
  preview.setup()
  startup.setup(config.get().startup)
  return M
end

function M.set_mcp(transport)
  mcp.set_transport(transport)
end

function M.connect(callback)
  return mcp.connect(callback)
end

function M.disconnect(callback)
  return mcp.disconnect(callback)
end

function M.is_connected()
  return mcp.is_connected()
end

function M.call(tool, args, callback, options)
  return mcp.call(tool, args, callback, options)
end

function M.activity()
  return status.activity()
end

function M.open(path, callback)
  return workspace.open(path, callback)
end

function M.close(callback)
  return workspace.close(callback)
end

function M.select_scheme(callback)
  return scheme.select_scheme(callback)
end

function M.select_destination(callback)
  return destination.select_destination(callback)
end

function M.build(first, second)
  return build.build(first, second)
end

function M.build_for_testing(first, second)
  return build.build_for_testing(first, second)
end

function M.repeat_last_build(callback)
  return build.repeat_last(callback)
end

function M.build_log(callback)
  return build.log(callback)
end

function M.build_server_sync(callback)
  return build_server.sync({ force = true, reason = "manual" }, callback)
end

function M.build_server_status()
  return build_server.show_status()
end

function M.toggle_build_log()
  return build.toggle_log()
end

function M.errors(callback)
  return build.errors(callback)
end

function M.run(callback, opts)
  return run.run(callback, opts)
end

function M.stop(callback)
  return run.stop(callback)
end

function M.repeat_last_run(callback)
  return run.repeat_last(callback)
end

function M.dap_available()
  return dap.available(dap_options())
end

function M.console(callback, opts)
  return console.show(callback, opts)
end

function M.toggle_console(callback, opts)
  return console.toggle(callback, opts)
end

function M.targets(callback)
  return targets.show(callback)
end

function M.toggle_targets()
  return targets.toggle()
end

function M.tests(callback)
  return test_explorer.open(callback)
end

function M.test_explorer(callback)
  return test_explorer.open(callback)
end

function M.toggle_test_explorer()
  return test_explorer.toggle()
end

function M.test_plans(callback)
  return test_plans.show(callback)
end

function M.toggle_workspaces()
  return workspace.toggle()
end

function M.toggle_test_plans()
  return test_plans.toggle()
end

function M.select_test_plan(callback)
  return test_plans.select_test_plan(callback)
end

function M.switch_test_plan(value, callback)
  return test_plans.switch(value, callback)
end

function M.test_all(callback)
  if test_explorer.is_open() then
    return test_explorer.run_all(callback)
  end
  return test.all(callback)
end

function M.test(test_id, callback)
  return test.some(test_id, callback)
end

function M.test_selected(callback)
  if test_explorer.is_open() then
    return test_explorer.run_selected(callback)
  end
  return test_explorer.open(callback)
end

function M.test_at_cursor(callback)
  return test.at_cursor(callback)
end

function M.repeat_last_test(callback)
  return test.repeat_last(callback)
end

function M.search_tests(query, callback)
  return test.search(query, callback)
end

function M.complete_tests(arglead)
  return test.complete(arglead)
end

function M.preview(callback, opts)
  return preview.preview(callback, opts)
end

function M.refresh_preview(callback)
  return preview.refresh_last(callback)
end

function M.refresh_code_issues(first, second, third)
  return diagnostics.refresh(first, second, third)
end

function M.device_session(first, second)
  return device.start(first, second)
end

function M.device_start_session(first, second)
  return device.start_session(first, second)
end

function M.device_start_workspace_session(first, second)
  return device.start_workspace_session(first, second)
end

function M.device_install_and_run(first, second)
  return device.install_and_run(first, second)
end

function M.device_synthesize(first, second, third)
  return device.synthesize(first, second, third)
end

function M.device_end_session(first, second)
  return device.end_session(first, second)
end

function M.device_screenshot(first, second)
  return device.screenshot(first, second)
end

function M.device_hierarchy(first, second)
  return device.hierarchy(first, second)
end

function M.health(callback)
  return health.show(callback)
end

function M.actions()
  return actions.list()
end

function M.action(id, ...)
  return actions.run(id, ...)
end

function M.reconcile_operation(name, operation_id)
  return state.reconcile_operation(name, operation_id)
end

function M.status(options)
  if type(options) == "boolean" then
    options = { details = options }
  elseif type(options) == "table" then
    options = vim.deepcopy(options)
  else
    options = {}
  end
  if options.details == nil then
    options.details = false
  end
  return vim.tbl_extend("force", state.status(options), { mcp = mcp.status() })
end

function M.test_status()
  return status.show_test()
end

function M.toggle_status()
  return status.toggle()
end

function M.toggle_test_status()
  return status.toggle_test()
end

function M.refresh_capabilities(callback)
  return mcp.refresh_capabilities(callback)
end

return M
