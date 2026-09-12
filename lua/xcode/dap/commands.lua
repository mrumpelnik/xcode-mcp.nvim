local M = {}
local registered = false
local create = require("xcode.commands.create").create

function M.register(actions)
  if registered then
    return
  end
  registered = true

  create("XcodeDapStart", actions.start, {
    desc = "Launch Xcode and attach lldb-dap",
  })
  create("XcodeDapStop", actions.stop, {
    desc = "Stop the lldb-dap Xcode session",
  })
  create("XcodeDapRestart", actions.restart, {
    desc = "Restart the Xcode lldb-dap session",
  })
  create("XcodeDapRepeatLast", actions.repeat_last, {
    desc = "Repeat the last Xcode lldb-dap session",
  })
  create("XcodeDapContinue", actions.continue, {
    desc = "Continue the lldb-dap Xcode session",
  })
  create("XcodeDapStepOver", actions.step_over, {
    desc = "Step over with lldb-dap",
  })
  create("XcodeDapStepIn", actions.step_in, {
    desc = "Step into with lldb-dap",
  })
  create("XcodeDapStepOut", actions.step_out, {
    desc = "Step out with lldb-dap",
  })
  create("XcodeDapPause", actions.pause, {
    desc = "Pause the lldb-dap Xcode session",
  })
  create("XcodeDapToggleBreakpoint", actions.toggle_breakpoint, {
    desc = "Toggle an lldb-dap source breakpoint",
  })
  create("XcodeDapPrintAtCursor", actions.print_at_cursor, {
    desc = "Evaluate the expression under the cursor with lldb-dap",
  })
  create("XcodeDapVariables", actions.variables, {
    desc = "Show lldb-dap scopes and variables",
  })
  create("XcodeDapEvaluate", function(args)
    actions.evaluate(args.args ~= "" and args.args or nil)
  end, { nargs = "*", desc = "Evaluate an expression with lldb-dap" })
  create("XcodeDapToggleUI", actions.toggle_ui, {
    desc = "Toggle the lldb-dap UI",
  })
  create("XcodeDapREPL", actions.repl, {
    desc = "Open the lldb-dap REPL",
  })
end

return M
