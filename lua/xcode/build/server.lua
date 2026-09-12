local config = require("xcode.config")
local scratch = require("xcode.ui.scratch")
local state = require("xcode.state")
local util = require("xcode.util")

local M = {}

local STATUS_ID = "xcode.build_server.status"
local DEFAULT_COMMAND = "xcode-build-server"
local EVENT = "XcodeBuildServerSync"
local TERMINATION_GRACE_SEC = 0.25

local next_generation = 0
local active_request
local pending_requests = {}
local last_result
local last_result_context

local function current_context_key()
  return state.workspace_context_key(state.get().workspace)
end

local observed_context_key = current_context_key()

local function close_timer(timer)
  if not timer then
    return
  end
  pcall(function()
    timer:stop()
    timer:close()
  end)
end

local function trim(value)
  if type(value) ~= "string" then
    return nil
  end
  value = vim.trim(value)
  return value ~= "" and value or nil
end

local function normalize(path, base)
  return util.normalize_path(trim(path), base)
end

local function build_server_options()
  return config.get().build_server or {}
end

local function request_timeout_sec()
  return math.max(0, tonumber(build_server_options().timeout_sec) or 120)
end

local function configured_command()
  return trim(build_server_options().command) or DEFAULT_COMMAND
end

local function resolve(command)
  command = trim(command or configured_command())
  if not command then
    return nil
  end

  local ok, executable = pcall(vim.fn.exepath, command)
  if ok and type(executable) == "string" and executable ~= "" then
    executable = util.canonical_path(executable)
    if executable and vim.fn.executable(executable) == 1 then
      return executable
    end
  end

  if command:find("/", 1, true) and vim.fn.executable(command) == 1 then
    return util.canonical_path(command)
  end
  return nil
end

function M.resolve_executable(command)
  return resolve(command)
end

local function path_kind(path)
  local lower = path:lower()
  if lower:match("%.xcworkspace$") then
    return "workspace"
  end
  if lower:match("%.xcodeproj$") then
    return "project"
  end
  return nil
end

local function is_internal_workspace(path)
  return path:lower():match("%.xcodeproj/[^/]+%.xcworkspace$") ~= nil
end

local function active_scheme(value)
  if type(value) == "table" then
    return trim(value.schemeName or value.name or value.displayName or value.title)
  end
  return trim(value)
end

local function current_target()
  local current = state.get().workspace
  if type(current) ~= "table" then
    return nil,
      {
        status = "skipped",
        reason = "no_workspace",
        error = "no Xcode workspace or project is selected",
      }
  end

  local path = normalize(current.path)
  if not path then
    return nil,
      {
        status = "skipped",
        reason = "no_workspace_path",
        error = "the selected Xcode workspace has no path",
      }
  end

  local kind = path_kind(path)
  local root = normalize(vim.fs.dirname(path))
  if not kind or is_internal_workspace(path) then
    return {
      path = path,
      root = root,
      scheme = active_scheme(current.scheme or current.activeScheme),
    }, {
      status = "skipped",
      reason = "unsupported_path",
      error = "SwiftPM-only and unsupported paths are skipped; xcode-build-server supports .xcodeproj and .xcworkspace paths only",
    }
  end

  local scheme = active_scheme(current.scheme or current.activeScheme)
  local target = {
    kind = kind,
    path = path,
    root = root,
    scheme = scheme,
    config_path = root and root .. "/buildServer.json" or nil,
  }
  if not scheme then
    return target,
      {
        status = "failure",
        reason = "missing_scheme",
        error = "the selected Xcode workspace has no active scheme",
      }
  end
  return target
end

local function result_for(target, status, values)
  local result = vim.tbl_extend("force", {
    status = status,
    ok = status == "success",
    path = target and target.path or nil,
    project_path = target and target.kind == "project" and target.path or nil,
    workspace_path = target and target.kind == "workspace" and target.path or nil,
    project_root = target and target.root or nil,
    root = target and target.root or nil,
    scheme = target and target.scheme or nil,
    generated_path = target and target.config_path or nil,
    config_path = target and target.config_path or nil,
  }, values or {})
  result.ok = result.status == "success"
  return result
