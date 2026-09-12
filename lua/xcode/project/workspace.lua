local config = require("xcode.config")
local build_server = require("xcode.build.server")
local context = require("xcode.context")
local mcp = require("xcode.mcp")
local state = require("xcode.state")
local notify = require("xcode.ui.notify")
local select = require("xcode.ui.select")
local scratch = require("xcode.ui.scratch")
local util = require("xcode.util")

local M = {}
local SCRATCH_ID = "xcode.workspaces"
local opening = false
local pending_callbacks = {}
local selection_generation = 0
local normalize = util.normalize_path

local function begin_selection()
  selection_generation = selection_generation + 1
  return selection_generation
end

local function stale_selection_error()
  return {
    message = "Xcode workspace selection became stale because a newer selection started",
    code = "stale_workspace_selection",
    stale = true,
  }
end

local function selection_is_current(generation)
  return generation == selection_generation
end

local function path_is_directory(path)
  local uv = vim.uv or vim.loop
  local stat = uv and uv.fs_stat(path)
  return stat and stat.type == "directory"
end

local function current_directory()
  local filename = vim.api.nvim_buf_get_name(0)
  if filename == "" then
    return normalize(vim.fn.getcwd())
  end
  if path_is_directory(filename) then
    return normalize(filename)
  end
  return normalize(vim.fs.dirname(filename))
end

local function candidate_kind(name)
  if name:match("%.xcworkspace$") then
    return "workspace"
  end
  if name:match("%.xcodeproj$") then
    return "project"
  end
  return nil
end

local function is_internal_project_workspace(path)
  local parent = vim.fs.dirname(path)
  return parent and parent:match("%.xcodeproj$") ~= nil
end

local function directory_candidates(directory)
  local workspaces = {}
  local projects = {}

  local ok, entries = pcall(vim.fs.dir, directory)
  if ok and entries then
    for name, kind in entries do
      if kind == "directory" then
        local type = candidate_kind(name)
        local path = normalize(directory .. "/" .. name)
        if type and path and not is_internal_project_workspace(path) then
          if type == "workspace" then
            table.insert(workspaces, path)
          else
            table.insert(projects, path)
          end
        end
      end
    end
  end

  table.sort(workspaces)
  table.sort(projects)
  return workspaces, projects
end

local function preferred_candidates(workspaces, projects)
  if #workspaces > 0 then
    return workspaces
  end
  return projects
end

function M.discover(start)
  local directory = normalize(start) or current_directory()
  local workspaces = {}
  local projects = {}
  local seen = {}

  while directory do
    local directory_workspaces, directory_projects = directory_candidates(directory)
    for _, path in ipairs(directory_workspaces) do
      if not seen[path] then
        seen[path] = true
        table.insert(workspaces, path)
      end
    end
    for _, path in ipairs(directory_projects) do
      if not seen[path] then
        seen[path] = true
        table.insert(projects, path)
      end
    end

    local parent = vim.fs.dirname(directory)
    if not parent or parent == directory then
      break
    end
    directory = parent
  end

  table.sort(workspaces)
  table.sort(projects)

  return preferred_candidates(workspaces, projects)
end

function M.nearest(start)
  local directory = normalize(start) or current_directory()
  while directory do
    local workspaces, projects = directory_candidates(directory)
    local candidates = preferred_candidates(workspaces, projects)
    if #candidates > 0 then
      return candidates
    end

    local parent = vim.fs.dirname(directory)
    if not parent or parent == directory then
      break
    end
    directory = parent
  end

  return {}
end

local function active_scheme(value)
  if type(value) == "table" then
    return value.name or value.schemeName or value.activeSchemeName or value.displayName
  end
  return value
end

local function active_destination(value)
  if type(value) == "table" then
    return value.displayTitle or value.activeDestinationDisplayTitle or value.name or value.identifier
  end
  return value
end

local function workspace_from_result(value, fallback_path)
  if type(value) ~= "table" then
    return {
      id = nil,
      path = fallback_path,
    }
  end
  return {
    id = value.workspaceIdentifier or value.id or value.identifier,
    path = normalize(value.workspacePath or value.path or fallback_path),
    scheme = active_scheme(value.activeScheme or value.activeSchemeName or value.scheme),
    destination = active_destination(
      value.activeRunDestination or value.activeDestinationDisplayTitle or value.destination
    ),
  }
