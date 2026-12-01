-- Covers readiness detection, existing-log recovery, explicit clean, and repair cancellation.
return function(ctx)
  local equal = ctx.equal
  local state = ctx.state
  local build_server = ctx.build_server
  local fixture = ctx.fixture
  local old_home = vim.env.HOME
  local home = fixture .. "/LspHome"
  local build_root = ctx.xcode_temp .. "/DerivedData"
  local build_server_command = fixture .. "/fake-xcode-build-server"
  local recovery_marker = fixture .. "/parse-ready"
  local clean_log = fixture .. "/xcodebuild-args"

  vim.fn.mkdir(home, "p")
  vim.env.HOME = home
  vim.fn.writefile({
    "#!/bin/sh",
    'if [ "$1" = "config" ]; then',
    string.format(
      [=[  printf '{"workspace":"%%s","scheme":"%%s","kind":"xcode","build_root":"%s"}\n' "$3" "$5" > buildServer.json]=],
      build_root
    ),
    'elif [ "$1" = "parse" ]; then',
    "  output=",
    '  while [ "$#" -gt 0 ]; do',
    '    if [ "$1" = "-o" ]; then shift; output="$1"; fi',
    "    shift",
    "  done",
    '  if [ -f "' .. recovery_marker .. '" ]; then',
    string.format(
      [=[    printf '[{"module_name":"App","command":"swiftc -module-name App","files":["%s"]}]\n' > "$output"]=],
      ctx.source
    ),
    "  else",
    "    printf '[]\\n' > \"$output\"",
    "  fi",
    "fi",
  }, build_server_command)
  vim.fn.system({ "chmod", "+x", build_server_command })
  ctx.config.setup({
    notify = false,
    build_server = {
      enabled = true,
      command = build_server_command,
      restart_sourcekit = false,
      timeout_sec = 1,
    },
  })
  state.set_workspace({ id = "workspace-test", path = ctx.workspace_path, scheme = "App" })

  local sync_result
  build_server.sync({ force = true, reload_sourcekit = false }, function(result, err)
    sync_result = { result = result, error = err }
  end)
  assert(
    vim.wait(3000, function()
      return sync_result ~= nil
    end, 10),
    "timed out waiting for build-server setup"
  )
  equal(sync_result.error, nil, "buildServer.json synchronization succeeds")

  local incomplete = build_server.status()
  equal(incomplete.build_server_configured, true, "matching buildServer.json is detected")
  equal(incomplete.compiler_settings.status, "missing", "missing compiler database is reported")
  equal(incomplete.lsp_ready, false, "matching config alone does not imply LSP readiness")

  local function write_compiler_database(path, entries)
    vim.fn.mkdir(vim.fs.dirname(path), "p")
    vim.fn.writefile({ vim.json.encode(entries) }, path)
  end

  local database_path = incomplete.compiler_settings.database_path
  local swift_file_list = fixture .. "/App.SwiftFileList"
  local file_list_entry = {
    command = "swiftc -module-name App",
    module_name = "App",
    files = {},
    fileLists = { swift_file_list },
  }
  vim.fn.delete(swift_file_list)
  write_compiler_database(database_path, { file_list_entry })
  equal(
    build_server.status().compiler_settings.status,
    "no_swift_commands",
    "a missing file list is not a source mapping"
  )
  vim.fn.writefile({ ctx.source }, swift_file_list)
  equal(build_server.status().lsp_ready, true, "a readable file list containing Swift sources is usable")
  vim.fn.delete(swift_file_list)
  equal(build_server.status().lsp_ready, false, "deleting a referenced file list invalidates cached readiness")
  vim.fn.writefile({ ctx.source }, swift_file_list)
  equal(build_server.status().lsp_ready, true, "restoring a Swift file list restores readiness")
  vim.fn.writefile({ fixture .. "/Object.o" }, swift_file_list)
  equal(
    build_server.status().compiler_settings.status,
    "no_swift_commands",
    "changing a file list invalidates cached mappings"
  )
  vim.fn.delete(swift_file_list)
  local mixed_file_list_entry = vim.deepcopy(file_list_entry)
  mixed_file_list_entry.command = mixed_file_list_entry.command .. " @" .. swift_file_list
  mixed_file_list_entry.files = { ctx.source }
  write_compiler_database(database_path, { mixed_file_list_entry })
  equal(
    build_server.status().compiler_settings.status,
    "no_swift_commands",
    "a missing command file list invalidates a direct Swift mapping"
  )

  write_compiler_database(database_path, {
    { command = "swiftc -module-name App", module_name = "App", files = {}, fileLists = {} },
  })
  equal(
    build_server.status().compiler_settings.status,
    "no_swift_commands",
    "module names alone do not count as mappings"
  )
  write_compiler_database(database_path, {})
  equal(build_server.status().compiler_settings.status, "no_swift_commands", "an empty compiler database is not ready")

  local wrapper_entry = {
    command = "custom-swift-wrapper -module-name App",
    module_name = "App",
    files = { ctx.source },
    fileLists = {},
  }
  write_compiler_database(database_path, { wrapper_entry })
  equal(
    build_server.status().compiler_settings.status,
    "no_swift_commands",
    "wrapper commands require skip_validate_bin"
  )

  local config_path = incomplete.config_path
  vim.fn.writefile({
    vim.json.encode({
      workspace = ctx.workspace_path,
      scheme = "App",
      kind = "xcode",
      build_root = build_root,
      skip_validate_bin = true,
    }),
  }, config_path)
  local skipped_validation_database = build_server.status().compiler_settings.database_path
  write_compiler_database(skipped_validation_database, { wrapper_entry })
  equal(build_server.status().lsp_ready, true, "skip_validate_bin accepts a wrapper with Swift source mappings")
  wrapper_entry.files = {}
  write_compiler_database(skipped_validation_database, { wrapper_entry })
  equal(
    build_server.status().compiler_settings.status,
    "no_swift_commands",
    "skip_validate_bin does not accept a wrapper without mappings"
  )

  vim.fn.writefile({
    vim.json.encode({
      workspace = ctx.workspace_path,
      scheme = "App",
      kind = "xcode",
      build_root = build_root,
    }),
  }, config_path)
  vim.fn.delete(database_path)
  vim.fn.delete(skipped_validation_database)
  vim.fn.delete(swift_file_list)
  equal(build_server.status().compiler_settings.status, "missing", "readiness fixtures are removed before log recovery")

  local empty_recovery
  build_server.recover_compiler_settings(function(result, err)
    empty_recovery = { result = result, error = err }
  end)
  assert(
    vim.wait(3000, function()
      return empty_recovery ~= nil
    end, 10),
    "timed out waiting for empty compiler log parse"
  )
  equal(empty_recovery.result.reason, "no_swift_commands", "empty compile logs do not count as ready")
  equal(build_server.status().lsp_ready, false, "empty compiler database remains incomplete")

  vim.fn.writefile({ "ready" }, recovery_marker)
  local recovered
  build_server.recover_compiler_settings(function(result, err)
    recovered = { result = result, error = err }
  end)
  assert(
    vim.wait(3000, function()
      return recovered ~= nil
    end, 10),
    "timed out waiting for compiler settings recovery"
  )
  equal(recovered.error, nil, "existing build log recovers compiler settings")
  equal(recovered.result.ready, true, "recovered Swift compiler settings are ready")
  equal(build_server.status().lsp_ready, true, "compiler database completes LSP setup")

  local fake_bin = fixture .. "/fake-bin"
  vim.fn.mkdir(fake_bin, "p")
  local fake_xcodebuild = fake_bin .. "/xcodebuild"
  vim.fn.writefile({
    "#!/bin/sh",
    'printf \'%s\\n\' "$@" > "' .. clean_log .. '"',
  }, fake_xcodebuild)
  vim.fn.system({ "chmod", "+x", fake_xcodebuild })
  local old_path = vim.env.PATH
  vim.env.PATH = fake_bin .. ":" .. (old_path or "")

  local clean_result
  ctx.clean.run(function(result, err)
    clean_result = { result = result, error = err }
  end)
  assert(
    vim.wait(3000, function()
      return clean_result ~= nil
    end, 10),
    "timed out waiting for xcodebuild clean"
  )
  equal(clean_result.error, nil, "selected scheme clean succeeds")
  local clean_args = vim.fn.readfile(clean_log)
  equal(clean_args[1], "-workspace", "clean uses the selected workspace")
  equal(clean_args[2], ctx.workspace_path, "clean passes the workspace path")
  equal(clean_args[3], "-scheme", "clean selects the active scheme")
  equal(clean_args[4], "App", "clean passes the active scheme")
  equal(clean_args[5], "-derivedDataPath", "clean honors the configured build root")
  equal(clean_args[6], build_root, "clean targets the configured DerivedData directory")
  equal(clean_args[7], "clean", "clean uses the xcodebuild clean action")

  vim.env.PATH = old_path
  vim.fn.delete(recovery_marker)
  vim.fn.delete(clean_log)
  vim.fn.delete(build_server.status().compiler_settings.database_path)
  local original_confirm = vim.fn.confirm
  local confirm_calls = 0
  vim.fn.confirm = function()
    confirm_calls = confirm_calls + 1
    return 2
  end
  local calls_before = #ctx.calls
  local cancelled
  ctx.repair.run(function(result, err)
    cancelled = { result = result, error = err }
  end)
  assert(
    vim.wait(3000, function()
      return cancelled ~= nil
    end, 10),
    "timed out waiting for LSP repair confirmation"
  )
  vim.fn.confirm = original_confirm
  equal(cancelled.error, nil, "cancelled repair is not a failure")
  equal(cancelled.result.status, "cancelled", "incomplete settings offer a cancelable repair")
  equal(confirm_calls, 1, "repair explicitly asks before cleaning")
  equal(#ctx.calls, calls_before, "cancelled repair does not issue an MCP build")
  equal(vim.fn.filereadable(clean_log), 0, "cancelled repair does not clean build products")

  local sourcekit = require("xcode.build.sourcekit")
  local original_reload = sourcekit.reload
  sourcekit.reload = function(root, options)
    equal(root, ctx.fixture, "repair reloads the selected project SourceKit client")
    equal(options.force, true, "explicit repair restarts SourceKit even when automatic restart is disabled")
    return { status = "success", restarted = 1, clients = 1 }
  end
  vim.env.PATH = fake_bin .. ":" .. (old_path or "")
  vim.fn.confirm = function()
    confirm_calls = confirm_calls + 1
    return 1
  end
  local build_calls_before = ctx.call_count("BuildProject")
  ctx.xcode.set_mcp({
    call = function(name, args, callback)
      table.insert(ctx.calls, { name = name, args = args })
      if name == "BuildProject" then
        equal(vim.fn.filereadable(clean_log), 1, "clean completes before the MCP build starts")
        vim.fn.writefile({ "ready" }, recovery_marker)
        callback({ buildResult = "Build Succeeded" }, nil)
      elseif name == "GetBuildLog" then
        callback({ buildResult = "Build Succeeded", buildLogEntries = {} }, nil)
      else
        callback({}, nil)
      end
    end,
  })
  state.set_workspace({ id = "workspace-test", path = ctx.workspace_path, scheme = "App" })
  local repaired
  ctx.repair.run(function(result, err)
    repaired = { result = result, error = err }
  end)
  assert(
    vim.wait(5000, function()
      return repaired ~= nil
    end, 10),
    "timed out waiting for clean, MCP build, and LSP repair"
  )
  local calls_after_repair = ctx.call_count("BuildProject")
  vim.fn.confirm = function()
    error("ready settings must not prompt for a clean")
  end
  local already_ready
  ctx.repair.run(function(result, err)
    already_ready = { result = result, error = err }
  end)
  equal(already_ready.error, nil, "repair uses an existing compiler database without cleaning")
  equal(already_ready.result.mode, "existing_settings", "ready settings only restart SourceKit")

  vim.fn.delete(build_server.status().compiler_settings.database_path)
  local log_repair
  ctx.repair.run(function(result, err)
    log_repair = { result = result, error = err }
  end)
  assert(vim.wait(3000, function()
    return log_repair ~= nil
  end, 10))
  equal(log_repair.error, nil, "repair can recover from a compilation log without cleaning")
  equal(log_repair.result.mode, "existing_log", "repair prefers log recovery over a rebuild")
  equal(ctx.call_count("BuildProject"), calls_after_repair, "ready and log-only repair do not rebuild")

  sourcekit.reload = original_reload
  ctx.xcode.set_mcp(ctx.transport)
  state.set_workspace({ id = "workspace-test", path = ctx.workspace_path, scheme = "App" })
  vim.fn.confirm = original_confirm
  equal(repaired.error, nil, "confirmed LSP repair completes")
  equal(repaired.result.ok, true, "confirmed repair establishes LSP settings")
  equal(repaired.result.mode, "clean_mcp_build", "repair uses the confirmed clean/build recovery")
  equal(repaired.result.sourcekit.restarted, 1, "repair reloads SourceKit after compiler settings recovery")
  equal(ctx.call_count("BuildProject"), build_calls_before + 1, "repair uses an MCP build after cleaning")
  equal(build_server.status().lsp_ready, true, "repair leaves the compiler database ready")

  -- The CLI clean and MCP builds share a guard, including across context changes.
  local original_system = vim.system
  local pending_clean
  vim.system = function(_, _, on_exit)
    pending_clean = on_exit
    return {}
  end
  local guarded_clean
  ctx.clean.run(function(result, err)
    guarded_clean = { result = result, error = err }
  end)
  equal(state.get().building, true, "clean reserves the shared build operation")
  local calls_before_guard = ctx.call_count("BuildProject")
  local blocked_build
  ctx.build.build(function(_, err)
    blocked_build = err
  end)
  equal(blocked_build.code, "clean_in_progress", "MCP builds cannot start during clean")
  equal(ctx.call_count("BuildProject"), calls_before_guard, "blocked build issues no MCP request")
  local duplicate_clean
  ctx.clean.run(function(_, err)
    duplicate_clean = err
  end)
  equal(duplicate_clean.result.reason, "clean_in_progress", "duplicate clean is rejected")
  state.set_workspace({ id = "workspace-test", path = ctx.workspace_path, scheme = "Other" })
  local blocked_after_switch
  ctx.build.build(function(_, err)
    blocked_after_switch = err
  end)
  equal(blocked_after_switch.code, "clean_in_progress", "switching context cannot bypass an active clean")
  pending_clean({ code = 0, stdout = "", stderr = "" })
  assert(vim.wait(3000, function()
    return guarded_clean ~= nil
  end, 10))
  equal(guarded_clean.result.reason, "context_changed", "stale clean completion is reported")
  equal(ctx.clean.is_running(), false, "stale completion releases the clean guard")
  equal(state.get().building, false, "stale clean does not change the new context's build state")

  state.set_workspace({ id = "workspace-test", path = ctx.workspace_path, scheme = "App" })
  vim.system = function()
    error("fake spawn failure")
  end
  local spawn_failure
  ctx.clean.run(function(result, err)
    spawn_failure = { result = result, error = err }
  end)
  equal(spawn_failure.result.reason, "could_not_start", "clean spawn failures are reported")
  equal(state.get().building, false, "spawn failure releases the shared build operation")
  vim.system = original_system

  local cancelled_clean_calls = 0
  vim.fn.confirm = function()
    cancelled_clean_calls = cancelled_clean_calls + 1
    return 2
  end
  vim.fn.delete(clean_log)
  vim.cmd("XcodeClean")
  equal(cancelled_clean_calls, 1, "standalone clean asks for confirmation")
  equal(vim.fn.filereadable(clean_log), 0, "cancelled standalone clean does not run xcodebuild")
  vim.fn.confirm = original_confirm

  vim.env.PATH = old_path
  vim.env.HOME = old_home
end
