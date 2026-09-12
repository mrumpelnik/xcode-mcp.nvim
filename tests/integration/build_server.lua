-- Covers build-server synchronization, queuing, timeouts, and stale work.
return function(ctx)
  local build_server = ctx.build_server
  local config = ctx.config
  local equal = ctx.equal
  local state = ctx.state
  local wait_for = ctx.wait_for

  local build_server_command = ctx.fixture .. "/fake-build-server"
  vim.fn.writefile({
    "#!/bin/sh",
    [=[printf '{"workspace":"%s","scheme":"%s","kind":"xcode"}\n' "$3" "$5" > buildServer.json]=],
  }, build_server_command)
  vim.fn.system({ "chmod", "+x", build_server_command })
  config.setup({
    notify = false,
    build_server = {
      enabled = true,
      command = build_server_command,
      restart_sourcekit = false,
      timeout_sec = 1,
    },
  })
  state.set_workspace({ id = "workspace-test", path = ctx.workspace_path, scheme = "App" })
  local queued_syncs = {}
  local queued_generations = {}
  for _ = 1, 3 do
    local generation = build_server.sync({ force = true, reason = "queue_test" }, function(result, err)
      table.insert(queued_syncs, { result = result, error = err })
    end)
    table.insert(queued_generations, generation)
  end
  wait_for(function()
    return #queued_syncs == 3
  end)
  for index, sync in ipairs(queued_syncs) do
    equal(sync.result.generation, queued_generations[index], "queued sync callback keeps its own generation")
  end
  equal(queued_syncs[#queued_syncs].error, nil, "latest queued sync succeeds")

  vim.fn.writefile({ "#!/bin/sh", "sleep 1" }, build_server_command)
  config.setup({
    notify = false,
    build_server = {
      enabled = true,
      command = build_server_command,
      restart_sourcekit = false,
      timeout_sec = 0.01,
    },
  })
  state.set_workspace({ id = "workspace-test", path = ctx.workspace_path, scheme = "App" })
  local timed_out_sync
  build_server.sync({ force = true, reason = "timeout_test" }, function(result, err)
    timed_out_sync = { result = result, error = err }
  end)
  wait_for(function()
    return timed_out_sync ~= nil
  end)
  equal(timed_out_sync.result.reason, "timeout", "build-server command timeout is reported")
  equal(timed_out_sync.error.status, "failure", "build-server timeout returns an error")

  vim.fn.writefile({
    "#!/bin/sh",
    "sleep 0.1",
    [=[printf '{"workspace":"%s","scheme":"%s","kind":"xcode"}\n' "$3" "$5" > buildServer.json]=],
  }, build_server_command)
  config.setup({
    notify = false,
    build_server = {
      enabled = true,
      command = build_server_command,
      restart_sourcekit = false,
      timeout_sec = 1,
    },
  })
  local build_server_events = 0
  local build_server_group = vim.api.nvim_create_augroup("XcodeBuildServerSpec", { clear = true })
  vim.api.nvim_create_autocmd("User", {
    group = build_server_group,
    pattern = "XcodeBuildServerSync",
    callback = function()
      build_server_events = build_server_events + 1
    end,
  })
  state.set_workspace({ id = "workspace-test", path = ctx.workspace_path, scheme = "App" })
  local stale_sync
  build_server.sync({ force = true, reason = "stale_test" }, function(result, err)
    stale_sync = { result = result, error = err }
  end)
  local other_project = ctx.fixture .. "/Other.xcodeproj"
  vim.fn.mkdir(other_project, "p")
  state.set_workspace({ id = "other-workspace", path = other_project, scheme = "Other" })
  assert(
    vim.wait(3000, function()
      return stale_sync ~= nil
    end, 10),
    "timed out waiting for stale build-server callback"
  )
  equal(stale_sync.result.status, "skipped", "stale build-server sync is skipped")
  equal(stale_sync.result.reason, "context_changed", "stale build-server sync reports its context change")
  assert(stale_sync.error ~= nil, "stale build-server sync returns an error")
  equal(build_server_events, 0, "stale build-server sync does not publish an event")
end