end

local function clean_message_value(value)
  value = vim.trim(value or "")
  value = value:gsub("^[%[%(%{%\"']+", "")
  value = value:gsub("[%]%)}\"',;]+$", "")
  return vim.trim(value)
end

local function message_entries(message)
  if type(message) ~= "string" or vim.trim(message) == "" then
    return {}
  end

  local decoded_ok, decoded = pcall(vim.json.decode, message)
  if decoded_ok and type(decoded) == "table" then
    if decoded.workspaceIdentifier or decoded.workspacePath then
      return { decoded }
    end
    local decoded_entries = util.list(decoded, { "workspaces", "items", "openWorkspaces", "results" })
    if #decoded_entries > 0 then
      return decoded_entries
    end
  end

  local fields = {
    workspaceidentifier = "id",
    identifier = "id",
    id = "id",
    workspacepath = "path",
    path = "path",
    activescheme = "scheme",
    activeschemename = "scheme",
    scheme = "scheme",
    activerundestination = "destination",
    activedestinationdisplaytitle = "destination",
    destination = "destination",
  }
  local generic_path_prefixes = {
    file = true,
    path = true,
    workspace = true,
    workspaces = true,
    workspacepath = true,
    workspaceidentifier = true,
  }
  local entries = {}
  local current = {}
  local pending_id

  local function finish()
    if current.id or current.path then
      table.insert(entries, current)
    end
    current = {}
  end

  local function inline_fields(line)
    local result = {}
    local search_start = 1
    while true do
      local key_start, key_end, key = line:find("([%w_%-]+)%s*[:=]%s*", search_start)
      if not key_start then
        break
      end

      local field = fields[key:lower():gsub("[_%-]", "")]
      local next_field = line:find(",%s*[%w_%-]+%s*[:=]%s*", key_end + 1)
      local value_end = next_field and next_field - 1 or #line
      if field then
        table.insert(result, {
          field = field,
          value = clean_message_value(line:sub(key_end + 1, value_end)),
        })
      end

      if not next_field then
        break
      end
      search_start = next_field + 1
    end
    return result
  end

  for _, line in ipairs(vim.split(message, "\n", { plain = true })) do
    local trimmed = vim.trim(line)
    local parsed_fields = inline_fields(trimmed)
    if #parsed_fields > 0 then
      for _, parsed in ipairs(parsed_fields) do
        local field = parsed.field
        local value = parsed.value
        if field == "id" and current.id and current.id ~= value then
          finish()
        end
        if field == "path" and pending_id and not current.id then
          current.id = pending_id
        end
        current[field] = value ~= "" and value or nil
        pending_id = nil
      end
    else
      local path_start, path_end = trimmed:find("/.-%.xcworkspace")
      if not path_end then
        path_start, path_end = trimmed:find("/.-%.xcodeproj")
      end
      if path_end then
        local path = trimmed:sub(path_start, path_end)
        path = clean_message_value(path)
        if current.path and current.path ~= path then
          finish()
        end
        current.path = path
        if not current.id then
          local prefix = clean_message_value(trimmed:sub(1, path_start - 1))
          prefix = prefix:gsub("[:%-]+%s*$", "")
          local prefix_key = prefix:lower():gsub("[%s_%-]", "")
          if prefix ~= "" and not prefix:find("[%s]", 1) and not generic_path_prefixes[prefix_key] then
            current.id = prefix
          elseif pending_id then
            current.id = pending_id
          end
        end
        pending_id = nil
      elseif trimmed ~= "" then
        local candidate = clean_message_value(trimmed)
        candidate = candidate:gsub("^[-*]+%s*", "")
        if candidate ~= "" and not candidate:find("[%s:]", 1) and not candidate:lower():find("workspace", 1, true) then
          if current.id or current.path then
            finish()
          end
          pending_id = candidate
        end
      end
    end
  end
  finish()
  return entries
end