end

local function read_json(path)
  if not path or vim.fn.filereadable(path) ~= 1 then
    return nil, nil
  end

  local ok, lines = pcall(vim.fn.readfile, path)
  if not ok then
    return nil, tostring(lines)
  end
  local ok_decode, value = pcall(vim.json.decode, table.concat(lines, "\n"))
  if not ok_decode or type(value) ~= "table" then
    return nil, "could not parse " .. path
  end
  return value, nil
end

local function expected_config_paths(target)
  if target.kind == "project" then
    return {
      target.path,
      target.path .. "/project.xcworkspace",
    }
  end
  return { target.path }
end

local function config_matches(target, existing)
  if type(existing) ~= "table" then
    return false
  end

  local existing_scheme = trim(existing.scheme or existing.schemeName)
  if existing_scheme ~= target.scheme then
    return false
  end
  if existing.kind ~= nil and existing.kind ~= "xcode" then
    return false
  end

  local existing_path = existing.workspace or existing.project or existing.projectPath or existing.xcodeproj
  if type(existing_path) ~= "string" then
    return false
  end
  for _, expected in ipairs(expected_config_paths(target)) do
    if util.same_path(trim(existing_path), expected, target.root) then
      return true
    end
  end
  return false
end

local function existing_config(target)
  if not target or not target.config_path then
    return nil, nil
  end
  return read_json(target.config_path)
end

local function command_environment()
  local options = build_server_options()
  local environment = util.inherited_environment(options.env) or {}
  local developer_dir = trim(config.get().developer_dir)
  if developer_dir then
    environment.DEVELOPER_DIR = developer_dir
  end
  return next(environment) and environment or nil
end

local function automatic_enabled(options)
  if options.enabled == false then
    return false
  end
  if options.enabled == nil or options.enabled == "auto" then
    return resolve(options.command) ~= nil
  end
  return options.enabled == true
end

local function prepare(options)
  local target, target_error = current_target()
  if target_error then
    return nil,
      result_for(target, target_error.status, {
        reason = target_error.reason,
        error = target_error.error,
      })
  end

  local build_options = build_server_options()
  if options.automatic and build_options.enabled == false then
    return nil,
      result_for(target, "disabled", {
        reason = "disabled",
        error = "automatic build-server synchronization is disabled",
      })
  end

  local command = trim(build_options.command) or DEFAULT_COMMAND
  local executable = resolve(command)
  if not executable then
    return nil,
      result_for(target, "unavailable", {
        reason = "executable_missing",
        command = command,
        error = "could not find executable " .. command,
      })
  end

  if not target.root or target.root == "" then
    return nil,
      result_for(target, "failure", {
        reason = "missing_project_root",
        command = command,
        executable = executable,
        error = "could not determine the selected project root",
      })
  end

  if not options.force then
    local existing = existing_config(target)
    if existing and config_matches(target, existing) then
      return nil,
        result_for(target, "success", {
          command = command,
          executable = executable,
          unchanged = true,
          existing_scheme = trim(existing.scheme or existing.schemeName),
        })
    end
  end

  local args = { executable, "config" }
  table.insert(args, target.kind == "project" and "-project" or "-workspace")
  table.insert(args, target.path)
  table.insert(args, "-scheme")
  table.insert(args, target.scheme)
  return {
    target = target,
    args = args,
    command = command,
    executable = executable,
    options = options,
  }
end

