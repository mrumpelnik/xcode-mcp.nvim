local console = require("xcode.runtime.console")
local preview = require("xcode.runtime.preview")
local run = require("xcode.runtime.run")
local diagnostics = require("xcode.diagnostics")
local notify = require("xcode.ui.notify")
local command_factory = require("xcode.commands.create")
local command_args = require("xcode.commands.args")

local M = {}

local create = command_factory.create
local create_many = command_factory.create_many

function M.setup()
  create("XcodeRunProject", function()
    run.run()
  end, { desc = "Run the active Xcode project" })
  create("XcodeStopProject", function()
    run.stop()
  end, { desc = "Stop the active Xcode project" })
  create("XcodeRepeatLastRun", function()
    run.repeat_last()
  end, { desc = "Repeat the last Xcode run" })
  create_many({ "XcodeGetConsoleOutput", "XcodeConsoleRefresh" }, function()
    console.show()
  end, {
    desc = "Show Xcode console output",
  })
  create("XcodeConsolePollingStart", function()
    console.start_polling()
  end, {
    desc = "Start polling Xcode console output",
  })
  create("XcodeConsolePollingStop", function()
    console.stop_polling()
  end, {
    desc = "Stop polling Xcode console output",
  })
  create("XcodeToggleConsole", function()
    console.toggle()
  end, { desc = "Toggle Xcode console output" })
  create("XcodeConsoleClear", function()
    console.clear()
  end, { desc = "Clear the Xcode console buffer" })
  create("XcodeRenderPreview", function(args)
    local value = command_args.value(args)
    if value == "" then
      preview.preview()
      return
    end

    local index = tonumber(value)
    if not index or index < 0 or index % 1 ~= 0 then
      notify.error("preview index must be a non-negative integer")
      return
    end
    preview.preview({ definition_index = index })
  end, { nargs = "?", desc = "Render an Xcode SwiftUI preview" })
  create("XcodeRefreshPreview", function()
    preview.refresh_last()
  end, {
    desc = "Refresh the last Xcode SwiftUI preview",
  })
  create("XcodeRefreshCodeIssues", function(args)
    local value = command_args.value(args)
    diagnostics.refresh(value ~= "" and value or nil)
  end, { nargs = "?", complete = "file", desc = "Refresh compiler issues for a file" })
end

return M
