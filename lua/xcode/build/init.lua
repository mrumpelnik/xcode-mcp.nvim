local config = require("xcode.config")
local mcp = require("xcode.mcp")
local operations = require("xcode.operations")
local state = require("xcode.state")
local workspace = require("xcode.project.workspace")
local notify = require("xcode.ui.notify")
local quickfix = require("xcode.ui.quickfix")
local scratch = require("xcode.ui.scratch")
local util = require("xcode.util")
local artifact = require("xcode.artifacts")

local M = {}
local LOG_SCRATCH_ID = "xcode.build_log"
local MAX_LOG_BYTES = 10 * 1024 * 1024

local function parse_build_status(value)
  if type(value) ~= "string" then
    return false
  end
  local status = vim.trim(value):lower():gsub("[_%-]+", " "):gsub("%s+", " ")
  if status == "" then
    return false
  end
  if
    status:find("fail", 1, true)
    or status:find("error", 1, true)
    or status:find("unsuccess", 1, true)
    or status:find("not successful", 1, true)
    or status:find("cancel", 1, true)
    or status:find("abort", 1, true)
    or status:find("not run", 1, true)
  then
    return false
  end
  if
    status == "success"
    or status == "succeeded"
    or status == "pass"
    or status == "passed"
    or status:find("successfully", 1, true)
    or status:find("successful", 1, true)
    or status:find("succeeded", 1, true)
    or status:find("passed", 1, true)
  then
    return true
  end
  return false
end

local function success_of(result)
  local nested = type(result) == "table" and (result.buildResult or result.result) or nil
  local value = util.first(result, { "success", "succeeded", "buildSucceeded", "passed" })
  if value == nil then
    value = util.first(nested, { "success", "succeeded", "buildSucceeded", "passed" })
  end
  if value ~= nil then
    return value == true
  end

  local status = util.first(result, { "status", "outcome", "buildResult" })
  if status == nil and type(result) == "table" and type(result.result) == "string" then
    status = result.result
  end
  if status == nil then
    status = util.first(nested, { "status", "outcome", "result", "buildResult" })
  end
  if status ~= nil then
    return parse_build_status(status)
  end

  -- An issue count or an empty result is not an authoritative build outcome.
  -- Treating either as success hides cancelled and malformed MCP responses.
  return false
end

local function full_log_path(result)
  local path = artifact.path(result, "full_log_path")
  return artifact.safe_path(path, "full_log_path")
end

local function read_full_log(path)
  local lines = artifact.read(path, { kind = "full_log_path", max_bytes = MAX_LOG_BYTES })
  return lines
end

local function format_entry(entry)
  if type(entry) == "string" then
    return entry
  end
  if type(entry) ~= "table" then
    return tostring(entry)
  end
  local location = entry.location or entry.sourceLocation or {}
  local path = entry.path or entry.filePath or location.path
  local line = entry.line or entry.lineNumber or location.line
  local message = entry.message or entry.description or entry.text or entry.title
  local prefix = ""
  if path then
    prefix = path
    if line then
      prefix = prefix .. ":" .. tostring(line)
      if entry.column or entry.columnNumber or location.column then
        prefix = prefix .. ":" .. tostring(entry.column or entry.columnNumber or location.column)
      end
    end
    prefix = prefix .. ": "
  end
  return prefix .. tostring(message or vim.inspect(entry))
end

local function result_lines(result)
  if type(result) ~= "table" then
    return scratch.lines(result)
  end
  local path = full_log_path(result)
  if path then
    local lines = read_full_log(path)
    if lines then
      return lines
    end
  end

  local function format_log_entries(entries)
    local lines = {}
    for _, entry in ipairs(entries) do
      if type(entry) == "table" and type(entry.emittedIssues) == "table" then
        if entry.buildTask then
          table.insert(lines, tostring(entry.buildTask))
        end
        for _, issue in ipairs(entry.emittedIssues) do
          table.insert(lines, format_entry(issue))
        end
      else
        table.insert(lines, format_entry(entry))
      end
    end
    return lines
  end

  for _, key in ipairs({
    "buildLogEntries",
    "log",
    "output",
    "text",
    "consoleOutput",
    "entries",
    "messages",
    "lines",
  }) do
    if result[key] ~= nil then
      if type(result[key]) == "table" then
        return format_log_entries(result[key])
      end
      return scratch.lines(result[key])
    end
  end

  return vim.split(vim.inspect(result), "\n", { plain = true })
end

local function analyze_build(build_result, log_result)
  local analysis = quickfix.analyze(log_result)
  local issues = analysis.items
  if #issues == 0 then
    local fallback = quickfix.analyze(build_result)
    issues = fallback.items
    if analysis.total == 0 then
      analysis = fallback
    end
  end
  if analysis.total == 0 and analysis.errors == 0 and analysis.warnings == 0 then
    analysis.errors, analysis.warnings = quickfix.count(issues)
  end
  return analysis, issues
