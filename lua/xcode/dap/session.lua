local adapter = require("xcode.dap.adapter")

local M = {}

function M.is_xcode(session)
  return type(session) == "table" and type(session.config) == "table" and session.config.type == adapter.name
end

function M.current(dap)
  if type(dap.session) ~= "function" then
    return nil
  end
  local session = dap.session()
  return M.is_xcode(session) and session or nil
end

return M
