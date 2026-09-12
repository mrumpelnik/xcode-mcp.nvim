-- Covers startup, transport setup, and Xcode approval scenarios.
return function(ctx)
  local config = ctx.config
  local equal = ctx.equal
  local mcp = ctx.mcp
  local state = ctx.state
  local startup = ctx.startup
  local wait_for = ctx.wait_for
  local workspace = ctx.workspace
  local xcode = ctx.xcode

  ctx.setup_transport()

  xcode.setup({
    mcp_stdio = { command = "/bin/sh", args = { "-c", "exit 0" } },
    notify = false,
    build_server = { enabled = false },
  })
  equal(mcp.get_transport().command, "/bin/sh", "setup creates the default stdio transport")
  ctx.setup_transport()

  local original_discover = workspace.discover
  local original_nearest = workspace.nearest
  local original_open = workspace.open
  local startup_opened
  workspace.discover = function()
    return { "/tmp/First.xcodeproj", "/tmp/Second.xcodeproj" }
  end
  workspace.nearest = function()
    return { "/tmp/Nearest.xcodeproj" }
  end
  workspace.open = function(path)
    startup_opened = path
  end
  config.setup({ notify = false })
  startup.setup({ mode = "single" })
  vim.wait(1000, function()
    return startup_opened ~= nil
  end, 10)
  assert(startup_opened == nil, "single startup mode skips ambiguous discovery")
  startup.setup({ mode = "nearest" })
  wait_for(function()
    return startup_opened ~= nil
  end)
  equal(startup_opened, "/tmp/Nearest.xcodeproj", "nearest startup mode opens the nearest candidate")
  startup_opened = nil
  startup.setup({
    select = function(candidates, done)
      done(2)
    end,
  })
  wait_for(function()
    return startup_opened ~= nil
  end)
  equal(startup_opened, "/tmp/Second.xcodeproj", "startup selector can choose a candidate")
  startup.setup(nil)
  workspace.discover = original_discover
  workspace.nearest = original_nearest
  workspace.open = original_open
  ctx.setup_transport()

  local approval_calls = 0
  local approval_transport = {
    connect = function(callback)
      callback(true, nil)
    end,
    call = function(name, args, callback)
      approval_calls = approval_calls + 1
      if approval_calls < 3 then
        callback(nil, {
          message = "This agent isn't approved to use Xcode's tools yet; a request has been recorded.",
        })
        return
      end
      callback({ approved = true }, nil)
    end,
  }
  config.setup({
    notify = false,
    mcp_approval = { timeout_sec = 1, retry_interval_sec = 0.05 },
  })
  xcode.set_mcp(approval_transport)
  local approval_result
  local approval_error
  mcp.call("XcodeListWorkspaces", {}, function(result, err)
    approval_result = result
    approval_error = err
  end)
  wait_for(function()
    return approval_result ~= nil or approval_error ~= nil
  end)
  equal(approval_error, nil, "pending Xcode approval is retried")
  equal(approval_result.approved, true, "approval retry returns the eventual result")
  equal(approval_calls, 3, "pending Xcode approval retries the request")

  local exact_approval_calls = 0
  local exact_approval_transport = {
    call = function(name, args, callback)
      exact_approval_calls = exact_approval_calls + 1
      if exact_approval_calls == 1 then
        callback(nil, {
          message = "The background MCP server (XcodeService) call to XcodeOpenWorkspace failed: This agent isn't approved to use Xcode",
        })
        return
      end
      callback({ workspaceIdentifier = "approved-workspace" }, nil)
    end,
  }
  xcode.set_mcp(exact_approval_transport)
  local exact_approval_result
  local exact_approval_error
  mcp.call("XcodeOpenWorkspace", { path = "/tmp/App.xcodeproj" }, function(result, err)
    exact_approval_result = result
    exact_approval_error = err
  end)
  wait_for(function()
    return exact_approval_result ~= nil or exact_approval_error ~= nil
  end)
  equal(exact_approval_error, nil, "exact Xcode denial is retried for workspace opening")
  equal(exact_approval_result.workspaceIdentifier, "approved-workspace", "exact Xcode denial retry result")
  equal(exact_approval_calls, 2, "exact Xcode denial retries the workspace opening")

  xcode.set_mcp(approval_transport)
  approval_calls = 0
  local connected_result
  local connected_error
  mcp.connect(function(result, err)
    connected_result = result
    connected_error = err
  end)
  wait_for(function()
    return connected_result ~= nil or connected_error ~= nil
  end)
  equal(connected_error, nil, "MCP connect succeeds before workspace approval")
  equal(connected_result, true, "MCP connect returns the transport result")
  equal(approval_calls, 0, "MCP connect does not probe workspaces before one is opened")

  do
    local connect_only_result
    local connect_only_error
    mcp.set_transport({
      connect = function(callback)
        callback("connected", nil)
      end,
    })
    mcp.connect(function(result, err)
      connect_only_result = result
      connect_only_error = err
    end)
    wait_for(function()
      return connect_only_result ~= nil or connect_only_error ~= nil
    end)
    equal(connect_only_result, "connected", "connect-only MCP transports remain supported")
    equal(connect_only_error, nil, "connect-only MCP transport connection")
  end

  do
    local connect_error
    mcp.set_transport({
      connect = function(callback)
        callback(nil, { message = "transport unavailable" })
      end,
    })
    mcp.connect(function(_, err)
      connect_error = err
    end)
    assert(connect_error == nil, "transport connect errors are scheduled")
    wait_for(function()
      return connect_error ~= nil
    end)
    equal(connect_error.message, "transport unavailable", "scheduled transport connect error")
  end
  ctx.setup_transport()
  state.set_workspace({ id = "workspace-test", path = ctx.workspace_path, scheme = "App" })
end
