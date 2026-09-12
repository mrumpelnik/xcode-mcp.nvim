local mcp = require("xcode.mcp")
local core = require("xcode.commands.core")
local project = require("xcode.commands.project")
local build = require("xcode.commands.build")
local runtime = require("xcode.commands.runtime")
local testing = require("xcode.commands.testing")
local device = require("xcode.commands.device")

local M = {}

function M.setup()
  local group = vim.api.nvim_create_augroup("xcode-mcp.nvim", { clear = true })
  vim.api.nvim_create_autocmd("VimLeavePre", {
    group = group,
    callback = function()
      mcp.disconnect()
    end,
    desc = "Disconnect Xcode MCP before leaving Neovim",
  })

  core.setup()
  project.setup()
  build.setup()
  runtime.setup()
  testing.setup()
  device.setup()
end

return M
