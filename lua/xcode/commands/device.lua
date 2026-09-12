local device = require("xcode.device")
local command_factory = require("xcode.commands.create")
local command_args = require("xcode.commands.args")

local M = {}

local create = command_factory.create

function M.setup()
  create("XcodeDeviceStartSession", function(args)
    local value = command_args.value(args)
    device.start_session({ device_identifier = value ~= "" and value or nil })
  end, { nargs = "?", desc = "Start a workspace-free Xcode device interaction session" })
  create("XcodeDeviceStartWorkspaceSession", function(args)
    local value = command_args.value(args)
    device.start_workspace_session({ device_identifier = value ~= "" and value or nil })
  end, { nargs = "?", desc = "Start an Xcode device interaction session" })
  create("XcodeDeviceInstallAndRun", function()
    device.install_and_run()
  end, {
    desc = "Build, install, and run through a device interaction session",
  })
  create("XcodeDeviceSynthesize", function(args)
    device.synthesize(args.args)
  end, { nargs = "*", desc = "Synthesize an Xcode device interaction" })
  create("XcodeDeviceScreenshot", function()
    device.screenshot()
  end, {
    desc = "Capture an Xcode device screenshot and hierarchy",
  })
  create("XcodeDeviceHierarchy", function()
    device.hierarchy()
  end, {
    desc = "Capture an Xcode device UI hierarchy",
  })
  create("XcodeDeviceEndSession", function()
    device.end_session()
  end, {
    desc = "End an Xcode device interaction session",
  })
end

return M