local function workspace_entries(result)
  if type(result) == "table" and (result.workspaceIdentifier or result.workspacePath) then
    return { result }
  end
  local entries = util.list(result, { "workspaces", "items", "openWorkspaces", "results" })
  if #entries > 0 then
    return entries
  end
  return type(result) == "table" and message_entries(result.message) or {}
end

function M.list(callback, generation)
  callback = callback or function() end
  generation = generation or begin_selection()
  local request_context = state.context_snapshot()
  mcp.call("XcodeListWorkspaces", {}, function(result, err)
    local metadata = context.with_result(request_context, result)
    if not selection_is_current(generation) then
      callback({}, stale_selection_error(), metadata)
      return
    end
    if err then
      notify.debug("XcodeListWorkspaces: " .. mcp.error_message(err))
      callback({}, err, metadata)
      return
    end

    local entries = {}
    for _, item in ipairs(workspace_entries(result)) do
      table.insert(entries, workspace_from_result(item))
    end
    state.update({ last_workspaces = entries })
    callback(entries, nil, metadata)
  end)
end

local function workspace_title(item)
  if item.path and item.path ~= "" then
    return vim.fn.fnamemodify(item.path, ":t")
  end
  return item.id or "Unknown workspace"
end

local function value_or_none(value)
  if value == nil or value == "" then
    return "none"
  end
  return tostring(value)
end

function M.show(callback)
  callback = callback or function() end
  M.list(function(items, err, result)
    if err then
      notify.error("could not list Xcode workspaces: " .. mcp.error_message(err))
      callback(nil, err, result)
      return
    end

    local current = state.get().workspace
    local lines = { "Xcode Workspaces", string.rep("─", 48), "" }
    if #items == 0 then
      table.insert(lines, "No open Xcode workspaces")
    else
      for _, item in ipairs(items) do
        local is_current = current
          and ((current.id and current.id == item.id) or util.same_path(current.path, item.path))
        table.insert(lines, (is_current and "✓ " or "  ") .. workspace_title(item))
        table.insert(lines, "  Scheme       " .. value_or_none(item.scheme))
        table.insert(lines, "  Destination  " .. value_or_none(item.destination))
        table.insert(lines, "  Path         " .. value_or_none(item.path))
        table.insert(lines, "")
      end
    end

    scratch.open(SCRATCH_ID, "Xcode Workspaces", lines, { filetype = "xcode-workspaces" })
    callback(items, nil, result)
  end)
end

function M.toggle()
  return scratch.toggle(SCRATCH_ID, M.show)
end

local function open_workspace(path, callback, generation)
  if not selection_is_current(generation) then
    callback(nil, stale_selection_error())
    return
  end

  local requested_path = normalize(path) or path
  mcp.call("XcodeOpenWorkspace", { path = requested_path }, function(result, err)
    if not selection_is_current(generation) then
      callback(nil, stale_selection_error())
      return
    end
    if err then
      notify.error(mcp.error_message(err))
      callback(nil, err)
      return
    end
    local workspace = workspace_from_result(result, requested_path)
    workspace.path = workspace.path or requested_path
    state.set_workspace(workspace)
    build_server.on_workspace_open()
    notify.info("Opened " .. vim.fn.fnamemodify(workspace.path, ":t"))
    callback(workspace, nil)
  end)
end

local function finish_open(path, callback, open_workspaces, generation)
  if not selection_is_current(generation) then
    callback(nil, stale_selection_error())
    return
  end
  local requested_path = normalize(path) or path
  local function use_open_workspace(workspaces)
    if not selection_is_current(generation) then
      callback(nil, stale_selection_error())
      return true
    end
    for _, workspace in ipairs(workspaces) do
      if workspace.id == path or workspace.id == requested_path or util.same_path(workspace.path, requested_path) then
        state.set_workspace(workspace)
        build_server.on_workspace_open()
        notify.info("Using open " .. vim.fn.fnamemodify(workspace.path or requested_path, ":t"))
        callback(workspace, nil)
        return true
      end
    end
    return false
  end

  if open_workspaces and use_open_workspace(open_workspaces) then
    return
  end

  if open_workspaces then
    open_workspace(requested_path, callback, generation)
    return
  end

  M.list(function(listed_workspaces, list_err)
    if not selection_is_current(generation) then
      callback(nil, stale_selection_error())
      return
    end
    if list_err then
      if mcp.is_approval_denied(list_err) then
        -- Headless Xcode requests permission from XcodeOpenWorkspace, while
        -- XcodeListWorkspaces is denied until that handshake completes.
        open_workspace(path, callback, generation)
        return
      end
      notify.error("could not list Xcode workspaces: " .. mcp.error_message(list_err))
      callback(nil, list_err)
      return
    end
    finish_open(path, callback, listed_workspaces, generation)
  end, generation)
