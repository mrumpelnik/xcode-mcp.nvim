local build = require("xcode.build")
local build_server = require("xcode.build.server")
local notify = require("xcode.ui.notify")
local command_factory = require("xcode.commands.create")

local M = {}

local create = command_factory.create
local create_many = command_factory.create_many

function M.setup()
  create_many({ "XcodeBuildProject", "XcodeBuild" }, function()
    build.build()
  end, {
    desc = "Build the active Xcode project",
  })
  create("XcodeBuildForTesting", function()
    build.build_for_testing()
  end, {
    desc = "Build the active Xcode project for testing",
  })
  create("XcodeRepeatLastBuild", function()
    build.repeat_last()
  end, {
    desc = "Repeat the last Xcode build",
  })
  create("XcodeBuildServerSync", function()
    build_server.sync({ force = true, reason = "manual" }, function(_, err)
      if err then
        notify.error("build-server sync failed: " .. err.message)
        return
      end
      notify.info("buildServer.json synchronized")
    end)
  end, { desc = "Synchronize SourceKit-LSP build settings" })
  create("XcodeBuildServerStatus", function()
    build_server.show_status()
  end, { desc = "Show xcode-build-server status" })
  create("XcodeGetBuildLog", function()
    build.log()
  end, { desc = "Get the latest Xcode build log" })
  create("XcodeToggleBuildLog", function()
    build.toggle_log()
  end, { desc = "Toggle the Xcode build log" })
  create("XcodeGetBuildErrors", function()
    build.errors()
  end, {
    desc = "Show build errors from the latest Xcode build log",
  })
end

return M
