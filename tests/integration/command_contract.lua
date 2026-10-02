-- Covers the complete public command catalog, including optional DAP commands and aliases.
local contract = {}

local function add(names, options)
  options = options or {}
  for _, name in ipairs(names) do
    assert(contract[name] == nil, "duplicate command contract: " .. name)
    contract[name] = {
      nargs = options.nargs or "0",
      bang = options.bang == true,
      complete = options.complete,
    }
  end
end

add({
  "XcodeMCPConnect",
  "XcodeMCPDisconnect",
  "XcodeStatus",
  "XcodeToggleStatus",
  "XcodeHealth",
  "XcodeToggleHealth",
})
add({ "XcodeReconcileOperation" }, { nargs = "?", bang = true })

add({
  "XcodeSelectWorkspace",
  "XcodeCloseWorkspace",
  "XcodeListSchemes",
  "XcodeSelectScheme",
  "XcodeListRunDestinations",
  "XcodeListDestinations",
  "XcodeSelectRunDestination",
  "XcodeSelectDestination",
  "XcodeListWorkspaces",
  "XcodeToggleWorkspaces",
  "XcodeListTargets",
  "XcodeToggleTargets",
})
add({ "XcodeOpenWorkspace" }, { nargs = "?", complete = "custom" })
add({ "XcodeSwitchScheme" }, { nargs = "?", complete = "custom" })
add({ "XcodeSwitchRunDestination" }, { nargs = "?", complete = "custom" })
add({ "XcodeGetTargetBuildSettings" }, { nargs = "?", complete = "custom" })
add({ "XcodeUpdateTargetBuildSetting" }, { nargs = "+", complete = "custom" })
add({ "XcodeGetFileCompilerFlags" }, { nargs = "+", complete = "custom" })
add({ "XcodeUpdateFileCompilerFlags" }, { nargs = "+", complete = "custom" })

add({
  "XcodeBuildProject",
  "XcodeBuild",
  "XcodeBuildForTesting",
  "XcodeClean",
  "XcodeLspRepair",
  "XcodeRepeatLastBuild",
  "XcodeBuildServerSync",
  "XcodeBuildServerStatus",
  "XcodeGetBuildLog",
  "XcodeToggleBuildLog",
  "XcodeGetBuildErrors",
})

add({
  "XcodeRunProject",
  "XcodeStopProject",
  "XcodeRepeatLastRun",
  "XcodeGetConsoleOutput",
  "XcodeConsoleRefresh",
  "XcodeConsolePollingStart",
  "XcodeConsolePollingStop",
  "XcodeToggleConsole",
  "XcodeConsoleClear",
  "XcodeRefreshPreview",
})
add({ "XcodeRenderPreview" }, { nargs = "?" })
add({ "XcodeRefreshCodeIssues" }, { nargs = "?", complete = "file" })

add({
  "XcodeGetTestList",
  "XcodeTestExplorer",
  "XcodeToggleTestExplorer",
  "XcodeRefreshTests",
  "XcodeListTestPlans",
  "XcodeSelectTestPlan",
  "XcodeToggleTestPlans",
  "XcodeTestStatus",
  "XcodeToggleTestStatus",
  "XcodeRunAllTests",
  "XcodeRunSelectedTests",
  "XcodeRepeatLastTest",
  "XcodeRunTestAtCursor",
})
add({ "XcodeSwitchTestPlan" }, { nargs = "?", complete = "custom" })
add({ "XcodeRunSomeTests" }, { nargs = "?", complete = "custom" })
add({ "XcodeSearchTests" }, { nargs = "?", complete = "custom" })

add({
  "XcodeDeviceInstallAndRun",
  "XcodeDeviceScreenshot",
  "XcodeDeviceHierarchy",
  "XcodeDeviceEndSession",
})
add({ "XcodeDeviceStartSession" }, { nargs = "?" })
add({ "XcodeDeviceStartWorkspaceSession" }, { nargs = "?" })
add({ "XcodeDeviceSynthesize" }, { nargs = "*" })

add({
  "XcodeDapStart",
  "XcodeDapStop",
  "XcodeDapRestart",
  "XcodeDapRepeatLast",
  "XcodeDapContinue",
  "XcodeDapPause",
  "XcodeDapStepOver",
  "XcodeDapStepIn",
  "XcodeDapStepOut",
  "XcodeDapToggleBreakpoint",
  "XcodeDapPrintAtCursor",
  "XcodeDapVariables",
  "XcodeDapToggleUI",
  "XcodeDapREPL",
})
add({ "XcodeDapEvaluate" }, { nargs = "*" })

return function(ctx)
  ctx.setup_transport()

  -- DAP commands are optional at runtime. Register them with inert actions so
  -- their public contract is tested without requiring nvim-dap or lldb-dap.
  local no_op = function() end
  require("xcode.dap.commands").register({
    start = no_op,
    stop = no_op,
    restart = no_op,
    repeat_last = no_op,
    continue = no_op,
    pause = no_op,
    step_over = no_op,
    step_in = no_op,
    step_out = no_op,
    toggle_breakpoint = no_op,
    print_at_cursor = no_op,
    variables = no_op,
    evaluate = no_op,
    toggle_ui = no_op,
    repl = no_op,
  })

  local commands = vim.api.nvim_get_commands({ builtin = false })
  for name, expected in pairs(contract) do
    local command = commands[name]
    assert(command ~= nil, name .. " command is not registered")
    ctx.equal(command.nargs, expected.nargs, name .. " nargs")
    ctx.equal(command.bang, expected.bang, name .. " bang")
    if expected.complete == "custom" then
      ctx.equal(type(command.complete), "function", name .. " completion")
    else
      ctx.equal(command.complete, expected.complete, name .. " completion")
    end
  end

  for name in pairs(commands) do
    if name:match("^Xcode") then
      assert(contract[name] ~= nil, "public command is missing from the contract: " .. name)
    end
  end
end
