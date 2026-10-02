local build = require("xcode.build")
local clean = require("xcode.build.clean")
local server = require("xcode.build.server")
local state = require("xcode.state")

local M = {}
local active_repair = false

local function make_result(target, status, values)
  local result = vim.tbl_extend("force", {
    status = status,
    ok = status == "success",
    path = target and target.path or nil,
    root = target and target.root or nil,
    scheme = target and target.scheme or nil,
  }, values or {})
  result.ok = result.status == "success"
  return result
end

local function finish(callback, result, err)
  callback(vim.deepcopy(result), err and vim.deepcopy(err) or nil)
end

local function failure(callback, target, reason, message, values)
  local result = make_result(
    target,
    "failure",
    vim.tbl_extend("force", {
      reason = reason,
      error = message,
    }, values or {})
  )
  finish(callback, result, { message = message, result = vim.deepcopy(result) })
end

function M.run(callback)
  callback = callback or function() end
  if active_repair then
    local result = make_result(nil, "failure", {
      reason = "repair_in_progress",
      error = "an LSP repair is already in progress",
    })
    callback(result, { message = result.error, result = vim.deepcopy(result) })
    return nil
  end
  active_repair = true
  local caller_callback = callback
  local completed = false
  callback = function(result, err)
    if completed then
      return
    end
    completed = true
    active_repair = false
    caller_callback(result, err)
  end

  local target, target_error = server.current_target()
  if target_error then
    failure(callback, target, target_error.reason, target_error.error, { status = target_error.status })
    return nil
  end

  local context_key = state.context_key()
  local function context_is_current()
    return state.matches_workspace_context(context_key)
  end

  local function finish_ready(mode, settings)
    if not context_is_current() then
      failure(
        callback,
        target,
        "context_changed",
        "LSP repair became stale because the active Xcode context changed",
        { stale = true }
      )
      return
    end

    local ok, sourcekit = pcall(require, "xcode.build.sourcekit")
    local reload_result
    if ok then
      local reload_ok, value = pcall(sourcekit.reload, target.root, { force = true })
      reload_result = reload_ok and value
        or {
          status = "failure",
          restarted = 0,
          error = tostring(value),
        }
    else
      reload_result = {
        status = "unavailable",
        restarted = 0,
        error = "SourceKit-LSP integration is unavailable",
      }
    end

    if reload_result.status == "failure" or reload_result.status == "unavailable" then
      failure(callback, target, "sourcekit_reload_failed", reload_result.error, {
        compiler_settings_ready = true,
        compiler_settings = settings,
        sourcekit = reload_result,
        mode = mode,
      })
      return
    end

    finish(
      callback,
      make_result(target, "success", {
        ready = true,
        compiler_settings_ready = true,
        compiler_settings = settings,
        sourcekit = reload_result,
        mode = mode,
      })
    )
  end

  local function offer_rebuild(recovery_result)
    if not context_is_current() then
      failure(
        callback,
        target,
        "context_changed",
        "LSP repair became stale because the active Xcode context changed",
        { stale = true }
      )
      return
    end

    local prompt = string.format(
      "Compiler settings are not ready for %s. Clean this scheme's build products and run an Xcode MCP build?",
      target.scheme
    )
    local confirmed, answer = pcall(vim.fn.confirm, prompt, "&Clean and rebuild\n&Cancel", 2)
    if not confirmed then
      failure(callback, target, "confirmation_failed", tostring(answer), {
        recovery = recovery_result,
      })
      return
    end
    if answer ~= 1 then
      finish(
        callback,
        make_result(target, "cancelled", {
          reason = "cancelled",
          recovery = recovery_result,
          error = "LSP repair cancelled; no build products were cleaned",
        })
      )
      return
    end
    if not context_is_current() then
      failure(
        callback,
        target,
        "context_changed",
        "LSP repair became stale because the active Xcode context changed",
        { stale = true }
      )
      return
    end

    clean.run(function(clean_result, clean_error)
      if not context_is_current() then
        failure(
          callback,
          target,
          "context_changed",
          "LSP repair became stale while cleaning build products",
          { stale = true, clean = clean_result }
        )
        return
      end
      if clean_error then
        finish(
          callback,
          make_result(target, "failure", {
            reason = "clean_failed",
            error = clean_error.message,
            clean = clean_result,
            recovery = recovery_result,
          }),
          clean_error
        )
        return
      end

      build.build(function(build_result, build_error)
        if not context_is_current() then
          failure(
            callback,
            target,
            "context_changed",
            "LSP repair became stale during the MCP build",
            { stale = true, clean = clean_result, build = build_result }
          )
          return
        end
        if build_error or not build_result or build_result.success ~= true then
          local message = build_error and build_error.message
            or (build_result and build_result.error)
            or "Xcode MCP build did not succeed"
          finish(
            callback,
            make_result(target, "failure", {
              reason = "mcp_build_failed",
              error = message,
              clean = clean_result,
              build = build_result,
              recovery = recovery_result,
            }),
            { message = message, result = build_result }
          )
          return
        end

        server.sync({ force = true, reason = "lsp_repair", reload_sourcekit = false }, function(sync_result, sync_error)
          if not context_is_current() then
            failure(
              callback,
              target,
              "context_changed",
              "LSP repair became stale during build-server synchronization",
              { stale = true, clean = clean_result, build = build_result, sync = sync_result }
            )
            return
          end
          if sync_error then
            finish(
              callback,
              make_result(target, "failure", {
                reason = "sync_failed",
                error = sync_error.message,
                clean = clean_result,
                build = build_result,
                sync = sync_result,
                recovery = recovery_result,
              }),
              sync_error
            )
            return
          end

          server.recover_compiler_settings(function(compiler_result, compiler_error)
            if not context_is_current() then
              failure(
                callback,
                target,
                "context_changed",
                "LSP repair became stale during compiler settings recovery",
                { stale = true, clean = clean_result, build = build_result, sync = sync_result }
              )
              return
            end
            if compiler_error or not compiler_result or compiler_result.ready ~= true then
              local message = compiler_error and compiler_error.message
                or "the MCP build completed, but its log contained no Swift compiler settings"
              failure(callback, target, "settings_unavailable_after_build", message, {
                clean = clean_result,
                build = build_result,
                sync = sync_result,
                recovery = compiler_result or recovery_result,
              })
              return
            end
            finish_ready("clean_mcp_build", compiler_result.compiler_settings)
          end)
        end)
      end)
    end)
  end

  local function recover()
    local status = server.status()
    if status.compiler_settings_ready then
      finish_ready("existing_settings", status.compiler_settings)
      return
    end

    server.recover_compiler_settings(function(result, err)
      if not context_is_current() then
        failure(
          callback,
          target,
          "context_changed",
          "LSP repair became stale during compiler settings recovery",
          { stale = true }
        )
        return
      end
      if not err and result and result.ready == true then
        finish_ready(result.unchanged and "existing_settings" or "existing_log", result.compiler_settings)
        return
      end
      offer_rebuild(result)
    end)
  end

  local status = server.status()
  if status.build_server_configured then
    recover()
  else
    server.sync({ force = true, reason = "lsp_repair_setup", reload_sourcekit = false }, function(_, err)
      if err then
        finish(
          callback,
          make_result(target, "failure", {
            reason = "sync_failed",
            error = err.message,
          }),
          err
        )
        return
      end
      if not context_is_current() then
        failure(
          callback,
          target,
          "context_changed",
          "LSP repair became stale after build-server synchronization",
          { stale = true }
        )
        return
      end
      recover()
    end)
  end
  return nil
end

return M
