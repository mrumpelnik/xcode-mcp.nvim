local M = {}
local session_scope = require("xcode.dap.session")

local function configure_ui(dap, options)
  local ok, dapui = pcall(require, "dapui")
  if not ok then
    return
  end

  if not dapui.elements or not dapui.elements.scopes then
    dapui.setup(options)
  end
  dap.listeners.before.attach.xcode_dap_ui = function(session)
    if session_scope.is_xcode(session) then
      dapui.open()
    end
  end
  dap.listeners.before.launch.xcode_dap_ui = function(session)
    if session_scope.is_xcode(session) then
      dapui.open()
    end
  end
  dap.listeners.after.event_terminated.xcode_dap_ui = function(session)
    if session_scope.is_xcode(session) then
      dapui.close()
    end
  end
  dap.listeners.after.event_exited.xcode_dap_ui = function(session)
    if session_scope.is_xcode(session) then
      dapui.close()
    end
  end
  dap.listeners.after.disconnect.xcode_dap_ui = function(session)
    if session_scope.is_xcode(session) then
      dapui.close()
    end
  end
end

local function configure_signs()
  vim.fn.sign_define("DapBreakpoint", {
    text = "●",
    texthl = "DiagnosticSignError",
  })
  vim.fn.sign_define("DapStopped", {
    text = "▶",
    texthl = "DiagnosticSignWarn",
  })
  vim.fn.sign_define("DapBreakpointRejected", {
    text = "●",
    texthl = "DiagnosticSignHint",
  })
end

function M.setup(dap, options)
  configure_ui(dap, options)
  configure_signs()
end

return M
