local config = require("xcode.config")
local mcp = require("xcode.mcp")
local operations = require("xcode.operations")
local state = require("xcode.state")
local workspace = require("xcode.project.workspace")
local notify = require("xcode.ui.notify")
local select = require("xcode.ui.select")
local util = require("xcode.util")
local artifacts = require("xcode.artifacts")

local M = {}
local refresh_timer
local refresh_generation = 0

local path_keys = {
  "previewSnapshotPath",
  "renderedPreviewPath",
  "renderedImagePath",
  "renderedOutputPath",
  "outputPath",
  "imagePath",
  "previewPath",
  "snapshotPath",
  "renderedPreview",
  "path",
}

local function rendered_path(result)
  if type(result) ~= "table" then
    return nil
  end
  for _, key in ipairs(path_keys) do
    if type(result[key]) == "string" and result[key] ~= "" then
      return result[key]
    end
  end
  for _, key in ipairs({ "renderedPreview", "renderedOutput", "output", "preview" }) do
    if type(result[key]) == "table" then
      local nested = rendered_path(result[key])
      if nested then
        return nested
      end
    end
  end
  return nil
end

local function render_error_message(result)
  if type(result) ~= "table" then
    return nil
  end

  local errors = result.errors or result.error
  if type(errors) ~= "table" then
    return type(errors) == "string" and errors or nil
  end
  if not vim.islist(errors) then
    errors = { errors }
  end

  local messages = {}
  for _, item in ipairs(errors) do
    local message = type(item) == "table" and (item.message or item.error) or item
    if message ~= nil and tostring(message) ~= "" then
      table.insert(messages, tostring(message))
    end
  end
  return #messages > 0 and table.concat(messages, "\n") or nil
end

local function current_file()
  local path = vim.api.nvim_buf_get_name(0)
  if path == "" then
    return nil
  end
  return path
end

