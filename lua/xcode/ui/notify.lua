local config = require("xcode.config")

local M = {}

local function level(name)
  return vim.log.levels[name] or vim.log.levels.INFO
end

function M.show(message, severity)
  if type(message) ~= "string" then
    local ok, inspected = pcall(vim.inspect, message)
    message = ok and inspected or tostring(message)
  end
  if not message or message == "" or not config.get().notify then
    return
  end
  local notifier = config.get().ui.notify or vim.notify
  notifier("Xcode: " .. message, level(severity or "INFO"))
end

function M.info(message)
  M.show(message, "INFO")
end

function M.warn(message)
  M.show(message, "WARN")
end

function M.error(message)
  M.show(message, "ERROR")
end

function M.debug(message)
  if config.get().debug then
    M.show(message, "INFO")
  end
end

return M
