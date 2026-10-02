-- Covers preview rendering, commands, scratch panes, and capabilities.
return function(ctx)
  local config = ctx.config
  local equal = ctx.equal
  local mcp = ctx.mcp
  local preview = ctx.preview
  local scratch = ctx.scratch
  local test = ctx.test
  local transport = ctx.transport
  local wait_for = ctx.wait_for
  local xcode = ctx.xcode

  local calls = ctx.calls
  local source = ctx.source
  local picker = require("xcode.ui.select")

  local selected_item
  local selected_index
  config.setup({
    ui = {
      select = function(items, _, callback)
        callback(items[2], 2)
      end,
    },
  })
  picker.select({ "first", "second" }, {}, function(item, index)
    selected_item = item
    selected_index = index
  end)
  equal(selected_item, "second", "picker preserves the selected item")
  equal(selected_index, 2, "picker preserves vim.ui.select's index callback")
  config.setup({})

  local rendered_preview
  local preview_callback
  local fallback_open_calls = 0
  local saved_preview_open = preview.open
  preview.open = function()
    fallback_open_calls = fallback_open_calls + 1
    return true
  end
  preview.render(source, {
    definition_index = 0,
    handler = function(path, result)
      rendered_preview = { path = path, result = result }
    end,
  }, function(path, err)
    preview_callback = { path = path, error = err }
  end)
  wait_for(function()
    return rendered_preview ~= nil and preview_callback ~= nil
  end)
  equal(rendered_preview.path, ctx.xcode_temp .. "/preview.png", "per-call handler receives rendered preview path")
  equal(
    rendered_preview.result.previewSnapshotPath,
    ctx.xcode_temp .. "/preview.png",
    "per-call handler receives render result"
  )
  equal(preview_callback.path, ctx.xcode_temp .. "/preview.png", "preview callback receives rendered path")
  equal(fallback_open_calls, 0, "per-call render handler skips system open")
  equal(calls[#calls].args.previewVariantOverrides, nil, "unset preview variants are omitted")
  preview.open = saved_preview_open

  local variant_preview
  local variant_callback
  local render_calls_before_variants = ctx.call_count("RenderPreview")
  preview.render(source, {
    definition_index = 0,
    color_scheme = "dark",
    orientation = "landscape_right",
    variant_overrides = { ["Dynamic Type"] = "Large" },
    handler = function(path, result)
      variant_preview = { path = path, result = result }
    end,
  }, function(path, err)
    variant_callback = { path = path, error = err }
  end)
  wait_for(function()
    return variant_preview ~= nil and variant_callback ~= nil
  end)
  equal(ctx.call_count("RenderPreview"), render_calls_before_variants + 1, "preview variants render once")
  local variant_call = calls[#calls]
  equal(variant_call.args.previewVariantOverrides["Color Scheme"], "Dark Appearance", "dark color scheme mapping")
  equal(variant_call.args.previewVariantOverrides.Orientation, "Landscape Right", "orientation mapping")
  equal(variant_call.args.previewVariantOverrides["Dynamic Type"], "Large", "raw variant override")

  config.setup({
    preview = {
      color_scheme = function()
        return "light"
      end,
      orientation = "portrait",
    },
  })
  local configured_preview
  preview.render(source, {
    definition_index = 0,
    handler = function(path)
      configured_preview = path
    end,
  })
  wait_for(function()
    return configured_preview ~= nil
  end)
  local configured_call = calls[#calls]
  equal(configured_call.args.previewVariantOverrides["Color Scheme"], "Light Appearance", "configured color scheme")
  equal(configured_call.args.previewVariantOverrides.Orientation, "Portrait", "configured orientation")
  config.setup({ build_server = { enabled = false } })

  equal(vim.fn.exists(":XcodeOpenWorkspace"), 2, "workspace command registered")
  equal(vim.fn.exists(":XcodeSelectWorkspace"), 2, "workspace selector command registered")
  equal(vim.fn.exists(":XcodeListWorkspaces"), 2, "workspace list command registered")
  equal(vim.fn.exists(":XcodeListSchemes"), 2, "scheme command registered")
  equal(vim.fn.exists(":XcodeSelectScheme"), 2, "scheme selector command registered")
  equal(vim.fn.exists(":XcodeSwitchScheme"), 2, "scheme switch command registered")
  equal(vim.fn.exists(":XcodeListRunDestinations"), 2, "destination command registered")
  equal(vim.fn.exists(":XcodeSelectDestination"), 2, "destination selector command registered")
  equal(vim.fn.exists(":XcodeSwitchRunDestination"), 2, "destination switch command registered")
  equal(vim.fn.exists(":XcodeBuildProject"), 2, "build command registered")
  equal(vim.fn.exists(":XcodeBuildForTesting"), 2, "build-for-testing command registered")
  equal(vim.fn.exists(":XcodeClean"), 2, "clean command registered")
  equal(vim.fn.exists(":XcodeLspRepair"), 2, "LSP repair command registered")
  equal(vim.fn.exists(":XcodeRepeatLastBuild"), 2, "repeat build command registered")
  equal(vim.fn.exists(":XcodeGetBuildLog"), 2, "build log command registered")
  equal(vim.fn.exists(":XcodeToggleBuildLog"), 2, "build log toggle command registered")
  equal(vim.fn.exists(":XcodeGetBuildErrors"), 2, "build errors command registered")
  equal(vim.fn.exists(":XcodeRunProject"), 2, "run command registered")
  equal(vim.fn.exists(":XcodeStopProject"), 2, "stop command registered")
  equal(vim.fn.exists(":XcodeRepeatLastRun"), 2, "repeat run command registered")
  equal(vim.fn.exists(":XcodeGetConsoleOutput"), 2, "console command registered")
  equal(vim.fn.exists(":XcodeConsolePollingStart"), 2, "console polling start command registered")
  equal(vim.fn.exists(":XcodeConsolePollingStop"), 2, "console polling stop command registered")
  equal(vim.fn.exists(":XcodeToggleConsole"), 2, "console toggle command registered")
  equal(vim.fn.exists(":XcodeListTargets"), 2, "target command registered")
  equal(vim.fn.exists(":XcodeToggleTargets"), 2, "target toggle command registered")
  equal(vim.fn.exists(":XcodeToggleWorkspaces"), 2, "workspace toggle command registered")
  equal(vim.fn.exists(":XcodeGetTestList"), 2, "test list command registered")
  equal(vim.fn.exists(":XcodeTestExplorer"), 2, "test explorer command registered")
  equal(vim.fn.exists(":XcodeToggleTestExplorer"), 2, "test explorer toggle command registered")
  equal(vim.fn.exists(":XcodeRefreshTests"), 2, "test refresh command registered")
  equal(vim.fn.exists(":XcodeListTestPlans"), 2, "test plan command registered")
  equal(vim.fn.exists(":XcodeSelectTestPlan"), 2, "test plan selector command registered")
  equal(vim.fn.exists(":XcodeSwitchTestPlan"), 2, "test plan switch command registered")
  equal(vim.fn.exists(":XcodeToggleTestPlans"), 2, "test plan toggle command registered")
  equal(vim.fn.exists(":XcodeTestStatus"), 2, "test status command registered")
  equal(vim.fn.exists(":XcodeToggleTestStatus"), 2, "test status toggle command registered")
  equal(vim.fn.exists(":XcodeStatus"), 2, "status command registered")
  equal(vim.fn.exists(":XcodeToggleStatus"), 2, "status toggle command registered")
  equal(vim.fn.exists(":XcodeRunSomeTests"), 2, "selected tests command registered")
  equal(vim.fn.exists(":XcodeRunSelectedTests"), 2, "explicit selected tests command registered")
  equal(vim.fn.exists(":XcodeRunTestAtCursor"), 2, "cursor test command registered")
  equal(vim.fn.exists(":XcodeRunAllTests"), 2, "all tests command registered")
  equal(vim.fn.exists(":XcodeRepeatLastTest"), 2, "repeat test command registered")
  equal(vim.fn.exists(":XcodeSearchTests"), 2, "test search command registered")
  equal(vim.fn.exists(":XcodeRenderPreview"), 2, "preview command registered")
  equal(vim.fn.exists(":XcodeRefreshPreview"), 2, "preview refresh command registered")
  equal(vim.fn.exists(":XcodeRefreshCodeIssues"), 2, "code issues command registered")
  equal(vim.fn.exists(":XcodeHealth"), 2, "health command registered")
  equal(vim.fn.exists(":XcodeDeviceStartSession"), 2, "device session command registered")
  equal(vim.fn.exists(":XcodeDeviceInstallAndRun"), 2, "device install command registered")
  equal(vim.fn.exists(":XcodeDeviceScreenshot"), 2, "device screenshot command registered")
  equal(vim.fn.exists(":XcodeDeviceHierarchy"), 2, "device hierarchy command registered")
  equal(vim.fn.exists(":XcodeDeviceEndSession"), 2, "device session end command registered")
  for _, name in ipairs({
    "toggle_status",
    "toggle_test_status",
    "toggle_workspaces",
    "toggle_test_plans",
    "toggle_targets",
    "toggle_build_log",
    "toggle_console",
    "toggle_test_explorer",
  }) do
    assert(type(xcode[name]) == "function", name .. " Lua API registered")
  end

  local no_test_selection
  test.some(nil, function(result, err)
    no_test_selection = { result = result, error = err }
  end)
  equal(
    no_test_selection.error.message,
    "open the Xcode test explorer to select tests",
    "test selection requires the explorer"
  )
  local scratch_base_win = vim.api.nvim_get_current_win()
  local scratch_base_buf = vim.api.nvim_get_current_buf()
  local scratch_id = "xcode.test.scratch"
  local first_buf, first_win = scratch.open(scratch_id, "Xcode Scratch", { "first" }, {
    filetype = "xcode-scratch",
  })
  equal(scratch.find(scratch_id), first_buf, "scratch buffer can be found by ID")
  assert(scratch.is_open(scratch_id), "scratch pane is open")
  equal(vim.b[first_buf].xcode_scratch_id, scratch_id, "scratch ID is buffer-local")
  equal(vim.bo[first_buf].buftype, "nofile", "scratch buffer is nofile")
  equal(vim.bo[first_buf].swapfile, false, "scratch buffer has no swapfile")
  equal(vim.bo[first_buf].bufhidden, "wipe", "scratch buffer is disposable")
  equal(vim.bo[first_buf].buflisted, false, "scratch buffer is unlisted")
  equal(vim.bo[first_buf].modifiable, false, "scratch buffer is read-only")

  local refreshed_buf, refreshed_win = scratch.open(scratch_id, "Xcode Scratch", { "refreshed" }, {
    filetype = "xcode-scratch",
  })
  equal(refreshed_buf, first_buf, "refresh reuses the scratch buffer")
  equal(refreshed_win, first_win, "refresh reuses the scratch window")
  equal(vim.api.nvim_buf_get_lines(first_buf, 0, -1, false)[1], "refreshed", "scratch contents refresh")

  local other_id = "xcode.test.other"
  scratch.open(other_id, "Other Scratch", { "other" })
  assert(scratch.is_open(other_id), "second scratch pane is open")
  scratch.close(scratch_id)
  assert(not scratch.is_open(scratch_id), "closing one scratch pane closes only that pane")
  assert(scratch.is_open(other_id), "closing one scratch pane preserves another pane")
  assert(vim.api.nvim_win_is_valid(scratch_base_win), "unrelated window remains valid")
  equal(vim.api.nvim_win_get_buf(scratch_base_win), scratch_base_buf, "unrelated buffer remains attached")
  scratch.close(other_id)

  local toggle_id = "xcode.test.toggle"
  local toggle_opens = 0
  local function open_toggle_scratch()
    toggle_opens = toggle_opens + 1
    return scratch.open(toggle_id, "Toggle Scratch", { "open " .. toggle_opens })
  end
  open_toggle_scratch()
  scratch.toggle(toggle_id, open_toggle_scratch)
  assert(not scratch.is_open(toggle_id), "toggle closes an open scratch pane")
  equal(toggle_opens, 1, "closing toggle does not call its opener")
  scratch.toggle(toggle_id, open_toggle_scratch)
  assert(scratch.is_open(toggle_id), "toggle opens a closed scratch pane")
  equal(toggle_opens, 2, "opening toggle calls its opener")
  scratch.close(toggle_id)

  local q_id = "xcode.test.q"
  local _, q_win = scratch.open(q_id, "Q Scratch", { "press q" })
  vim.api.nvim_set_current_win(q_win)
  vim.api.nvim_feedkeys(vim.api.nvim_replace_termcodes("q", true, false, true), "mx", false)
  wait_for(function()
    return not scratch.is_open(q_id)
  end)
  assert(vim.api.nvim_win_is_valid(scratch_base_win), "q preserves unrelated window")

  equal(mcp.supports("UnknownTool"), nil, "unknown capability remains unknown")
  xcode.set_mcp({ capabilities = { RenderPreview = false }, call = transport.call })
  equal(mcp.supports("RenderPreview"), false, "unavailable capability")
  local unavailable_tool
  mcp.call("RenderPreview", {}, function(result, err)
    unavailable_tool = err
  end)
  wait_for(function()
    return unavailable_tool ~= nil
  end)
  equal(unavailable_tool.message, "RenderPreview is not available in this Xcode version", "capability error")
  xcode.set_mcp(transport)
end