local function publish(result, callbacks, context_key)
  result = vim.deepcopy(result)
  result.ok = result.status == "success"
  if not result.stale and result.status == "success" and result.unchanged ~= true then
    local ok, sourcekit = pcall(require, "xcode.build.sourcekit")
    if ok then
      local reload_ok, reload_result = pcall(sourcekit.reload, result.project_root or result.root)
      result.sourcekit = reload_ok and reload_result
        or {
          status = "failure",
          restarted = 0,
          error = tostring(reload_result),
        }
    else
      result.sourcekit = {
        status = "unavailable",
        restarted = 0,
        error = "SourceKit-LSP integration is unavailable",
      }
    end
  end
  if not result.stale then
    last_result = result
    last_result_context = context_key

    if vim.api and type(vim.api.nvim_exec_autocmds) == "function" then
      pcall(vim.api.nvim_exec_autocmds, "User", {
        pattern = EVENT,
        data = vim.deepcopy(result),
        modeline = false,
      })
    end
  end

  local error_value
  if not result.ok then
    error_value = {
      message = result.error or ("build-server synchronization " .. tostring(result.status)),
      status = result.status,
      result = vim.deepcopy(result),
    }
  end
  for _, callback in ipairs(callbacks or {}) do
    callback(vim.deepcopy(result), error_value and vim.deepcopy(error_value) or nil)
  end
end

local function next_request()
  return table.remove(pending_requests, 1)
end

local start_request

local function release_request(request)
  if active_request ~= request then
    return
  end
  close_timer(request.timer)
  close_timer(request.termination_timer)
  request.timer = nil
  request.termination_timer = nil
  request.process = nil
  active_request = nil

  local following = next_request()
  if following then
    start_request(following)
  end
end

local function complete_request(request, result)
  if active_request ~= request or request.completed then
    return false
  end
  close_timer(request.timer)
  request.timer = nil
  request.completed = true
  result.generation = request.generation
  result.reason = result.reason or request.options.reason
  result.force = request.options.force == true
  if not state.matches_workspace_context(request.context_key) then
    result = result_for(request.target, "skipped", {
      reason = "context_changed",
      error = "build-server synchronization became stale because the active Xcode context changed",
      stale = true,
      previous_status = result.status,
    })
    result.generation = request.generation
    result.force = request.options.force == true
  end
  publish(result, request.callbacks, request.context_key)
  if not request.process then
    release_request(request)
  end
  return true
end

local function finish_request(request, result)
  if complete_request(request, result) then
    release_request(request)
  end
end

local function terminate_request(request)
  if request.termination_started then
    return
  end
  request.termination_started = true
  local process = request.process
  if not process or type(process.kill) ~= "function" then
    release_request(request)
    return
  end

  pcall(process.kill, process, 15)
  local timer = vim.uv.new_timer()
  request.termination_timer = timer
  timer:start(TERMINATION_GRACE_SEC * 1000, 0, function()
    vim.schedule(function()
      if active_request ~= request or request.process ~= process then
        close_timer(timer)
        return
      end
      request.termination_timer = nil
      close_timer(timer)
      pcall(process.kill, process, 9)
      if active_request == request then
        request.process = nil
        release_request(request)
      end
    end)
  end)
end

local function cancel_pending(reason, message)
  local pending = pending_requests
  pending_requests = {}
  for _, request in ipairs(pending) do
    request.completed = true
    local result = result_for(request.target, "skipped", {
      reason = reason,
      error = message,
      stale = true,
    })
    result.generation = request.generation
    result.force = request.options.force == true
    publish(result, request.callbacks, request.context_key)
  end
end

local function supersede_active(reason, message)
  local request = active_request
  if not request then
    return
  end

  if not request.completed then
    complete_request(
      request,
      result_for(request.target, "skipped", {
        reason = reason,
        error = message,
        stale = true,
      })
    )
  end
  terminate_request(request)
end