end

local function report_build(success, issues, errors, warnings)
  if not success then
    if config.get().quickfix.open_on_error and #issues > 0 then
      quickfix.set(issues, "Xcode Build", true)
    elseif #issues == 0 then
      quickfix.clear(true)
    end
    if errors > 0 then
      local message = "Build failed — " .. errors .. " error" .. (errors == 1 and "" or "s")
      if warnings > 0 then
        message = message .. ", " .. warnings .. " warning" .. (warnings == 1 and "" or "s")
      end
      notify.error(message)
    else
      notify.error("Build failed")
    end
    return
  end

  quickfix.clear(true)
  notify.info("Build succeeded")
end

local function request_may_still_be_running(err)
  return mcp.may_still_be_running(err)
end

local function mark_uncertain(operation, err, details)
  operations.uncertain("build", operation, err, details, mcp.error_message)
end

local function finish_build(build_result, build_err, callback, request_context, operation, build_context)
  local build_uncertain = request_may_still_be_running(build_err)
  if build_uncertain then
    operations.mark_build_uncertain(operation, build_err, mcp.error_message)
  else
    operations.confirm_build_completion(operation)
  end
  if not state.matches_workspace_context(request_context) then
    if build_uncertain then
      mark_uncertain(operation, build_err)
      callback({ result = build_result, stale = true, uncertain = true, success = false }, build_err)
      return
    end
    callback({ result = build_result, stale = true, success = false }, state.stale_error("Xcode build"))
    return
  end
  if build_uncertain then
    -- Do this before asking for the log. A successful GetBuildLog response
    -- cannot prove that the timed-out BuildProject request stopped.
    mark_uncertain(operation, build_err)
  else
    operations.update("build", operation, { phase = "collecting diagnostics" })
  end
  local success = not build_err and success_of(build_result)
  local latest = {
    success = success,
    result = build_result,
    error = build_err and mcp.error_message(build_err) or nil,
    full_log_path = full_log_path(build_result),
    issues = {},
    log = nil,
    context = vim.deepcopy(build_context),
    build_for_testing = build_context and build_context.build_for_testing == true,
    artifacts = artifact.collect(build_result),
  }

  local function finish_with_log(log_result, log_err)
    local log_uncertain = request_may_still_be_running(log_err)
    local uncertain = build_uncertain or log_uncertain
    local uncertain_error = (build_uncertain and build_err) or (log_uncertain and log_err) or build_err or log_err
    if not state.matches_workspace_context(request_context) then
      if uncertain then
        mark_uncertain(operation, uncertain_error or log_err)
        callback({ result = build_result, stale = true, uncertain = true, success = false }, uncertain_error)
        return
      end
      callback({ result = build_result, stale = true, success = success }, state.stale_error("Xcode build"))
      return
    end
    latest.log = log_result
    latest.full_log_path = latest.full_log_path or full_log_path(log_result)
    for key, value in pairs(artifact.collect(log_result)) do
      latest.artifacts[key] = latest.artifacts[key] or value
    end
    latest.full_log_path = latest.full_log_path or latest.artifacts.full_log_path
    local analysis, issues = analyze_build(build_result, log_result)
    latest.issues = issues
    latest.diagnostics_error = log_err and mcp.error_message(log_err) or nil
    if uncertain then
      latest.success = false
      latest.uncertain = true
      state.update({ last_build = latest })
      mark_uncertain(operation, uncertain_error or log_err, {
        success = false,
        artifacts = latest.artifacts,
      })
      notify.warn("Build request ended before Xcode confirmed completion; the operation may still be running")
      if callback then
        callback(latest, uncertain_error or log_err)
      end
      return
    end
    state.update({ last_build = latest })
    operations.finish("build", operation, {
      phase = success and "completed" or "failed",
      success = success,
      artifacts = latest.artifacts,
      diagnostics_error = latest.diagnostics_error,
    })
    report_build(success, issues, analysis.errors, analysis.warnings)
    if log_err then
      notify.warn("Build completed, but Xcode diagnostics could not be retrieved: " .. latest.diagnostics_error)
    end
    if callback then
      -- Diagnostics are supplementary to the build outcome. A successful
      -- build remains a successful callback even when GetBuildLog fails;
      -- callers can inspect diagnostics_error for that secondary failure.
      callback(latest, build_err)
    end
  end

  -- Fetch structured issues after every build. Xcode's build result contains
  -- the outcome, while GetBuildLog is the authoritative diagnostics surface.
  workspace.call("GetBuildLog", { severity = "remark" }, function(log_result, log_err, log_context)
    if not state.matches_workspace_context(log_context) then
      local uncertain_error = (request_may_still_be_running(build_err) and build_err)
        or (request_may_still_be_running(log_err) and log_err)
        or build_err
        or log_err
      if request_may_still_be_running(build_err) or request_may_still_be_running(log_err) then
        mark_uncertain(operation, uncertain_error)
        callback({ result = build_result, stale = true, uncertain = true, success = false }, uncertain_error)
        return
      end
      callback({ result = build_result, stale = true, success = success }, state.stale_error("Xcode build"))
      return
    end
    finish_with_log(log_result, log_err)
  end)
