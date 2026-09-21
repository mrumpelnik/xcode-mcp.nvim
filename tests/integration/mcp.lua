-- Covers MCP errors, stdio transport, capabilities, and transport replacement.
return function(ctx)
  local config = ctx.config
  local equal = ctx.equal
  local mcp = ctx.mcp
  local quickfix = ctx.quickfix
  local state = ctx.state
  local test = ctx.test
  local test_explorer = ctx.test_explorer
  local wait_for = ctx.wait_for
  local xcode = ctx.xcode

  local source = ctx.source
  local workspace_path = ctx.workspace_path

  xcode.set_mcp(nil)
  local unavailable
  xcode.call("BuildProject", {}, function(result, err)
    unavailable = err
  end)
  wait_for(function()
    return unavailable ~= nil
  end)
  equal(unavailable.message, "MCP connection unavailable", "missing transport error")
  assert(unavailable.dispatched == false, "missing transport is known to be pre-dispatch")
  assert(not mcp.may_still_be_running(unavailable), "missing transport does not poison operation retries")
  equal(
    mcp.error_message({ message = { error = { message = "nested MCP failure" } } }),
    "nested MCP failure",
    "nested MCP error message"
  )
  equal(
    mcp.error_message({
      isError = true,
      content = {
        { type = "text", text = '{"type":"error","data":"Build action failed. Inspect build logs."}' },
      },
    }),
    "Build action failed. Inspect build logs.",
    "structured MCP error message"
  )
  assert(not mcp.error_message({ code = -1 }):match("^table:"), "MCP errors should not stringify as table addresses")
  local fake_server = [[
initialized=0
while IFS= read -r line; do
  case "$line" in
    *'"method":"initialize"'*)
      printf '%s' '{"jsonrpc":"2.0","id":1,"result":'
      printf '%s\n' '{"protocolVersion":"2025-06-18"}}'
      ;;
    *'"method":"notifications/initialized"'*)
      case "$line" in
        *'"params"'*) initialized=-1 ;;
        *) initialized=1 ;;
      esac
      ;;
    *'"method":"tools/list"'*)
      if [ "$initialized" -eq 1 ]; then
        printf '%s\n' '{"jsonrpc":"2.0","id":2,"result":{"tools":[{"name":"FakeTool"}]}}'
      else
        printf '%s\n' '{"jsonrpc":"2.0","id":2,"error":{"code":-32000,"message":"not initialized"}}'
      fi
      ;;
    *'"method":"tools/call"'*)
      if [ "$initialized" -eq 1 ]; then
        printf '%s\n' '{"jsonrpc":"2.0","id":3,"result":{"structuredContent":{"ok":true}}}'
      else
        printf '%s\n' '{"jsonrpc":"2.0","id":3,"error":{"code":-32000,"message":"not initialized"}}'
      fi
      ;;
  esac
done
]]
  local stdio = require("xcode.mcp.stdio").new({ command = "/bin/sh", args = { "-c", fake_server } })
  local stdio_ok
  stdio.connect(function(_, connect_err)
    if connect_err then
      stdio_ok = false
      return
    end
    stdio.list_tools(function(result, list_err)
      if list_err or not result or not result.tools or #result.tools ~= 1 then
        stdio_ok = false
        return
      end
      stdio.call("FakeTool", {}, function(call_result, call_err)
        stdio_ok = call_err == nil
          and call_result ~= nil
          and call_result.structuredContent ~= nil
          and call_result.structuredContent.ok == true
        stdio.disconnect(function()
          return
        end)
      end)
    end)
  end)
  wait_for(function()
    return stdio_ok ~= nil
  end)
  equal(stdio_ok, true, "stdio MCP transport")

  local progress_trace = vim.fn.tempname()
  local progress_server = [[
while IFS= read -r line; do
  case "$line" in
    *'"method":"initialize"'*)
      printf '%s\n' '{"jsonrpc":"2.0","id":1,"result":{"protocolVersion":"2025-06-18"}}'
      ;;
    *'"method":"tools/call"'*)
      printf '%s\n' '{"jsonrpc":"2.0","method":"notifications/progress","params":{"progressToken":"xcode-mcp.nvim:2","progress":53,"total":67,"message":"Building"}}'
      printf '%s\n' '{"jsonrpc":"2.0","id":2,"result":{"structuredContent":{"ok":true}}}'
      ;;
  esac
