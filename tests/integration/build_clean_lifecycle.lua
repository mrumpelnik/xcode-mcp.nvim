-- Covers global build/clean exclusion, uncertain MCP builds, and clean termination.
return function(ctx)
  local config = ctx.config
  local operations = require("xcode.operations")
  local state = ctx.state
  local wait_for = ctx.wait_for
  local xcode = ctx.xcode

  local original_system = vim.system
  local original_exepath = vim.fn.exepath
  local function select_workspace(scheme)
    state.set_workspace({
      id = "workspace-test",
      path = ctx.workspace_path,
      scheme = scheme or "App",
      destination = "iPhone 17 Pro",
    })
  end
  local function install_clean_mocks(timeout_sec)
    vim.fn.exepath = function(name)
      if name == "xcodebuild" then
        return "/mock/xcodebuild"
      end
      return original_exepath(name)
    end
    vim.system = function(_, _, on_exit)
      return {
        kill = function()
          return true
        end,
        on_exit = on_exit,
      }
    end
    config.setup({
      notify = false,
      quickfix = { open_on_error = false },
      build_server = { enabled = false, timeout_sec = timeout_sec },
    })
  end
  local function denied_clean(reason)
    local calls = 0
    vim.system = function()
      calls = calls + 1
      error("clean must not spawn while a build is outstanding")
    end
    local result
    ctx.clean.run(function(value, err)
      result = { value = value, error = err }
    end)
    assert(result and result.value.reason == reason, vim.inspect(result))
    assert(calls == 0, "a denied clean must not spawn xcodebuild")
    return result
  end

  state.reset()
  install_clean_mocks(5)
  local pending_build
  xcode.set_mcp({
    call = function(name, _, callback)
      if name == "BuildProject" then
        pending_build = callback
      else
        callback({}, nil)
      end
    end,
  })
  select_workspace("App")
  local stale_build
  ctx.build.build(function(result, err)
    stale_build = { result = result, error = err }
  end)
  assert(pending_build ~= nil, "the delayed MCP build starts: " .. vim.inspect(stale_build))
  local physical_build = operations.build_guard()
  assert(physical_build and physical_build.physical, "MCP build reserves a physical guard")

  select_workspace("Other")
  assert(state.operation("build") == nil, "context changes clear context-bound operations")
  assert(operations.build_guard().id == physical_build.id, "context changes preserve the physical build guard")
  denied_clean("build_in_progress")

  pending_build({ success = true }, nil)
  wait_for(function()
    return stale_build ~= nil
  end)
  assert(stale_build.result.stale, "the delayed build result remains stale after a context switch")
  assert(operations.build_guard() == nil, "confirmed MCP completion releases the physical guard")

  local uncertain_request
  local build_calls = 0
  xcode.set_mcp({
    call = function(name, _, callback)
      if name == "BuildProject" then
        build_calls = build_calls + 1
        uncertain_request = callback
      else
        callback({}, nil)
      end
    end,
  })
  select_workspace("Other")
  local uncertain_build
  ctx.build.build(function(result, err)
    uncertain_build = { result = result, error = err }
  end)
  assert(uncertain_request ~= nil, "the uncertain MCP build starts")
  select_workspace("App")
  assert(state.operation("build") == nil, "context changes archive the uncertain build operation")
  uncertain_request(nil, {
    message = "BuildProject timed out",
    timeout = true,
    operation_may_still_be_running = true,
  })
  wait_for(function()
    return uncertain_build ~= nil
  end)
  assert(operations.build_guard().uncertain, "uncertain MCP completion keeps the physical guard")
  denied_clean("build_in_progress")

  vim.cmd("XcodeReconcileOperation! build")
  assert(operations.build_guard() == nil, "explicit reconciliation releases an uncertain build guard")

  config.setup({
    notify = false,
    quickfix = { open_on_error = false },
    build_server = { enabled = false, timeout_sec = 0.01 },
  })
  local clean_exit
  local signals = {}
  vim.system = function(_, _, on_exit)
    clean_exit = on_exit
    return {
      kill = function(_, signal)
        table.insert(signals, signal)
        return true
      end,
    }
  end
  local timed_out_clean
  ctx.clean.run(function(result, err)
    timed_out_clean = { result = result, error = err }
  end)
  wait_for(function()
    return timed_out_clean ~= nil
  end)
  assert(timed_out_clean.result.reason == "timeout", vim.inspect(timed_out_clean))
  assert(signals[1] == 15, "clean timeout requests SIGTERM")
  assert(ctx.clean.is_running(), "timeout does not release the clean guard before process exit")
  assert(state.operation("build") ~= nil, "timeout retains the shared operation until termination")

  local blocked_build
  local build_calls_before = build_calls
  ctx.build.build(function(_, err)
    blocked_build = err
  end)
  assert(blocked_build and blocked_build.code == "clean_in_progress", vim.inspect(blocked_build))
  assert(build_calls == build_calls_before, "MCP build does not start before clean termination")
  wait_for(function()
    return signals[2] ~= nil
  end)
  assert(signals[2] == 9, "a clean that ignores SIGTERM is escalated to SIGKILL")
  assert(ctx.clean.is_running(), "SIGKILL does not release the guard before confirmed exit")

  clean_exit({ code = 143, stdout = "", stderr = "terminated" })
  vim.wait(100, function()
    return not ctx.clean.is_running()
  end, 10)
  assert(not ctx.clean.is_running(), "confirmed process exit releases the clean guard")
  assert(state.operation("build") == nil, "confirmed process exit finishes the clean operation")

  local cancel_exit
  local cancel_signals = {}
  vim.system = function(_, _, on_exit)
    cancel_exit = on_exit
    return {
      kill = function(_, signal)
        table.insert(cancel_signals, signal)
        return true
      end,
    }
  end
  config.setup({
    notify = false,
    quickfix = { open_on_error = false },
    build_server = { enabled = false, timeout_sec = 5 },
  })
  local cancelled_clean
  ctx.clean.run(function(result, err)
    cancelled_clean = { result = result, error = err }
  end)
  assert(ctx.clean.cancel(), "an active clean can be cancelled")
  assert(cancelled_clean.result.reason == "cancelled", vim.inspect(cancelled_clean))
  assert(cancel_signals[1] == 15, "clean cancellation requests SIGTERM")
  assert(ctx.clean.is_running(), "cancellation retains the guard until process exit")
  cancel_exit({ code = 143, stdout = "", stderr = "terminated" })
  vim.wait(100, function()
    return not ctx.clean.is_running()
  end, 10)
  assert(not ctx.clean.is_running(), "cancelled clean releases its guard after confirmed exit")

  vim.system = original_system
  vim.fn.exepath = original_exepath
  config.setup({ notify = false, quickfix = { open_on_error = false }, build_server = { enabled = false } })
  xcode.set_mcp(ctx.transport)
  state.reset()
  select_workspace("App")
end