end

local normalize_build_call = util.normalize_call

local function start_build(options, callback)
  workspace.require_selected(function(current, err)
    if err then
      callback(nil, err)
      return
    end
    if require("xcode.build.clean").is_running() then
      local clean_error = { message = "cannot build while xcodebuild clean is in progress", code = "clean_in_progress" }
      notify.warn(clean_error.message)
      callback(nil, clean_error)
      return
    end
    local build_guard = operations.build_guard()
    local current_build = operations.current("build")
    if build_guard and (not current_build or current_build.id ~= build_guard.id) then
      local build_error = {
        message = "cannot build while an earlier Xcode MCP build is still outstanding",
        code = "build_in_progress",
        operation = vim.deepcopy(build_guard),
      }
      notify.warn(build_error.message)
      callback(nil, build_error)
      return
    end
    workspace.warn_if_buffer_outside()
    local build_context = state.context_snapshot({ build_for_testing = options.build_for_testing == true })
    local operation, operation_err = operations.begin("build", build_context, {
      build_for_testing = options.build_for_testing == true,
    })
    if operation_err then
      notify.warn(operation_err.message)
      callback(nil, operation_err)
      return
    end
    local guarded, guard_error = operations.begin_build_guard(operation)
    if not guarded then
      operations.finish("build", operation, { phase = "failed", success = false })
      notify.warn(guard_error.message)
      callback(nil, guard_error)
      return
    end
    local request_context = build_context.key
    local scheme = current.scheme and (" " .. current.scheme) or ""
    local label = options.build_for_testing == true and "Building for testing" or "Building"
    notify.info(label .. scheme .. "…")
    operations.update("build", operation, { phase = "running" })
    local args = {}
    if options.build_for_testing == true then
      args.buildForTesting = true
    end
    workspace.call("BuildProject", args, function(result, build_err, context)
      finish_build(result, build_err, callback, context or request_context, operation, build_context)
    end)
  end)
end

function M.build(first, second)
  local options, callback = normalize_build_call(first, second)
  return start_build(options, callback)
end

function M.build_for_testing(first, second)
  local options, callback = normalize_build_call(first, second)
  options = vim.tbl_extend("force", {}, options, { build_for_testing = true })
  return start_build(options, callback)
end

function M.repeat_last(callback)
  callback = callback or function() end
  local last = state.get().last_build
  if type(last) ~= "table" then
    local err = { message = "no previous Xcode build to repeat", code = "no_previous_operation" }
    notify.warn(err.message)
    callback(nil, err)
    return
  end
  if last.context and not state.matches_workspace_context(last.context) then
    local err = state.stale_error("Xcode repeated build")
    callback(nil, err)
    return
  end
  return M.build({ build_for_testing = last.build_for_testing == true }, callback)
end

function M.artifacts(result)
  result = result or state.get().last_build
  return artifact.collect(result)
end

function M.read_artifact(kind, callback, result)
  callback = callback or function() end
  local path = artifact.path(result or state.get().last_build, kind)
  artifact.read_async(path, { kind = kind }, callback)
end

function M.open_artifact(kind, result)
  return artifact.open_from_result(result or state.get().last_build, kind)
end

function M.log(callback)
  callback = callback or function() end
  local request_context = state.context_key()
  workspace.call("GetBuildLog", { severity = "remark" }, function(result, err, context)
    if not state.matches_workspace_context(context or request_context) then
      callback(nil, state.stale_error("Xcode build log"))
      return
    end
    if err then
      notify.error("could not retrieve build log: " .. mcp.error_message(err))
      callback(nil, err)
      return
    end
    scratch.open(LOG_SCRATCH_ID, "Xcode Build Log", result_lines(result), { filetype = "xcode-build" })
    callback(result, nil)
  end)
end

function M.toggle_log()
  return scratch.toggle(LOG_SCRATCH_ID, M.log)
end

function M.errors(callback)
  callback = callback or function() end
  local request_context = state.context_key()
  workspace.call("GetBuildLog", { severity = "error" }, function(result, err, context)
    if not state.matches_workspace_context(context or request_context) then
      callback(nil, state.stale_error("Xcode build errors"))
      return
    end
    if err then
      notify.error("could not retrieve build errors: " .. mcp.error_message(err))
      callback(nil, err)
      return
    end
    local items = quickfix.from_result(result, "Xcode Errors", true)
    if #items == 0 then
      notify.info("No Xcode build errors")
    end
    callback(items, nil)
  end)
end

M.success_of = success_of
M.result_lines = result_lines
M.full_log_path = full_log_path
return M
