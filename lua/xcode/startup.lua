local config = require("xcode.config")
local notify = require("xcode.ui.notify")
local workspace = require("xcode.project.workspace")
local scheme = require("xcode.project.scheme")
local destination = require("xcode.project.destination")

local M = {}
local GROUP = "xcode.startup"

local function normalize_options(value)
  if value == true then
    return { mode = "single" }
  end
  if type(value) == "string" then
    return { mode = value }
  end
  if type(value) == "function" then
    return { select = value }
  end
  if type(value) == "table" then
    return value
  end
  return nil
end

local function read_active_selection()
  scheme.list(function()
    destination.list(function() end)
  end)
end

local function open_workspace(path)
  workspace.open(path, function(_, err)
    if not err then
      read_active_selection()
    end
  end)
end

local function open_choice(candidates, choice)
  if type(choice) == "number" then
    choice = candidates[choice]
  end
  if type(choice) ~= "string" or choice == "" then
    return
  end
  open_workspace(choice)
end

local function select_with_callback(candidates, selector)
  local completed = false
  local function done(choice)
    if completed then
      return
    end
    completed = true
    open_choice(candidates, choice)
  end

  local ok, result = pcall(selector, candidates, done)
  if not ok then
    notify.error("Xcode startup selection failed: " .. tostring(result))
    return
  end
  if result ~= nil then
    done(result)
  end
end

local function open(options)
  local configured = config.get().project
  if configured then
    open_choice({}, configured)
    return
  end

  local mode = options.mode or "single"
  if mode == "select" and type(options.select) ~= "function" then
    open_workspace()
    return
  end

  local candidates = mode == "nearest" and workspace.nearest() or workspace.discover()
  if type(options.select) == "function" then
    select_with_callback(candidates, options.select)
    return
  end

  if mode == "single" then
    if #candidates == 1 then
      open_choice(candidates, candidates[1])
    end
    return
  end
  if mode == "nearest" then
    if #candidates == 1 then
      open_choice(candidates, candidates[1])
    elseif #candidates > 1 then
      open_workspace()
    end
    return
  end
  notify.error("unknown Xcode startup mode: " .. tostring(mode))
end

function M.setup(value)
  local group = vim.api.nvim_create_augroup(GROUP, { clear = true })
  local options = normalize_options(value)
  if not options then
    return
  end

  local run = function()
    open(options)
  end
  if vim.v.vim_did_enter == 1 then
    vim.schedule(run)
    return
  end

  vim.api.nvim_create_autocmd("VimEnter", {
    group = group,
    callback = run,
    desc = "Open the configured Xcode workspace on startup",
  })
end

return M