local function process_result(request, process)
  if active_request ~= request then
    return
  end
  if request.completed then
    release_request(request)
    return
  end
  local target = request.target
  local code = type(process) == "table" and process.code or nil
  local stderr = type(process) == "table" and trim(process.stderr) or nil
  local stdout = type(process) == "table" and trim(process.stdout) or nil
  if code ~= 0 then
    finish_request(
      request,
      result_for(target, "failure", {
        reason = "command_failed",
        command = request.command,
        executable = request.executable,
        args = request.args,
        code = code,
        stdout = stdout,
        stderr = stderr,
        error = stderr or stdout or ("xcode-build-server exited with code " .. tostring(code)),
      })
    )
    return
  end

  local generated_config = read_json(target.config_path)
  if not config_matches(target, generated_config) then
    finish_request(
      request,
      result_for(target, "failure", {
        reason = "invalid_generated_config",
        command = request.command,
        executable = request.executable,
        args = request.args,
        code = code,
        stdout = stdout,
        stderr = stderr,
        error = "xcode-build-server did not create a matching buildServer.json",
      })
    )
    return
  end

  finish_request(
    request,
    result_for(target, "success", {
      command = request.command,
      executable = request.executable,
      args = request.args,
      code = code,
      stdout = stdout,
      stderr = stderr,
      unchanged = false,
      existing_scheme = trim(generated_config.scheme or generated_config.schemeName),
    })
  )
end

local function run_request(request)
  local ok, process_or_error = pcall(vim.system, request.args, {
    cwd = request.target.root,
    env = command_environment(),
    clear_env = true,
    text = true,
  }, function(process)
    vim.schedule(function()
      process_result(request, process)
    end)
  end)
  if not ok then
    complete_request(
      request,
      result_for(request.target, "failure", {
        reason = "could_not_start",
        command = request.command,
        executable = request.executable,
        args = request.args,
        error = "could not start xcode-build-server"
          .. (process_or_error and (": " .. tostring(process_or_error)) or ""),
      })
    )
    return
  end

  request.process = process_or_error
  local timeout = request_timeout_sec()
  if timeout <= 0 then
    return
  end
  local timer = vim.uv.new_timer()
  request.timer = timer
  timer:start(timeout * 1000, 0, function()
    vim.schedule(function()
      if active_request ~= request or request.timer ~= timer then
        close_timer(timer)
        return
      end
      close_timer(timer)
      request.timer = nil
      local completed = complete_request(
        request,
        result_for(request.target, "failure", {
          reason = "timeout",
          command = request.command,
          executable = request.executable,
          args = request.args,
          error = "xcode-build-server timed out after " .. tostring(timeout) .. " seconds",
        })
      )
      if completed then
        terminate_request(request)
      end
    end)
  end)
end

start_request = function(request)
  if not state.matches_workspace_context(request.context_key) then
    active_request = request
    complete_request(
      request,
      result_for(nil, "skipped", {
        reason = "context_changed",
        error = "build-server synchronization became stale because the active Xcode context changed",
        stale = true,
      })
    )
    return
  end

  local prepared, immediate = prepare(request.options)
  if immediate then
    active_request = request
    complete_request(request, immediate)
    return
  end

  request.target = prepared.target
  request.args = prepared.args
  request.command = prepared.command
  request.executable = prepared.executable
  active_request = request
  run_request(request)
end

local function normalize_sync_options(options, callback)
  if type(options) == "function" then
    return {}, options
  end
  if type(options) ~= "table" then
    return {}, callback
  end
  return options, callback
end

function M.sync(options, callback)
  options, callback = normalize_sync_options(options, callback)
  callback = callback or function() end
  local request_options = vim.deepcopy(options)
  if request_options.automatic ~= true and request_options.force == nil then
    request_options.force = true
  end

  next_generation = next_generation + 1
  local request = {
    generation = next_generation,
    options = request_options,
    callbacks = { callback },
    context_key = state.context_key(),
  }

  if active_request then
    -- A scheme/workspace change makes the current command obsolete. Stop it
    -- promptly and keep only the newest requested context in the queue.
    cancel_pending("superseded", "build-server synchronization was superseded by a newer request")
    table.insert(pending_requests, request)
    supersede_active("superseded", "build-server synchronization was superseded by a newer request")
    return request.generation
  end

  start_request(request)
  return request.generation
end

function M.on_workspace_open()
  local options = build_server_options()
  if options.sync_on_workspace_open == false then
    return nil
  end
  return M.sync({ automatic = true, reason = "workspace_open" })
end