end

local function choose_path(candidates, callback)
  if #candidates == 1 then
    callback(candidates[1], nil)
    return
  end

  select.select(candidates, {
    prompt = "Select Xcode workspace",
    format_item = function(path)
      return vim.fn.fnamemodify(path, ":~:.")
    end,
  }, callback)
end

function M.open(path, callback)
  callback = callback or function() end
  local generation = begin_selection()
  local configured = path or config.get().project
  if configured then
    finish_open(configured, callback, nil, generation)
    return
  end

  local candidates = M.discover()
  M.list(function(open_workspaces, list_err)
    if not selection_is_current(generation) then
      callback(nil, stale_selection_error())
      return
    end
    if list_err then
      if #candidates == 0 then
        notify.error("could not list Xcode workspaces: " .. mcp.error_message(list_err))
        callback(nil, list_err)
        return
      end
      choose_path(candidates, function(selected_path, selection_index)
        if not selection_is_current(generation) then
          callback(nil, stale_selection_error())
          return
        end
        if type(selection_index) == "table" then
          notify.error(selection_index.message)
          callback(nil, selection_index)
          return
        end
        if not selected_path then
          callback(nil, { message = "workspace selection cancelled" })
          return
        end
        -- The failed list request is already known. Pass an empty list so
        -- finish_open goes straight to XcodeOpenWorkspace instead of retrying
        -- discovery for the locally found candidate.
        finish_open(selected_path, callback, {}, generation)
      end)
      return
    end

    local choices = {}
    local seen = {}
    local function add_choice(value)
      if type(value) == "string" and value ~= "" and not seen[value] then
        seen[value] = true
        table.insert(choices, value)
      end
    end
    for _, item in ipairs(open_workspaces or {}) do
      add_choice(item.path or item.id)
    end
    for _, candidate in ipairs(candidates) do
      local duplicate = false
      for _, item in ipairs(open_workspaces or {}) do
        if util.same_path(item.path, candidate) then
          duplicate = true
          break
        end
      end
      if not duplicate then
        add_choice(candidate)
      end
    end
    if #choices == 0 then
      notify.error("no Xcode workspace or project found")
      callback(nil, { message = "no Xcode workspace selected" })
      return
    end
    choose_path(choices, function(selected_path, selection_index)
      if not selection_is_current(generation) then
        callback(nil, stale_selection_error())
        return
      end
      if type(selection_index) == "table" then
        notify.error(selection_index.message)
        callback(nil, selection_index)
        return
      end
      if not selected_path then
        callback(nil, { message = "workspace selection cancelled" })
        return
      end
      finish_open(selected_path, callback, open_workspaces, generation)
    end)
  end, generation)
end

function M.close(callback)
  callback = callback or function() end
  local generation = begin_selection()
  local workspace = state.get().workspace
  if not workspace then
    notify.info("no workspace is open")
    callback(nil, nil)
    return
  end

  local expected_key = state.workspace_key(workspace)
  local function still_selected()
    return selection_is_current(generation) and state.workspace_key(state.get().workspace) == expected_key
  end

  if not workspace.id then
    if not still_selected() then
      callback(nil, stale_selection_error())
      return
    end
    state.set_workspace(nil)
    callback(nil, nil)
    return
  end

  mcp.call("XcodeCloseWorkspace", { workspaceIdentifier = workspace.id }, function(result, err)
    if not still_selected() then
      callback(nil, stale_selection_error())
      return
    end
    if err then
      notify.error("could not close workspace: " .. mcp.error_message(err))
      callback(nil, err)
      return
    end
    state.set_workspace(nil)
    callback(result, nil)
  end)
