local config = require("xcode.config")
local mcp = require("xcode.mcp")
local quickfix = require("xcode.ui.quickfix")
local state = require("xcode.state")
local workspace = require("xcode.project.workspace")
local notify = require("xcode.ui.notify")

local M = {}

local function normalize_call(first, second, third)
  if type(first) == "function" then
    return nil, first, type(second) == "table" and second or {}
  end
  if type(first) == "table" then
    return first.path or first.file_path or first.filePath,
      type(second) == "function" and second or (type(third) == "function" and third),
      first
  end
  return first,
    type(second) == "function" and second or (type(third) == "function" and third),
    type(third) == "table" and third or (type(second) == "table" and second or {})
end

function M.refresh(first, second, third)
  local path, callback, options = normalize_call(first, second, third)
  callback = callback or function() end
  options = options or {}
  local explicit_path = path ~= nil and path ~= ""
  path = path or workspace.buffer_path(0)
  if not path then
    local err = { message = "the current buffer has no file", code = "no_file" }
    notify.warn(err.message)
    callback(nil, err)
    return
  end

  return workspace.require_selected(function(_, selection_err)
    if selection_err then
      callback(nil, selection_err)
      return
    end

    local path_inside, absolute_path, root = workspace.path_in_project(path)
    if not root or path_inside ~= true then
      local err = {
        message = explicit_path and "requested file is outside the selected Xcode project root"
          or "current buffer is outside the selected Xcode project root",
        code = "outside_project",
        path = path,
      }
      callback(nil, err)
      return
    end

    -- Xcode's headless schema expects a path within the project organization.
    -- Keep the absolute path only for local validation and state bookkeeping.
    path = absolute_path
    local request_context = state.context_key()
    local file_path = workspace.relative_path(absolute_path)
    if type(file_path) ~= "string" or file_path:sub(1, 1) == "/" then
      local err = {
        message = "could not make the requested file project-relative",
        code = "outside_project",
        path = path,
      }
      callback(nil, err)
      return
    end
    workspace.call("XcodeRefreshCodeIssuesInFile", { filePath = file_path }, function(result, err, context)
      if not state.matches_workspace_context(context or request_context) then
        callback(nil, state.stale_error("Xcode code issues"))
        return
      end
      if err then
        notify.error("could not refresh code issues: " .. mcp.error_message(err))
        callback(nil, err)
        return
      end

      local analysis = quickfix.analyze(result)
      local cache = {
        context = state.context_snapshot(),
        file_path = path,
        project_file_path = file_path,
        result = result,
        items = analysis.items,
        errors = analysis.errors,
        warnings = analysis.warnings,
      }
      state.update({ last_issues = cache })
      if config.get().quickfix.open_on_error and #analysis.items > 0 then
        quickfix.set(analysis.items, "Xcode Code Issues", true)
      elseif #analysis.items == 0 then
        quickfix.clear(true)
      end
      if #analysis.items == 0 then
        notify.info("No code issues in " .. vim.fn.fnamemodify(path, ":t"))
      else
        notify.info(#analysis.items .. " code issue" .. (#analysis.items == 1 and "" or "s") .. " found")
      end
      callback(cache, nil, context)
    end)
  end)
end

M.refresh_current_file = M.refresh
M.refresh_file = M.refresh

function M.items()
  return vim.deepcopy(state.get().last_issues and state.get().last_issues.items or {})
end

function M.clear()
  state.update({ last_issues = nil })
  quickfix.clear(true)
end

return M
