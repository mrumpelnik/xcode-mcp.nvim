local build = require("xcode.build")
local clean = require("xcode.build.clean")
local repair = require("xcode.build.repair")
local build_server = require("xcode.build.server")
local state = require("xcode.state")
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
    build_server.sync({ force = true, reason = "manual" }, function(result, err)
      if err then
        notify.error("build-server sync failed: " .. err.message)
        return
      end
      if result.lsp_ready then
        notify.info("SourceKit-LSP compiler settings are ready")
      else
        local reason = result.compiler_settings and result.compiler_settings.status or "unknown"
        notify.warn(
          "buildServer.json synchronized, but compiler settings are not ready (" .. reason .. "); run :XcodeLspRepair"
        )
      end
    end)
  end, { desc = "Synchronize SourceKit-LSP build settings" })
  create("XcodeLspRepair", function()
    repair.run(function(result, err)
      if err then
        notify.error("LSP repair failed: " .. err.message)
      elseif result.status == "cancelled" then
        notify.info("LSP repair cancelled")
      elseif result.ok and result.sourcekit and result.sourcekit.status == "skipped" then
        notify.warn("Compiler settings are ready, but no matching SourceKit-LSP client was restarted")
      elseif result.ok then
        notify.info("SourceKit-LSP compiler settings repaired")
      else
        notify.error("LSP repair failed: " .. (result.error or result.status))
      end
    end)
  end, { desc = "Repair SourceKit-LSP compiler settings" })
  create("XcodeClean", function()
    local target, target_error = build_server.current_target()
    if target_error then
      notify.error("Xcode clean failed: " .. target_error.error)
      return
    end
    local context = state.context_key()
    local answer = vim.fn.confirm("Clean build products for " .. target.scheme .. "?", "&Clean\n&Cancel", 2)
    if answer ~= 1 then
      return
    end
    if not state.matches_workspace_context(context) then
      notify.warn("Xcode clean cancelled because the selected context changed")
      return
    end
    clean.run(function(result, err)
      if err then
        notify.error("Xcode clean failed: " .. err.message)
        return
      end
      notify.info("Cleaned build products for " .. result.scheme)
    end)
  end, { desc = "Clean the active Xcode scheme with xcodebuild" })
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