local function mask_source(source)
  local masked = {}
  local index = 1
  local length = #source
  local block_comment_depth = 0
  local string_delimiter

  local function mask(start, count)
    for offset = 0, count - 1 do
      local character = source:sub(start + offset, start + offset)
      masked[start + offset] = character == "\n" and "\n" or " "
    end
  end

  while index <= length do
    local character = source:sub(index, index)
    local next_two = source:sub(index, index + 1)

    if block_comment_depth > 0 then
      if next_two == "/*" then
        block_comment_depth = block_comment_depth + 1
        mask(index, 2)
        index = index + 2
      elseif next_two == "*/" then
        block_comment_depth = block_comment_depth - 1
        mask(index, 2)
        index = index + 2
      else
        mask(index, 1)
        index = index + 1
      end
    elseif string_delimiter then
      if source:sub(index, index + #string_delimiter - 1) == string_delimiter then
        mask(index, #string_delimiter)
        index = index + #string_delimiter
        string_delimiter = nil
      elseif character == "\\" and string_delimiter == '"' then
        mask(index, math.min(2, length - index + 1))
        index = index + 2
      else
        mask(index, 1)
        index = index + 1
      end
    elseif next_two == "//" then
      local newline = source:find("\n", index + 2, true) or (length + 1)
      mask(index, newline - index)
      index = newline
    elseif next_two == "/*" then
      block_comment_depth = 1
      mask(index, 2)
      index = index + 2
    elseif source:sub(index, index + 2) == '"""' then
      string_delimiter = '"""'
      mask(index, 3)
      index = index + 3
    elseif character == '"' then
      string_delimiter = '"'
      mask(index, 1)
      index = index + 1
    else
      masked[index] = character
      index = index + 1
    end
  end

  return table.concat(masked)
end

local function line_number(source, position)
  local _, count = source:sub(1, position):gsub("\n", "")
  return count + 1
end

local function add_definition(definitions, seen, definition)
  if seen[definition.position] then
    return
  end
  seen[definition.position] = true
  table.insert(definitions, definition)
end

local function preview_label(source, end_position)
  local rest = source:sub(end_position + 1)
  local label = rest:match('^%s*%(%s*"([^"]*)"')
  if label and label ~= "" then
    return '#Preview("' .. label .. '")'
  end
  return "#Preview"
end

local function scan_definitions(source)
  local masked = mask_source(source)
  local definitions = {}
  local seen = {}
  local position = 1

  while true do
    local start_position, end_position = masked:find("#Preview", position, true)
    if not start_position then
      break
    end
    local before = masked:sub(start_position - 1, start_position - 1)
    local after = masked:sub(end_position + 1, end_position + 1)
    if not before:match("[%w_]") and not after:match("[%w_]") then
      add_definition(definitions, seen, {
        kind = "macro",
        position = start_position,
        line = line_number(source, start_position),
        label = preview_label(source, end_position),
      })
    end
    position = end_position + 1
  end

  for _, keyword in ipairs({ "struct", "class", "enum" }) do
    position = 1
    while true do
      local start_position, end_position, name = masked:find("%f[%a]" .. keyword .. "%s+([%a_][%w_]*)", position)
      if not start_position then
        break
      end

      local opening_brace = masked:find("{", end_position + 1, true)
      local header_end = opening_brace or (masked:find("\n", end_position + 1, true) or (#masked + 1))
      local header = masked:sub(end_position + 1, header_end - 1)
      if header:find(":%s*[^{}]*PreviewProvider") then
        add_definition(definitions, seen, {
          kind = "provider",
          position = start_position,
          line = line_number(source, start_position),
          label = name .. " — PreviewProvider",
        })
      end
      position = end_position + 1
    end
  end

  table.sort(definitions, function(left, right)
    return left.position < right.position
  end)
  for index, definition in ipairs(definitions) do
    definition.index = index - 1
  end
  return definitions
end

local function current_definitions()
  local lines = vim.api.nvim_buf_get_lines(0, 0, -1, false)
  return scan_definitions(table.concat(lines, "\n"))
end

local function format_definition(definition)
  return string.format("%d  %s — line %d", definition.index, definition.label, definition.line)
end

function M.display(path, result, handler)
  if not path then
    return false
  end

  local preview_config = config.get().preview
  handler = handler or preview_config.handler
  if not handler then
    local opened, open_error = M.open(path)
    if not opened and open_error then
      notify.error("could not open rendered preview: " .. tostring(open_error))
    end
    return opened == true
  end

  local ok, handled, handler_error = pcall(handler, path, result)
  if not ok then
    notify.error("preview handler failed: " .. tostring(handled))
    return false
  end
  if handled == false and handler_error then
    notify.warn("preview display unavailable: " .. tostring(handler_error))
    return false
  end
  return handled ~= false
end

function M.open(path)
  if type(path) ~= "string" or path == "" then
    return false, "Xcode returned no preview image path"
  end
  path = artifacts.safe_path(path, "preview_image_path")
  if not path then
    return false, "Xcode returned an unsafe preview image path"
  end
  local uv = vim.uv or vim.loop
  local stat = uv and uv.fs_stat(path) or nil
  if not stat or stat.type ~= "file" then
    return false, "Xcode returned a preview path that is not a readable file"
  end
  if vim.fn.executable("open") ~= 1 then
    return false, "the macOS open command is not available"
  end

  local job = vim.fn.jobstart({ "open", path }, { detach = true })
  if type(job) ~= "number" or job <= 0 then
    return false, "could not open the rendered preview"
  end
  return true
end

local variant_options = {
  color_scheme = {
    group = "Color Scheme",
    values = {
      light = "Light Appearance",
      dark = "Dark Appearance",
    },
  },
  orientation = {
    group = "Orientation",
    values = {
      portrait = "Portrait",
      landscapeleft = "Landscape Left",
      landscaperight = "Landscape Right",
    },
  },
}

local function normalized_variant_value(value)
  if type(value) ~= "string" then
    return nil
  end
  return value:lower():gsub("[^%a%d]", "")
end

local function resolve_option(value, name, opts)
  if type(value) ~= "function" then
    return value
  end

  local ok, resolved = pcall(value, opts)
  if not ok then
    notify.error("preview " .. name .. " option failed: " .. tostring(resolved))
    return nil
  end
  return resolved
end

local function configured_option(opts, name)
  if opts[name] ~= nil then
    return opts[name]
  end
  return config.get().preview[name]
end

local function raw_variant_overrides(opts)
  local configured = config.get().preview.variant_overrides
  local requested = opts.variant_overrides
  if requested == nil then
    return configured
  end
  if type(configured) == "table" and type(requested) == "table" then
    return vim.tbl_extend("force", {}, configured, requested)
  end
  return requested
end

local function preview_variant_overrides(opts)
  local overrides = {}
  for name, option in pairs(variant_options) do
    local value = resolve_option(configured_option(opts, name), name, opts)
    if value ~= nil and value ~= false then
      local normalized = normalized_variant_value(value)
      local mapped = normalized and option.values[normalized]
      if mapped then
        overrides[option.group] = mapped
      else
        notify.warn("unsupported preview " .. name .. ": " .. tostring(value))
      end
    end
  end

  local raw = raw_variant_overrides(opts)
  if type(raw) == "table" then
    for group, value in pairs(raw) do
      overrides[group] = value
    end
  end

  return next(overrides) and overrides or nil
end

local function render_args(source_path, opts)
  local args = {
    sourceFilePath = source_path,
    previewDefinitionIndexInFile = opts.definition_index or config.get().preview.definition_index or 0,
  }
  if opts.canvas_control_overrides then
    args.previewCanvasControlOverrides = opts.canvas_control_overrides
  end
  if opts.localization then
    args.previewLocalizationOverride = opts.localization
  end
  local variant_overrides = preview_variant_overrides(opts)
  if variant_overrides then
    args.previewVariantOverrides = variant_overrides
  end
  if opts.timeout then
    args.timeout = opts.timeout
  end
  return args
end

local function handle_render_result(source_file, result, err, callback, handler, render_options)
  if err then
    notify.error("preview rendering failed: " .. mcp.error_message(err))
    callback(nil, err)
    return
  end

  local path = rendered_path(result)
  if path then
    local safe_path = artifacts.safe_path(path, "preview_image_path")
    if not safe_path then
      local path_err = {
        message = "Xcode returned an unsafe preview image path",
        tool = "RenderPreview",
        raw = result,
      }
      notify.error("preview rendering failed: " .. path_err.message)
      callback(nil, path_err, result)
      return
    end
    path = safe_path
  end
  state.update({
    last_preview = {
      path = path,
      result = result,
      source_file = source_file,
      options = vim.deepcopy(render_options or {}),
      context = state.context_snapshot(),
    },
  })
  if path then
    notify.info("Preview rendered: " .. path)
    M.display(path, result, handler)
  else
    local message = render_error_message(result)
    if message then
      local render_err = { message = message, tool = "RenderPreview", raw = result }
      notify.error("preview rendering failed: " .. message)
      callback(nil, render_err, result)
      return
    end
    local render_err = { message = "Xcode returned no preview image path", tool = "RenderPreview", raw = result }
    notify.warn("Preview rendered, but Xcode returned no image path")
    callback(nil, render_err, result)
    return
  end
  callback(path, nil, result)
end

local function request_may_still_be_running(err)
  return mcp.may_still_be_running(err)
end

function M.render(source_file, opts, callback)
  opts = opts or {}
  callback = callback or function() end
  local explicit_source_file = source_file ~= nil and source_file ~= ""
  source_file = source_file or current_file()
  if not source_file then
    local err = { message = "the current buffer has no file" }
    notify.error(err.message)
    callback(nil, err)
    return
  end

  return workspace.require_selected(function(_, selection_err)
    if selection_err then
      callback(nil, selection_err)
      return
    end
    local source_inside, absolute_source_file, root = workspace.path_in_project(source_file)
    if not root or source_inside ~= true then
      local err = {
        message = explicit_source_file and "requested preview source file is outside the selected Xcode project root"
          or "current buffer is outside the selected Xcode project root",
        code = "outside_project",
        path = source_file,
      }
      callback(nil, err)
      return
    end
    local relative_source_file = workspace.relative_path(absolute_source_file)
    if
      type(relative_source_file) ~= "string"
      or relative_source_file == ""
      or relative_source_file:sub(1, 1) == "/"
    then
      local err = {
        message = "could not make the preview source file project-relative",
        code = "outside_project",
        path = source_file,
      }
      callback(nil, err)
      return
    end
    source_file = absolute_source_file
    local render_context = state.context_snapshot()
    local operation, operation_err = operations.begin("preview", render_context, {
      definition_index = opts.definition_index,
    })
    if operation_err then
      notify.warn(operation_err.message)
      callback(nil, operation_err)
      return
    end
    local args = render_args(relative_source_file, opts)
    notify.info("Rendering preview…")
    operations.update("preview", operation, { phase = "running" })
    local request_context = render_context.key
    local function finish(value, render_err, result)
      local uncertain = request_may_still_be_running(render_err)
      local phase = uncertain and "uncertain"
        or (render_err and (render_err.timeout and "timed out" or "failed") or "completed")
      operations.finish("preview", operation, {
        phase = phase,
        success = render_err == nil,
        uncertain = uncertain or nil,
        error = render_err and mcp.error_message(render_err) or nil,
      })
      if request_may_still_be_running(render_err) then
        notify.warn("Preview request ended before Xcode confirmed completion; the operation may still be running")
      end
      callback(value, render_err, result)
    end
    workspace.call("RenderPreview", args, function(result, err, context)
      if not state.matches_workspace_context(context or request_context) then
        if request_may_still_be_running(err) then
          finish(nil, err, result)
          return
        end
        finish(nil, state.stale_error("Xcode preview render"), result)
        return
      end
      handle_render_result(source_file, result, err, finish, opts.handler, opts)
    end)
  end)
end

local function render_options(opts, definition_index)
  return vim.tbl_extend("force", {}, opts, { definition_index = definition_index })
end

function M.preview(callback, opts)
  if type(callback) == "table" then
    local options = callback
    callback = type(opts) == "function" and opts or nil
    opts = options
  end
  callback = callback or function() end
  opts = opts or {}

  local definition_index = opts.definition_index
  if definition_index == nil then
    definition_index = config.get().preview.definition_index
  end
  if definition_index ~= nil then
    return M.render(nil, render_options(opts, definition_index), callback)
  end

  local definitions = current_definitions()
  if #definitions <= 1 then
    return M.render(nil, render_options(opts, definitions[1] and definitions[1].index or 0), callback)
  end

  select.select(definitions, {
    prompt = "Select SwiftUI Preview",
    kind = "xcode-preview",
    format_item = format_definition,
  }, function(definition)
    if not definition then
      callback(nil, { message = "preview selection cancelled" })
      return
    end
    M.render(nil, render_options(opts, definition.index), callback)
  end)
end

function M.refresh_last(callback)
  callback = callback or function() end
  local last = state.get().last_preview
  local current = current_file()
  if type(last) ~= "table" or not last.source_file or not current or not util.same_path(last.source_file, current) then
    local err = { message = "no preview is available for the current buffer", code = "no_preview" }
    callback(nil, err)
    return
  end
  if last.context and not state.matches_workspace_context(last.context) then
    callback(nil, state.stale_error("Xcode preview refresh"))
    return
  end
  return M.render(last.source_file, vim.deepcopy(last.options or {}), callback)
end

M.refresh = M.refresh_last

function M.setup()
  refresh_generation = refresh_generation + 1
  if refresh_timer then
    pcall(function()
      refresh_timer:stop()
      refresh_timer:close()
    end)
    refresh_timer = nil
  end
  local group = vim.api.nvim_create_augroup("XcodePreviewRefresh", { clear = true })
  vim.api.nvim_create_autocmd("BufWritePost", {
    group = group,
    pattern = "*",
    callback = function(args)
      local preview_config = config.get().preview or {}
      if preview_config.refresh_on_save ~= true then
        return
      end
      local last = state.get().last_preview
      local path = vim.api.nvim_buf_get_name(args.buf)
      if type(last) ~= "table" or not last.source_file or path == "" or not util.same_path(last.source_file, path) then
        return
      end
      refresh_generation = refresh_generation + 1
      local generation = refresh_generation
      if refresh_timer then
        pcall(function()
          refresh_timer:stop()
          refresh_timer:close()
        end)
      end
      refresh_timer = vim.uv.new_timer()
      local delay = math.max(0, tonumber(preview_config.refresh_debounce_ms) or 250)
      refresh_timer:start(delay, 0, function()
        vim.schedule(function()
          if generation ~= refresh_generation then
            return
          end
          if refresh_timer then
            pcall(function()
              refresh_timer:close()
            end)
            refresh_timer = nil
          end
          M.refresh_last()
        end)
      end)
    end,
    desc = "Refresh the last Xcode preview after saving its source",
  })
end

M.rendered_path = rendered_path
M.render_error_message = render_error_message
M.scan_definitions = scan_definitions
M.find_definitions = current_definitions
return M