function M.on_scheme_change()
  local options = build_server_options()
  if options.sync_on_scheme_change == false then
    return nil
  end
  return M.sync({ automatic = true, force = true, reason = "scheme_change" })
end

function M.last_result()
  if not state.matches_workspace_context(last_result_context) then
    return nil
  end
  return vim.deepcopy(last_result)
end

function M.is_available()
  return resolve(configured_command()) ~= nil
end

function M.status()
  local options = build_server_options()
  local target = current_target()
  local current = state.get().workspace
  local executable = resolve(options.command)
  local current_result = M.last_result()
  local existing, existing_error
  if target and target.config_path then
    existing, existing_error = existing_config(target)
  end

  local status = {
    command = configured_command(),
    enabled = options.enabled ~= false,
    automatic_sync = automatic_enabled(options),
    available = executable ~= nil,
    executable = executable,
    current_path = current and normalize(current.path) or nil,
    project_path = target and target.kind == "project" and target.path or nil,
    workspace_path = target and target.kind == "workspace" and target.path or nil,
    project_root = target and target.root or nil,
    scheme = target and target.scheme or active_scheme(current and current.scheme),
    config_path = target and target.config_path or nil,
    existing_scheme = existing and trim(existing.scheme or existing.schemeName) or nil,
    existing_path = existing and (existing.workspace or existing.project or existing.projectPath or existing.xcodeproj)
      or nil,
    existing_error = existing_error,
    last_result = current_result,
  }
  return status
end

if vim.api and type(vim.api.nvim_create_autocmd) == "function" then
  local context_group = vim.api.nvim_create_augroup("XcodeBuildServerContext", { clear = true })
  vim.api.nvim_create_autocmd("User", {
    group = context_group,
    pattern = "XcodeStateChanged",
    callback = function()
      local context_key = current_context_key()
      if context_key == observed_context_key then
        return
      end
      observed_context_key = context_key
      cancel_pending(
        "context_changed",
        "build-server synchronization became stale because the active Xcode context changed"
      )
      if active_request and not state.matches_workspace_context(active_request.context_key) then
        supersede_active(
          "context_changed",
          "build-server synchronization became stale because the active Xcode context changed"
        )
      end
    end,
  })
end

local function value(value, fallback)
  if value == nil or value == "" then
    return fallback
  end
  return (tostring(value):gsub("[\r\n]+", " "))
end

function M.show_status()
  local status = M.status()
  local automatic
  if not status.enabled then
    automatic = "disabled"
  elseif not status.available then
    automatic = "unavailable"
  elseif status.automatic_sync then
    automatic = "enabled"
  else
    automatic = "disabled"
  end

  local last = status.last_result
  local lines = {
    "Xcode Build Server",
    string.rep("─", 40),
    "Executable available  " .. (status.available and "yes" or "no"),
    "Resolved executable    " .. value(status.executable, "none"),
    "Automatic sync         " .. automatic,
    "MCP project/workspace  " .. value(status.current_path, "none"),
    "MCP scheme             " .. value(status.scheme, "none"),
    "Project root           " .. value(status.project_root, "none"),
    "buildServer.json       " .. value(status.config_path, "none"),
    "Existing scheme        " .. value(status.existing_scheme, "none"),
    "Last sync              " .. value(last and last.status, "none"),
  }
  if last and last.sourcekit then
    table.insert(lines, "SourceKit reload        " .. value(last.sourcekit.status, "none"))
    if last.sourcekit.restarted then
      table.insert(lines, "SourceKit clients       " .. tostring(last.sourcekit.restarted))
    end
  end
  if last and last.error then
    table.insert(lines, "Last error             " .. last.error)
  elseif last and last.sourcekit and last.sourcekit.error then
    table.insert(lines, "SourceKit error         " .. last.sourcekit.error)
  elseif status.existing_error then
    table.insert(lines, "Config read            " .. status.existing_error)
  end

  scratch.open(STATUS_ID, "Xcode Build Server", lines, { filetype = "xcode-build-server" })
  return status
end

return M
