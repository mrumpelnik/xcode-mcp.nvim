local notify = require("xcode.ui.notify")
local session_scope = require("xcode.dap.session")

local M = {}

local function active_session(dap)
  return session_scope.current(dap) ~= nil
end

local function session_or_warn(action)
  local dap = require("dap")
  if not active_session(dap) then
    notify.warn("no active lldb-dap session; start one before " .. action)
    return nil
  end
  return dap
end

function M.continue()
  local dap = session_or_warn("continuing")
  if dap then
    dap.continue()
  end
end

function M.step_over()
  local dap = session_or_warn("stepping")
  if dap then
    dap.step_over()
  end
end

function M.step_in()
  local dap = session_or_warn("stepping")
  if dap then
    dap.step_into()
  end
end

function M.step_out()
  local dap = session_or_warn("stepping")
  if dap then
    dap.step_out()
  end
end

function M.pause()
  local dap = session_or_warn("pausing")
  if dap then
    dap.pause()
  end
end

function M.toggle_breakpoint()
  require("dap").toggle_breakpoint()
end

function M.print_at_cursor()
  local dap = session_or_warn("evaluating")
  if not dap then
    return
  end

  local ok, dapui = pcall(require, "dapui")
  if ok then
    dapui.eval()
  else
    dap.repl.open()
  end
end

function M.variables()
  local dap = session_or_warn("reading variables")
  if not dap then
    return
  end

  local ok, dapui = pcall(require, "dapui")
  if ok then
    dapui.float_element("scopes", { enter = true })
  else
    dap.focus_frame()
  end
end

function M.evaluate(expression)
  local dap = session_or_warn("evaluating")
  if not dap then
    return
  end

  expression = expression or vim.fn.input("LLDB expression: ", vim.fn.expand("<cword>"))
  if expression == "" then
    return
  end

  local ok, dapui = pcall(require, "dapui")
  if ok then
    dapui.eval(expression)
  else
    dap.repl.execute(expression)
  end
end

function M.toggle_ui()
  local ok, dapui = pcall(require, "dapui")
  if not ok then
    notify.warn("nvim-dap-ui is not available")
    return
  end
  dapui.toggle()
end

function M.repl()
  local dap = session_or_warn("opening the REPL")
  if dap then
    dap.repl.open()
  end
end

return M