done
]]
  local progress_stdio = require("xcode.mcp.stdio").new({
    command = "/bin/sh",
    args = { "-c", progress_server },
    trace = true,
    trace_path = progress_trace,
  })
  local progress_value
  local progress_result
  progress_stdio.connect(function(_, connect_err)
    if connect_err then
      progress_result = false
      return
    end
    progress_stdio.call("BuildProject", {}, function(result, call_err)
      progress_result = call_err == nil and result and result.structuredContent and result.structuredContent.ok == true
      progress_stdio.disconnect()
    end, {
      on_progress = function(progress)
        progress_value = progress
      end,
    })
  end)
  wait_for(function()
    return progress_result ~= nil and progress_value ~= nil
  end)
  equal(progress_result, true, "stdio MCP request with progress")
  equal(progress_value.progress, 53, "MCP progress value")
  equal(progress_value.total, 67, "MCP progress total")
  equal(progress_value.message, "Building", "MCP progress message")
  assert(next(progress_stdio.pending) == nil, "completed MCP requests are removed from pending")
  assert(next(progress_stdio.pending_progress) == nil, "completed MCP progress is removed")
  local trace = table.concat(vim.fn.readfile(progress_trace), "\n")
  assert(trace:find('"direction":"send"', 1, true), "MCP trace records outgoing messages")
  assert(trace:find('"direction":"receive"', 1, true), "MCP trace records incoming messages")
  vim.fn.delete(progress_trace)

  do
    local progress_events = {}
    local progress_callback
    config.setup({
      notify = false,
      ui = {
        progress = function(progress)
          table.insert(progress_events, progress)
        end,
      },
    })
    mcp.set_transport(nil)
    local unavailable_error
    mcp.call("BuildProject", {}, function(_, err)
      unavailable_error = err
    end)
    wait_for(function()
      return unavailable_error ~= nil and #progress_events >= 1
    end)
    equal(progress_events[1].status, "failure", "pre-dispatch calls receive terminal progress")
    assert(progress_events[1].terminal, "pre-dispatch progress is terminal")

    progress_events = {}
    mcp.set_transport({
      call = function(tool, args, callback, options)
        if options and options.on_progress then
          options.on_progress({ progress = 4, total = 10, message = "Compiling" })
        end
        callback({ structuredContent = { ok = true } }, nil)
      end,
    })
    local configured_result
    local configured_error
    mcp.call("BuildProject", {}, function(result, err)
      configured_result = result
      configured_error = err
    end, {
      on_progress = function(progress)
        progress_callback = progress
      end,
    })
    wait_for(function()
      return configured_result ~= nil and progress_callback ~= nil and #progress_events >= 2
    end)
    equal(configured_error, nil, "configured progress preserves the request callback")
    equal(progress_callback.message, "Compiling", "request progress callback is preserved")
    equal(progress_events[1].message, "Compiling", "configured progress receives notifications")
    equal(progress_events[1].tool, "BuildProject", "configured progress includes the tool")
    equal(progress_events[1].id, progress_events[2].id, "terminal progress keeps the request ID")
    equal(progress_events[2].status, "success", "configured progress receives success cleanup")
    assert(progress_events[2].terminal and progress_events[2].done, "success progress is terminal")
    assert(state.get().mcp_progress == nil, "progress state is cleared after success")

    progress_events = {}
    local failed_error
    mcp.set_transport({
      call = function(_, _, callback)
        callback(nil, { message = "request failed" })
      end,
    })
    mcp.call("BuildProject", {}, function(_, err)
      failed_error = err
    end)
    wait_for(function()
      return failed_error ~= nil and #progress_events >= 1
    end)
    equal(progress_events[1].status, "failure", "configured progress receives failure cleanup")
    assert(progress_events[1].terminal, "failure progress is terminal")

    progress_events = {}
    local disconnected_error
    mcp.set_transport({
      call = function() end,
      disconnect = function(callback)
        if callback then
          callback(true, nil)
        end
      end,
    })
    mcp.call("BuildProject", {}, function(_, err)
      disconnected_error = err
    end)
    mcp.disconnect()
    wait_for(function()
      return disconnected_error ~= nil and #progress_events >= 1
    end)
    equal(progress_events[1].status, "disconnected", "configured progress receives disconnect cleanup")
    assert(progress_events[1].terminal, "disconnect progress is terminal")
    config.setup({ notify = false, ui = { progress = nil } })
    xcode.set_mcp(nil)
  end

  state.set_mcp_progress({ tool = "BuildProject", message = "Compiling sources", progress = 0, total = 100 })
  equal(xcode.activity(), "Compiling sources", "activity prefers MCP progress messages")
  state.clear_mcp_progress()
  equal(xcode.activity(), "", "activity clears completed MCP progress")

  config.setup({ developer_dir = "/tmp/configured-developer" })
  local environment_server = [[
while IFS= read -r line; do
  case "$line" in
    *'"method":"initialize"'*)
      printf '%s\n' \
        '{"jsonrpc":"2.0","id":1,"result":{"protocolVersion":"2025-06-18","serverInfo":{"name":"'"$DEVELOPER_DIR"'"}}}'
      ;;
  esac
done
]]
  local configured_stdio = require("xcode.mcp.stdio").new({ command = "/bin/sh", args = { "-c", environment_server } })
  local configured_developer_dir
  configured_stdio.connect(function(_, connect_err)
    if connect_err then
      configured_developer_dir = false
      return
    end
    configured_developer_dir = configured_stdio.server_info.name
  end)
  wait_for(function()
    return configured_developer_dir ~= nil
  end)
  equal(configured_developer_dir, "/tmp/configured-developer", "developer directory resolves at process start")
  configured_stdio.disconnect()

  local timeout_server = [[
while IFS= read -r line; do
  case "$line" in
    *'"method":"initialize"'*)
      printf '%s\n' '{"jsonrpc":"2.0","id":1,"result":{"protocolVersion":"2025-06-18"}}'
      ;;
  esac
done
]]
  local timeout_stdio = require("xcode.mcp.stdio").new({
    command = "/bin/sh",
    args = { "-c", timeout_server },
    request_timeout_sec = 0.1,
  })
  local timeout_error
  timeout_stdio.call("NeverResponds", {}, function(_, err)
    timeout_error = err
  end)
  wait_for(function()
    return timeout_error ~= nil
  end)
  equal(timeout_error.message, "MCP request timed out: tools/call", "MCP request timeout")
  assert(timeout_error.dispatched == true, "timed-out requests record that they were dispatched")
  assert(next(timeout_stdio.pending) == nil, "timed-out MCP requests are removed from pending")
  assert(next(timeout_stdio.pending_progress) == nil, "timed-out MCP progress is removed")
  timeout_stdio.disconnect()

  do
    local disconnect_stdio = require("xcode.mcp.stdio").new({
      command = "/bin/sh",
      args = { "-c", timeout_server },
    })
    local disconnect_ready
    disconnect_stdio.connect(function(_, err)
      disconnect_ready = err == nil
    end)
    wait_for(function()
      return disconnect_ready ~= nil
    end)
    local disconnect_error
    disconnect_stdio.call("NeverResponds", {}, function(_, err)
      disconnect_error = err
    end)
    assert(next(disconnect_stdio.pending_progress) ~= nil, "pending MCP progress is registered")
    disconnect_stdio.disconnect()
    wait_for(function()
      return disconnect_error ~= nil
    end)
    assert(next(disconnect_stdio.pending) == nil, "disconnected MCP requests are removed from pending")
    assert(next(disconnect_stdio.pending_progress) == nil, "disconnected MCP progress is removed")
  end

  do
    local startup_stdio = require("xcode.mcp.stdio").new({
      command = "/bin/sh",
      args = { "-c", "exit 1" },
    })
    local startup_errors = {}
    local function call_after_startup_failure()
      startup_stdio.call("RunAllTests", {}, function(_, err)
        table.insert(startup_errors, err)
      end)
    end
    call_after_startup_failure()
    wait_for(function()
      return #startup_errors == 1
    end)
    assert(startup_errors[1].dispatched == false, "mcpbridge startup failure is pre-dispatch")
    call_after_startup_failure()
    wait_for(function()
      return #startup_errors == 2
    end)
    assert(startup_errors[2].dispatched == false, "mcpbridge startup failure permits a retry")
    startup_stdio.disconnect()
  end

  do
    local write_stdio = require("xcode.mcp.stdio").new({
      command = "/bin/sh",
      args = { "-c", timeout_server },
    })
    local write_ready
    write_stdio.connect(function(_, err)
      write_ready = err == nil
    end)
    wait_for(function()
      return write_ready ~= nil
    end)
    assert(write_ready, "write-failure transport initializes")
    local original_chansend = vim.fn.chansend
    local partial_writes = 0
    vim.fn.chansend = function(_, chunk)
      partial_writes = partial_writes + 1
      if partial_writes == 1 then
        return math.max(1, #chunk - 1)
      end
      return #chunk
    end
    local sent, partial_error, partial_dispatch = write_stdio:_send({ jsonrpc = "2.0", id = 77 })
    assert(sent and partial_error == nil, "partial channel writes are completed")
    assert(
      partial_dispatch.dispatch_state == "sent" and partial_writes == 2,
      "partial channel writes send the remainder"
    )

    partial_writes = 0
    vim.fn.chansend = function(_, chunk)
      partial_writes = partial_writes + 1
      if partial_writes == 1 then
        return math.max(1, #chunk - 1)
      end
      return 0
    end
    local partial_sent, partial_write_error = write_stdio:_send({ jsonrpc = "2.0", id = 78 })
    assert(not partial_sent, "failed remainder write is reported")
    assert(partial_write_error.dispatched == true, "partial write is not classified as pre-dispatch")
    assert(partial_write_error.dispatch_state == "partial", "partial write state is retained")
    assert(partial_write_error.operation_may_still_be_running, "partial write is treated as uncertain")

    vim.fn.chansend = original_chansend
    local write_error
    vim.fn.chansend = function()
      return 0
    end
    write_stdio.call("RunAllTests", {}, function(_, err)
      write_error = err
    end)
    vim.fn.chansend = original_chansend
    wait_for(function()
      return write_error ~= nil
    end)
    assert(write_error.dispatched == false, "deterministic write failure is pre-dispatch")
    assert(next(write_stdio.pending) == nil, "failed writes are removed from pending")
    assert(next(write_stdio.pending_progress) == nil, "failed writes remove pending MCP progress")
    write_stdio.disconnect()
  end

  do
    local long_timeout_stdio = require("xcode.mcp.stdio").new({
      command = "/bin/sh",
      args = { "-c", timeout_server },
      request_timeout_sec = 0.05,
      long_running_request_timeout_sec = 0,
    })
    local long_timeout_connect_error
    long_timeout_stdio.connect(function(_, err)
      long_timeout_connect_error = err
    end)
    wait_for(function()
      return long_timeout_stdio.initialized or long_timeout_connect_error ~= nil
    end)
    assert(long_timeout_stdio.initialized, "long-running timeout transport initialized")
    local long_timeout_error
    long_timeout_stdio.call("RunAllTests", {}, function(_, err)
      long_timeout_error = err
    end)
    wait_for(function()
      return long_timeout_error ~= nil
    end)
    assert(long_timeout_error.timeout == true, "long-running MCP calls fall back to the regular timeout")
    long_timeout_stdio.disconnect()
  end

  local replaced_disconnects = 0
  local old_transport = {
    call = function(_, _, callback)
      callback({}, nil)
    end,
    disconnect = function(callback)
      replaced_disconnects = replaced_disconnects + 1
      if callback then
        callback(true, nil)
      end
    end,
  }
  mcp.set_transport(old_transport)
  mcp.set_transport({ call = old_transport.call })
  equal(replaced_disconnects, 1, "replacing MCP transport disconnects the previous transport")

  local pending_approval_calls = 0
  local pending_approval_transport = {
    call = function(_, _, callback)
      pending_approval_calls = pending_approval_calls + 1
      callback(nil, { message = "request has been recorded and awaits approval" })
    end,
    disconnect = function(callback)
      if callback then
        callback(true, nil)
      end
    end,
  }
  config.setup({
    notify = false,
    mcp_approval = { timeout_sec = 1, retry_interval_sec = 0.05 },
  })
  mcp.set_transport(pending_approval_transport)
  local disconnected_approval_error
  mcp.call("XcodeListWorkspaces", {}, function(_, err)
    disconnected_approval_error = err
  end)
  equal(pending_approval_calls, 1, "pending approval starts one request")
  mcp.disconnect()
  wait_for(function()
    return disconnected_approval_error ~= nil
  end)
  equal(disconnected_approval_error.message, "MCP connection disconnected", "disconnect cancels approval retries")
  vim.wait(150)
  equal(pending_approval_calls, 1, "disconnect does not retry a pending approval request")

  local stale_tools_callback
  mcp.set_transport({
    call = function(_, _, callback)
      callback({}, nil)
    end,
    list_tools = function(callback)
      stale_tools_callback = callback
    end,
  })
  local stale_tools_error
  mcp.refresh_capabilities(function(_, err)
    stale_tools_error = err
  end)
  state.set_workspace({ id = "old-workspace", path = workspace_path, scheme = "App" })
  mcp.set_transport({
    capabilities = { NewTool = true },
    call = function(_, _, callback)
      callback({}, nil)
    end,
  })
  equal(state.get().workspace, nil, "replacing MCP transport clears the selected workspace")
  stale_tools_callback({ tools = { { name = "OldTool" } } }, nil)
  wait_for(function()
    return stale_tools_error ~= nil
  end)
  equal(stale_tools_error.message, "MCP transport changed while listing capabilities", "stale tools list is discarded")
  equal(mcp.supports("NewTool"), true, "new transport capabilities are preserved")
  equal(mcp.supports("OldTool"), nil, "stale capabilities do not overwrite the new transport")

  local original_test_list = test.list
  local pending_test_list
  test.list = function(callback)
    pending_test_list = callback
  end
  local first_refresh
  local second_refresh
  test_explorer.refresh(function(items, err, result)
    first_refresh = { items = items, error = err, result = result }
  end)
  test_explorer.refresh(function(items, err, result)
    second_refresh = { items = items, error = err, result = result }
  end)
  assert(first_refresh == nil and second_refresh == nil, "concurrent refresh callers wait for the in-flight request")
  pending_test_list({
    { targetName = "Tests", testIdentifier = "Tests/testOne", isEnabled = true },
  }, nil, { schemeName = "Tests" })
  wait_for(function()
    return first_refresh ~= nil and second_refresh ~= nil
  end)
  equal(#first_refresh.items, 1, "first concurrent refresh receives the result")
  equal(#second_refresh.items, 1, "second concurrent refresh receives the result")
  equal(first_refresh.error, nil, "first concurrent refresh succeeds")
  equal(second_refresh.error, nil, "second concurrent refresh succeeds")
  test.list = original_test_list
  test_explorer.close()

  do
    local pending_closed_refresh
    local closed_refresh
    original_test_list = test.list
    test.list = function(callback)
      pending_closed_refresh = callback
    end
    test_explorer.refresh(function(items, err, result)
      closed_refresh = { items = items, error = err, result = result }
    end)
    test_explorer.close()
    assert(closed_refresh ~= nil, "closing the explorer completes pending refresh callers")
    equal(closed_refresh.error.code, "test_explorer_closed", "closed explorer refresh error")
    pending_closed_refresh({
      { targetName = "Tests", testIdentifier = "Tests/testOne" },
    }, nil, { schemeName = "Tests" })
    vim.wait(100)
    assert(not test_explorer.is_open(), "a closed explorer is not reopened by a stale refresh")
    test.list = original_test_list
  end

  quickfix.set({ { filename = source, lnum = 1, text = "Xcode issue" } }, "Xcode", true)
  quickfix.clear(true)
  vim.fn.setqflist({}, " ", { title = "User Quickfix", items = { { filename = source, lnum = 1, text = "user" } } })
  vim.cmd("copen")
  local user_quickfix_window
  for _, winid in ipairs(vim.api.nvim_list_wins()) do
    if vim.bo[vim.api.nvim_win_get_buf(winid)].buftype == "quickfix" then
      user_quickfix_window = winid
      break
    end
  end
  assert(user_quickfix_window ~= nil, "user quickfix window opened")
  vim.wo[user_quickfix_window].wrap = false
  vim.api.nvim_exec_autocmds("FileType", { buffer = vim.api.nvim_win_get_buf(user_quickfix_window), modeline = false })
  assert(not vim.wo[user_quickfix_window].wrap, "Xcode quickfix hooks do not alter user quickfix windows")
  vim.cmd("cclose")
end
