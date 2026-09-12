local destination = require("xcode.project.destination")
local scheme = require("xcode.project.scheme")
local targets = require("xcode.project.targets")
local workspace = require("xcode.project.workspace")
local notify = require("xcode.ui.notify")
local command_factory = require("xcode.commands.create")
local command_args = require("xcode.commands.args")

local M = {}

local create = command_factory.create
local create_many = command_factory.create_many

function M.setup()
  create("XcodeOpenWorkspace", function(args)
    local value = command_args.value(args)
    workspace.open(value ~= "" and value or nil)
  end, { nargs = "?", complete = workspace.complete, desc = "Open an Xcode workspace through MCP" })
  create("XcodeSelectWorkspace", function()
    workspace.open()
  end, { desc = "Select an Xcode workspace" })
  create("XcodeCloseWorkspace", function()
    workspace.close()
  end, { desc = "Close the selected Xcode workspace" })
  create_many({ "XcodeListSchemes", "XcodeSelectScheme" }, function()
    scheme.select_scheme()
  end, {
    desc = "Select the active Xcode scheme",
  })
  create("XcodeSwitchScheme", function(args)
    local value = command_args.value(args)
    if value == "" then
      scheme.select_scheme()
    else
      scheme.switch(value)
    end
  end, { nargs = "?", complete = scheme.complete, desc = "Switch the active Xcode scheme" })
  create_many({ "XcodeListRunDestinations", "XcodeListDestinations" }, function()
    destination.select_destination()
  end, {
    desc = "List and select Xcode run destinations",
  })
  create("XcodeSwitchRunDestination", function(args)
    local value = command_args.value(args)
    if value == "" then
      destination.select_destination()
    else
      destination.switch(value)
    end
  end, { nargs = "?", complete = destination.complete, desc = "Switch the active Xcode run destination" })
  create_many({ "XcodeSelectRunDestination", "XcodeSelectDestination" }, function()
    destination.select_destination()
  end, {
    desc = "Select the active Xcode run destination",
  })
  create("XcodeListWorkspaces", function()
    workspace.show()
  end, { desc = "List open Xcode workspaces" })
  create("XcodeToggleWorkspaces", function()
    workspace.toggle()
  end, { desc = "Toggle open Xcode workspaces" })
  create("XcodeListTargets", function()
    targets.show()
  end, { desc = "List Xcode targets" })
  create("XcodeToggleTargets", function()
    targets.toggle()
  end, { desc = "Toggle Xcode targets" })
  create("XcodeGetTargetBuildSettings", function(args)
    local value = command_args.value(args)
    targets.show_build_settings(value ~= "" and value or nil)
  end, { nargs = "?", complete = targets.complete, desc = "Show Xcode target build settings" })
  create("XcodeUpdateTargetBuildSetting", function(args)
    local values = command_args.parse(args)
    if #values < 2 then
      notify.error("usage: XcodeUpdateTargetBuildSetting TARGET SETTING [VALUE]")
      return
    end
    targets.update_build_setting(values[1], values[2], values[3], function(_, err)
      if err then
        notify.error("target build setting update failed: " .. err.message)
      else
        notify.info("Xcode target build setting updated")
      end
    end)
  end, { nargs = "+", complete = targets.complete, desc = "Update an Xcode target build setting" })
  create("XcodeGetFileCompilerFlags", function(args)
    local values = command_args.parse(args)
    if #values < 2 then
      notify.error("usage: XcodeGetFileCompilerFlags TARGET FILE")
      return
    end
    targets.get_file_compiler_flags(values[1], values[2], function(result, err)
      if err then
        notify.error("could not get file compiler flags: " .. err.message)
      else
        notify.info(vim.inspect(result))
      end
    end)
  end, { nargs = "+", complete = targets.complete, desc = "Show Xcode file compiler flags" })
  create("XcodeUpdateFileCompilerFlags", function(args)
    local values = command_args.parse(args)
    if #values < 2 then
      notify.error("usage: XcodeUpdateFileCompilerFlags TARGET FILE [FLAGS]")
      return
    end
    local options = {
      filePath = values[2],
    }
    if #values > 2 then
      options.compilerFlags = table.concat(values, " ", 3)
    end
    targets.update_file_compiler_flags(values[1], options, function(_, err)
      if err then
        notify.error("file compiler flags update failed: " .. err.message)
      else
        notify.info("Xcode file compiler flags updated")
      end
    end)
  end, { nargs = "+", complete = targets.complete, desc = "Update Xcode file compiler flags" })
end

return M