end

function M.require_selected(callback)
  local workspace = state.get().workspace
  if workspace then
    callback(workspace, nil)
    return true
  end

  table.insert(pending_callbacks, callback)
  if opening then
    return true
  end

  opening = true
  local function finish_selection(opened, err)
    opening = false
    local callbacks = pending_callbacks
    pending_callbacks = {}
    for _, pending in ipairs(callbacks) do
      local ok, callback_err = pcall(pending, opened, err)
      if not ok then
        notify.error("Xcode workspace callback failed: " .. tostring(callback_err))
      end
    end
  end
  local ok, open_err = pcall(M.open, nil, finish_selection)
  if not ok and opening then
    finish_selection(nil, {
      message = "Xcode workspace discovery failed: " .. tostring(open_err),
      code = "workspace_discovery_failed",
      raw = open_err,
    })
  end
  return true
end

function M.call(tool, extra, callback)
  return M.require_selected(function(workspace, err)
    if err then
      callback(nil, err)
      return
    end
    local args = vim.tbl_extend("force", extra or {}, {
      workspaceIdentifier = workspace.id or workspace.path,
    })
    local request_context = state.context_snapshot()
    mcp.call(tool, args, function(result, call_err)
      callback(result, call_err, request_context)
    end)
  end)
end

function M.root()
  local workspace = state.get().workspace
  if not workspace or not workspace.path then
    return nil
  end
  return vim.fs.dirname(workspace.path)
end

function M.buffer_path(buffer)
  buffer = buffer or 0
  if not vim.api.nvim_buf_is_valid(buffer) then
    return nil
  end
  local path = vim.api.nvim_buf_get_name(buffer)
  return path ~= "" and normalize(path) or nil
end

function M.path_in_project(path)
  if not path then
    return nil
  end
  local root = normalize(M.root())
  local absolute = normalize(path, root)
  if not absolute or not root then
    return nil, absolute, root
  end
  return util.path_is_within(util.canonical_path(absolute) or absolute, util.canonical_path(root) or root),
    absolute,
    root
end

function M.buffer_in_project(buffer)
  local path = M.buffer_path(buffer)
  if not path then
    return nil
  end
  local inside, absolute, root = M.path_in_project(path)
  if inside == nil then
    return nil
  end
  return inside, absolute, root
end

function M.warn_if_buffer_outside(buffer)
  local inside, path, root = M.buffer_in_project(buffer)
  if inside == false then
    notify.warn("current buffer is outside the selected Xcode project root: " .. path)
    return false, path, root
  end
  return inside, path, root
end

function M.complete(arglead)
  arglead = arglead or ""
  local candidates = M.discover()
  local result = {}
  local seen = {}
  local prefix = arglead == "" and "" or vim.fs.normalize(arglead)
  for _, item in ipairs(state.get().last_workspaces or {}) do
    for _, value in ipairs({ item.path, item.id }) do
      if
        value and (arglead == "" or vim.startswith(tostring(value), prefix) or vim.startswith(tostring(value), arglead))
      then
        if not seen[value] then
          seen[value] = true
          table.insert(result, value)
        end
      end
    end
  end
  for _, path in ipairs(candidates) do
    local display = path
    if prefix == "" or vim.startswith(path, prefix) or vim.startswith(display, arglead) then
      if not seen[display] then
        seen[display] = true
        table.insert(result, display)
      end
    end
  end
  table.sort(result)
  return result
end

function M.relative_path(path)
  local absolute = normalize(path)
  local root = M.root()
  if not absolute or not root then
    return path
  end
  local canonical_absolute = util.canonical_path(absolute) or absolute
  local canonical_root = util.canonical_path(root) or normalize(root)
  if not canonical_root then
    return path
  end
  if canonical_absolute == canonical_root then
    return "."
  end
  if util.path_is_within(canonical_absolute, canonical_root) then
    return canonical_absolute:sub(#canonical_root + 2)
  end
  return path
end

function M.current()
  return state.get().workspace
end

return M
