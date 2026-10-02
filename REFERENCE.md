# Lua API reference

This document is the complete Lua API and command reference for
xcode-mcp.nvim's Xcode 27 headless MCP workflow. The [README](README.md) covers
installation, configuration, and a quick-start example; this file covers call
signatures, options, returned values, commands, and stateful helpers.

## Conventions

Require the root module once and call `setup()` before using workspace-bound
operations:

```lua
local xcode = require("xcode")

xcode.setup({})
xcode.open("/path/to/App.xcworkspace", function(workspace, err)
  if err then
    vim.notify(err.message, vim.log.levels.ERROR)
  end
end)
```

Asynchronous callbacks use this shape:

```lua
callback(value, err, context)
```

The third argument is optional metadata. Workspace-bound request helpers pass
the captured context snapshot; collection helpers may add the raw MCP result
as `metadata.result`. On a normal error, `value` is `nil`. A timeout or
connection loss can return a partial value together with an error because
Xcode may still be processing the request.

Errors are tables with at least `message`. They may also include `code`,
`tool`, `stale`, `timeout`, `disconnected`, `dispatched`, `dispatch_state`,
`pre_dispatch`, and `operation_may_still_be_running`. A pre-dispatch error has
`dispatched = false` and can be retried. A partial stdio write has
`dispatch_state = "partial"` and is treated as uncertain rather than safely
retryable. Treat `timeout`, `disconnected`, and `operation_may_still_be_running`
as uncertain completion when the request was dispatched: the plugin does not
claim that Xcode stopped the underlying build, test, run, preview, or device
operation.

Workspace-bound helpers automatically add the selected Xcode
`workspaceIdentifier` to headless MCP calls. If the workspace, scheme,
destination, or test plan changes while a request is in flight, the result is
reported as stale and is not written into the active cache.

## Root module: `require("xcode")`

### Setup and MCP connection

| Function | Description |
| --- | --- |
| `setup(opts)` | Merge configuration, install the default transport, register commands, and initialize integrations. Returns the root module. |
| `set_mcp(transport)` | Use a custom MCP transport. The transport may expose `connect`, `disconnect`, `call`, and capability/list methods. Long-running transports should set `dispatch_provenance = true` and pass dispatch metadata as the callback's third argument. |
| `connect(callback)` | Connect to the configured MCP transport and refresh capabilities when supported. |
| `disconnect(callback)` | Disconnect and clear workspace, operation, and cached context state. |
| `is_connected()` | Return the transport's connection state, or `nil` when the transport cannot report it. |
| `reconcile_operation(name, operation_id)` | Clear the local retry guard for a matching uncertain operation. This does not cancel or verify the operation in Xcode. |
| `call(tool, arguments, callback, options)` | Call a raw Xcode MCP tool. This does not add workspace context; use a workspace helper for contextual calls. `options.on_progress(progress)` receives optional MCP progress notifications. |
| `refresh_capabilities(callback)` | Refresh the Xcode headless `tools/list` capability map. |

The raw call API remains suitable for tools that are not wrapped by the
plugin:

```lua
xcode.call("SomeXcodeTool", { example = true }, function(result, err)
  -- result is the normalized MCP result
end, {
  on_progress = function(progress)
    -- progress.progress, progress.total, progress.message
  end,
})
```

### Workspace and selection

```lua
xcode.open(path, callback)       -- path is optional; discovery/picking is used
xcode.close(callback)
xcode.select_scheme(callback)
xcode.select_destination(callback)
xcode.toggle_workspaces()
xcode.select_test_plan(callback)
xcode.switch_test_plan(name, callback)
```

Selections are stored in `require("xcode.state")` and are included in later
workspace-bound calls. A workspace entry has an Xcode identifier/path and may
also contain `scheme`, `destination`, `test_plan`, and `test_plan_path`.

### Build, run, console, and preview

```lua
xcode.build(callback)
xcode.build({ build_for_testing = true }, callback)
xcode.build_for_testing(callback)
xcode.repeat_last_build(callback)
xcode.build_log(callback)
xcode.errors(callback)
xcode.toggle_build_log()

xcode.run(callback, { unlock_device = true })
xcode.stop(callback)
xcode.repeat_last_run(callback)

xcode.console(callback, {
  output_type = "all",       -- "all", "stdio", or "oslog"
  oslog_severity = { "error", "fault" },
  pattern = "network",
  context_lines = 2,
  include_metadata = true,
  tail = 500,
  refresh_interval_sec = 5,   -- polling is opt-in
})
xcode.toggle_console(callback, opts)

xcode.preview(callback, {
  definition_index = 1,
  color_scheme = "light",
  orientation = "portrait",
  variant_overrides = {},
})
xcode.refresh_preview(callback)
```

`build()` accepts either `build(callback)` or `build(opts, callback)`.
`build_for_testing()` forces `build_for_testing = true` in the options.
Build results include normalized `success`, `result`, `issues`, `log`,
`context`, `build_for_testing`, and `artifacts` fields when collection
completes. If the build succeeds but `GetBuildLog` cannot be fetched, the
result still has `success = true` and the callback receives `value, nil`;
`diagnostics_error` retains the log-fetch failure. A build request failure is
still returned as the callback error. Build and test artifacts can be read
through the helpers described below.

The run state is plugin-owned. `xcode.status().running` only becomes `true`
after a successful `RunProject` response and is not cleared on an uncertain
timeout/disconnect. `unlock_device` is a user-facing hint retained with the
last-run context; Xcode still receives the headless run request defined by the
MCP tool schema.

Console filtering options are translated to Xcode's headless arguments:
`output_type` to `outputType`, `oslog_severity` to `oslogSeverity`, `tail` to
`tailLimit`, `context_lines` to `contextLines`, and `include_metadata` to
`includeMetadata`. Polling only runs while the console scratch buffer is open,
a launch session reference exists, and `refresh_interval_sec` is greater than
zero. Only one polling request is in flight at a time.

Preview options may also include `handler`, `canvas_control_overrides`,
`localization`, and `timeout`. Preview refresh-on-save is configured with:

```lua
xcode.setup({
  preview = {
    refresh_on_save = true,
    refresh_debounce_ms = 250,
  },
})
```

### Tests

```lua
xcode.tests(callback)                 -- open the test explorer
xcode.test_explorer(callback)
xcode.toggle_test_explorer()
xcode.test_plans(callback)
xcode.test_all(callback)
xcode.test(test_identifier, callback)
xcode.test_selected(callback)
xcode.test_at_cursor(callback)
xcode.repeat_last_test(callback)
xcode.search_tests(query, callback)
local matches = xcode.complete_tests(arglead)
```

When the test explorer is open, `test_all()` and `test_selected()` use its
current selection. `test(test_identifier, callback)` runs an explicit test;
`test_at_cursor()` resolves the current buffer and cursor location. Test list
and result caches are scoped to the active workspace, scheme, destination, and
test plan.

### Targets and diagnostics

```lua
xcode.targets(callback)
xcode.toggle_targets()
xcode.refresh_code_issues(callback)       -- current buffer
xcode.refresh_code_issues(path, callback) -- explicit file
```

For lower-level target operations, use `require("xcode.project.targets")`.
The following forms are supported:

```lua
local targets = require("xcode.project.targets")

targets.get_build_settings("App", callback)
targets.get_build_settings({ targetName = "App", projectPath = project }, callback)

targets.update_build_setting("App", "SWIFT_VERSION", "6.0", callback)
targets.update_build_setting({
  targetName = "App",
  build_setting_name = "OTHER_SWIFT_FLAGS",
  build_setting_value = "-DDEBUG",
  append_value = true,
}, callback)

targets.get_file_compiler_flags("App", "Sources/App.swift", callback)
targets.update_file_compiler_flags("App", "Sources/App.swift", "-DDEBUG", callback)
```

Table options accept both snake_case names shown above and the corresponding
headless MCP camelCase names. File paths are project-relative in MCP requests;
absolute paths inside the selected project are normalized, and paths outside
the selected project are rejected with `code = "outside_project"`.

`xcode.refresh_code_issues()` returns a cache entry containing `items`,
`errors`, `warnings`, `file_path`, `project_file_path`, and the raw result.
Message-only issues are retained as project-level quickfix entries even when
they do not have a source line.

## Module APIs

The root module covers the common workflow. These modules expose the same
operations for integrations, custom commands, and pickers.

### Workspace, scheme, destination, and test plans

```lua
local workspace = require("xcode.project.workspace")
workspace.list(callback)
workspace.open(path, callback)
workspace.close(callback)
workspace.call(tool, extra_args, callback) -- injects workspaceIdentifier
workspace.current()
workspace.root()
workspace.buffer_path(buffer)
workspace.buffer_in_project(buffer)
workspace.path_in_project(path)             -- inside, absolute_path
workspace.complete(arglead)

local scheme = require("xcode.project.scheme")
scheme.list(callback)
scheme.switch(name, callback)
scheme.complete(arglead)

local destination = require("xcode.project.destination")
destination.list(callback, { include_incompatible = true })
destination.switch(name, callback)
destination.complete(arglead)

local plans = require("xcode.testing.plans")
plans.list(callback)
plans.switch(name, callback)
plans.is_current()
plans.complete(arglead)
```

`scheme.select` is an alias for `scheme.select_scheme`; destination exposes
both `select` and `select_destination`; test plans expose `select` and
`select_test_plan`.

### Build and test artifacts

```lua
local build = require("xcode.build")
local artifacts = build.artifacts(result)
build.read_artifact("full_log_path", callback, result)
build.open_artifact("xcresult_bundle_path", result)

local test = require("xcode.testing.test")
local test_artifacts = test.artifacts(result)
test.read_artifact("full_summary_path", callback, result)
test.open_artifact("full_console_logs_path", result)
test.open_console_log(callback, result)
```

The artifact kinds are `full_log_path`, `full_summary_path`,
`full_console_logs_path`, `xcresult_bundle_path`, `full_test_list_path`,
`full_scheme_list_path`, `full_run_destination_list_path`,
`full_test_plan_list_path`, `full_target_list_path`, and
`full_template_list_path`. Returned paths are canonicalized and validated
against recognized Xcode output roots. Xcode 27 `ActionArtifacts` paths use the
tool directory as their provenance and may have opaque UUID filenames; the
plugin does not infer their kind from the basename. Add an explicit root with
`artifacts = { roots = { "/path/to/output" } }` when Xcode writes an artifact
elsewhere. `artifacts.path(result, kind)` and `artifacts.read(path)` are
available from `require("xcode.artifacts")` for custom integrations. Pass
`{ kind = "full_log_path" }` to `artifacts.read` when the result kind is
known.

### Test list and result helpers

```lua
local test = require("xcode.testing.test")
test.list(callback)
test.list({ search = "login", filter = "enabled" }, callback)
test.all(callback)
test.some(test_identifier, callback)
test.at_cursor(callback)
test.search(query, callback)
test.filter(query, callback)       -- text-search helper
test.complete(arglead)
test.repeat_last(callback)
test.items(result)
test.items_async(result, function(items, err)
  -- consume the normalized items or handle err
end)
test.summary(result)
test.failure_items(result)
test.result_items(result)
```

Large Xcode test lists may be file-backed. The module reads those files through
the safe artifact layer and caches normalized test items for search,
completion, and repeat actions. `search` is a text query; `filter` accepts
`enabled`, `disabled`, or a predicate function.

Schemes, run destinations, test plans, and targets use the same file-backed
list contract when Xcode returns their corresponding `full*ListPath` field.
Their `list` callbacks load those optional artifacts asynchronously and retain
inline entries when an artifact cannot be read; the lower-level modules also
expose `items_async(result, callback)` for the same contract.

### Device interaction sessions

```lua
local device = require("xcode.device")

device.start({ device_identifier = "DEVICE-ID" }, callback)
device.start_session("DEVICE-ID", callback)       -- workspace-free session
device.start_workspace_session({ device_identifier = "DEVICE-ID" }, callback)
device.install_and_run({
  command_line_arguments = {},
  environment_variables = {},
}, callback)
device.synthesize("tap(x: 10, y: 20)", callback)
device.screenshot(callback)
device.hierarchy(callback)
device.inspect(callback)
device.end_session(callback)
```

`start()` and `start_workspace_session()` use
`DeviceInteractionStartWorkspaceSession` by default and require a selected
workspace. `start_session()` uses the workspace-free
`DeviceInteractionStartSession` tool and requires a device identifier.
`install_and_run()` requires a workspace-bound session from the currently
selected workspace; an old session can still be ended after switching
workspaces. `synthesize()` also
accepts an options table with `interaction_command` (or
`activation_bundle_id` for the app activation command). `inspect()` captures
both a screenshot and hierarchy, displays the result in a scratch buffer, and
closes only a session that it created itself.
`device.session()` returns redacted session metadata while preserving safe
inspection fields such as `screenshotPath`, `thumbnailScreenshotPath`,
`hierarchyPath`, `logsPath`, and `applicationState`. Device interaction session
keys are shown only as `[redacted]`; raw device results and command or
environment values are not included in status or operation data. A start
response without a session key is reported as `code = "device_session_key_missing"`
and is not cached as an active session.

Option aliases include `device_identifier`/`deviceIdentifier`,
`session_identifier`/`sessionIdentifier`, and
`interaction_session_key`/`interactionSessionKey`.

### Actions, status, and health

```lua
local actions = require("xcode.actions")
local definitions = actions.list()       -- `all()` is an alias
local action = actions.get("build.run")
local available, reason = actions.is_available("build.run")
actions.run("build.run", callback)

local xcode = require("xcode")
local status = xcode.status()                    -- compact status
local detailed_status = xcode.status({ details = true })
xcode.reconcile_operation("build", operation_id)
local health = require("xcode.health")
health.check(callback)
health.show(callback)
health.toggle()
```

Action IDs are stable menu/keymap identifiers:
`workspace.open`, `workspace.close`, `scheme.select`, `destination.select`,
`build.run`, `build.for_testing`, `build.repeat`, `run.start`, `run.stop`,
`run.repeat`, `console.show`, `test.all`, `test.repeat`, `test.cursor`,
`preview.render`, `preview.refresh`, `diagnostics.refresh`,
`device.inspect`, `device.start`, and `device.end`.

`actions.is_available(id)` returns `false, reason` for an unknown action, an
unsupported Xcode tool, or a missing active context. Capability discovery is
optimistic until the transport reports its tool list; after discovery, every
tool in the action definition's `tools` list must be supported. `actions.run()`
returns `nil, error` in those cases. The action registry supplies callbacks and
metadata for consumers; consumers own their menus and keymaps.

`xcode.status()` combines compact plugin context with `mcp` transport status.
The default result omits large cached lists and raw operation results; pass
`{ details = true }` when those details are needed. Useful compact fields
include `workspace`, `workspace_id`, `scheme`, `destination`, `test_plan`,
`building`, `running`, `operations`, `last_build`, `last_tests`, and `mcp`.
Detailed status additionally includes `last_run`, `last_test_run`,
`last_preview`, `last_device`, cached lists, and `capabilities`.
`mcp.status().last_error` retains the last operation error;
`mcp.status().transport_error` is reserved for connection failures. Health
checks use the local server status and client connection state, so an ordinary
tool error remains diagnostic context without making a connected service
unhealthy. Health checks run `xcrun mcp-server status` with the same resolved
`developer_dir`/`DEVELOPER_DIR` as the stdio transport; they do not enable
permissions or start/stop the Xcode service.

### MCP and state extensions

```lua
local mcp = require("xcode.mcp")
mcp.supports("BuildProject")
mcp.capability_status("BuildProject") -- "supported", "unsupported", or "unknown"
mcp.capabilities_discovered()
mcp.capabilities()
mcp.tools()
mcp.status()

local state = require("xcode.state")
state.snapshot()
state.context_snapshot()
state.context_key()
state.matches_context(context)
state.begin_operation(name, context, details)
state.update_operation(name, operation, details)
state.finish_operation(name, operation, details)
state.operation(name)
```

State mutations for workspace, run, operation, capability, and test-plan
changes should go through `xcode.state`. `state.get()` returns the live state
table for internal integrations; `state.snapshot()` returns a deep copy.
Consumers should normally prefer `xcode.status()` and the module-level
helpers over mutating state directly.

## Configuration

Pass a table to `xcode.setup(opts)`. Nested tables are merged with these
defaults; set an option to `nil` where supported to use the default behavior.
The default transport runs `xcrun mcpbridge` and uses `DEVELOPER_DIR` when
`developer_dir` is configured.

```lua
require("xcode").setup({
  project = nil,                -- explicit .xcodeproj/.xcworkspace path
  developer_dir = nil,         -- Xcode toolchain; nil uses the active one
  mcp = nil,                    -- custom MCP transport object
  mcp_stdio = {
    request_timeout_sec = 120,
    long_running_request_timeout_sec = 0, -- 0 falls back to request_timeout_sec
    trace = false,
    trace_path = nil,
  },
  mcp_approval = {
    timeout_sec = 120,
    retry_interval_sec = 1,
  },
  startup = nil,               -- { mode = "single"|"nearest"|"select" }
  quickfix = {
    open_on_error = true,
  },
  build_server = {
    enabled = false,
    command = "xcode-build-server",
    sync_on_workspace_open = true,
    sync_on_scheme_change = true,
    restart_sourcekit = true,
    timeout_sec = 120,
  },
  artifacts = {
    roots = {},                 -- additional allowed artifact directories
  },
  console = {
    tail = 500,
    auto_scroll = true,
    refresh_interval_sec = 0,   -- 0 disables polling
    output_type = "all",       -- "all", "stdio", or "oslog"
    oslog_severity = nil,
    pattern = nil,
    context_lines = 0,
    include_metadata = false,
  },
  test_explorer = {
    split = "vertical",        -- or "horizontal"
    width = 72,
    height = 12,
    line_numbers = true,
  },
  preview = {
    handler = nil,
    definition_index = nil,
    color_scheme = nil,
    orientation = nil,
    variant_overrides = nil,
    refresh_on_save = false,
    refresh_debounce_ms = 250,
  },
  dap = {
    attach_timeout_sec = 30,
    disconnect_timeout_sec = 5,
    initialize_timeout_sec = 30,
    stop_frame_timeout_sec = 5,
    stop_on_entry = false,
    request_exception_info = false,
  },
  ui = {
    select = nil,                -- replacement for vim.ui.select
    notify = nil,                -- replacement for vim.notify
    progress = nil,              -- optional live progress callback
  },
  notify = true,
  debug = false,
})
```

`startup` is opt-in. `single` opens only when discovery finds one candidate;
`nearest` chooses the closest candidate; and `select` prompts when multiple
candidates are found. `project` takes precedence over discovery.

When `mcp_stdio.trace` is enabled, the built-in stdio transport appends complete JSON-RPC messages to `mcp_stdio.trace_path` as JSONL. If no path is supplied, it uses Neovim's standard log directory. Tracing is disabled by default and only applies to the built-in stdio transport. Trace files are unredacted and may contain paths, source, credentials, or other sensitive request and response data. Protect and remove them according to your retention policy; the plugin does not rotate or delete them.

Progress notifications are optional: the default stdio transport requests and forwards standard MCP `notifications/progress` messages, but a server may send none. Missing progress never delays or changes the final request result. Custom transports may ignore `options.on_progress` and continue using the existing completion callback.

The plugin stores the latest progress in `state.get().mcp_progress` and exposes `require("xcode").activity()` for optional statusline integrations. The function returns an empty string when no Xcode operation is active. The plugin does not depend on lualine or any other statusline implementation.

For a message-area integration, configure `ui.progress` with a callback receiving the progress table. This callback is optional and is not enabled by the default configuration. In addition to progress notifications, it receives one terminal event for every request (including requests with no progress) with `terminal = true`, `done = true`, and `status` equal to `success`, `failure`, `cancelled`, or `disconnected`; use that event to clear or update the message area:

```lua
require("xcode").setup({
  ui = {
    progress = function(progress)
      if progress.terminal then
        vim.api.nvim_echo({ { "", "None" } }, false, {})
        return
      end
      local message = progress.message or progress.tool or "Working"
      if progress.progress and progress.total then
        message = message .. " · " .. progress.progress .. "/" .. progress.total
      end
      vim.api.nvim_echo({ { "Xcode: " .. message, "None" } }, false, {})
    end,
  },
})
```

`mcp_approval` controls how long the plugin waits and how often it retries
while Xcode requests headless-service permission. It does not enable the
service or approve permissions; use `xcrun mcp-server enable` separately.

`build_server` synchronizes `buildServer.json` with
[xcode-build-server](https://github.com/SolaWing/xcode-build-server) when
enabled. Build-server status distinguishes a matching `buildServer.json` from
a Swift compiler database with usable source mappings and file lists.
`:XcodeLspRepair` tries the latest Xcode build
log first, then asks before running `xcodebuild clean`, an MCP build, and a
SourceKit-LSP refresh. `:XcodeClean` asks before running `xcodebuild clean` for
the selected scheme and configured DerivedData path. Clean and MCP build
operations cannot overlap, including across context changes. Uncertain MCP
builds block cleaning until completion or explicit reconciliation. Clean uses
the positive `build_server.timeout_sec`, falling back to the MCP request
timeout and then 120 seconds; termination keeps its guards until confirmed
process exit. Normal builds and workspace opens never clean.
Compiler-cache inspection uses xcode-build-server 1.3's macOS cache layout.
`artifacts.roots` permits reading result files outside the paths returned
directly by Xcode. `preview.handler`, `ui.select`, and `ui.notify`
accept callback functions for custom integrations. `mcp` replaces the default
stdio transport entirely. Custom MCP transports use dot-call methods:
`connect(callback)`, `disconnect(callback)`, `is_connected()`,
`call(tool, arguments, callback, options)`, and optionally
`list_tools(callback)`. Methods are invoked without a `self` argument; callback
completion is the supported asynchronous contract. A synchronous `call` or
`list_tools` result may be returned directly, but transports should not return
request handles as results.

## Commands

The plugin registers the following commands. Commands are grouped by area;
where two names share behavior, they are shown together as aliases.

### Connection and workspace

- `:XcodeMCPConnect` / `:XcodeMCPDisconnect` /
  `:XcodeReconcileOperation[!] [name]`
- `:XcodeOpenWorkspace [path]` / `:XcodeSelectWorkspace`
- `:XcodeCloseWorkspace`
- `:XcodeListSchemes` / `:XcodeSelectScheme`
- `:XcodeSwitchScheme [name]`
- `:XcodeListRunDestinations` / `:XcodeListDestinations`
- `:XcodeSelectRunDestination` / `:XcodeSelectDestination`
- `:XcodeSwitchRunDestination [name]`
- `:XcodeListWorkspaces`
- `:XcodeToggleWorkspaces`
- `:XcodeStatus`
- `:XcodeToggleStatus`
- `:XcodeHealth`
- `:XcodeToggleHealth`

### Build, run, and console

- `:XcodeBuildProject` / `:XcodeBuild`
- `:XcodeBuildForTesting`
- `:XcodeClean` (runs `xcodebuild clean` for the selected project/workspace and scheme)
- `:XcodeLspRepair` (tries existing build logs first; asks before clean and MCP rebuild)
- `:XcodeRepeatLastBuild`
- `:XcodeBuildServerSync`
- `:XcodeBuildServerStatus`
- `:XcodeRunProject`
- `:XcodeStopProject`
- `:XcodeRepeatLastRun`
- `:XcodeGetBuildLog`
- `:XcodeToggleBuildLog`
- `:XcodeGetBuildErrors`
- `:XcodeGetConsoleOutput` / `:XcodeConsoleRefresh`
- `:XcodeToggleConsole`
- `:XcodeConsolePollingStart`
- `:XcodeConsolePollingStop`
- `:XcodeConsoleClear`

### Tests, targets, and previews

- `:XcodeListTargets`
- `:XcodeToggleTargets`
- `:XcodeGetTestList` / `:XcodeTestExplorer`
- `:XcodeToggleTestExplorer`
- `:XcodeRefreshTests`
- `:XcodeListTestPlans`
- `:XcodeSwitchTestPlan [name]`
- `:XcodeSelectTestPlan`
- `:XcodeToggleTestPlans`
- `:XcodeRunAllTests`
- `:XcodeRunSomeTests [identifier]`
- `:XcodeRunSelectedTests`
- `:XcodeRepeatLastTest`
- `:XcodeSearchTests [query]`
- `:XcodeRunTestAtCursor`
- `:XcodeTestStatus`
- `:XcodeToggleTestStatus`
- `:XcodeRenderPreview [index]`
- `:XcodeRefreshPreview`

The test explorer scopes tests to the active workspace, scheme, destination,
and test plan. Large test lists may be file-backed; the explorer, search, and
completion use the cached normalized list while retaining inline entries if an
optional artifact cannot be read.

### Diagnostics, settings, and devices

- `:XcodeGetTargetBuildSettings [target]`
- `:XcodeUpdateTargetBuildSetting TARGET SETTING [VALUE]`
- `:XcodeGetFileCompilerFlags TARGET FILE`
- `:XcodeUpdateFileCompilerFlags TARGET FILE [FLAGS]`
- `:XcodeRefreshCodeIssues [file]`
- `:XcodeDeviceStartSession DEVICE`
- `:XcodeDeviceStartWorkspaceSession [device]`
- `:XcodeDeviceInstallAndRun`
- `:XcodeDeviceSynthesize`
- `:XcodeDeviceScreenshot`
- `:XcodeDeviceHierarchy`
- `:XcodeDeviceEndSession`

Build diagnostics and test failures are connected to quickfix when enabled.
Message-only diagnostics remain visible as project-level entries. Omit
`[FLAGS]` from `:XcodeUpdateFileCompilerFlags` to delete the file's per-file
compiler flags.

### Debugging

These commands are registered when the optional DAP integration is available.
The `xcode.dap.start()` callback completes only after lldb-dap reports attach
success; attach failures, disconnects, and bounded startup/attach timeouts are
returned as callback errors and finish the owned DAP operation as failed.
`dap.initialize_timeout_sec` bounds destination/startup preparation and
`dap.attach_timeout_sec` bounds the lldb-dap attach. Stopping while startup is
pending cancels that startup without issuing `StopProject`.

- `:XcodeDapStart`
- `:XcodeDapStop`
- `:XcodeDapRestart`
- `:XcodeDapRepeatLast`
- `:XcodeDapContinue`
- `:XcodeDapPause`
- `:XcodeDapStepOver`
- `:XcodeDapStepIn`
- `:XcodeDapStepOut`
- `:XcodeDapToggleBreakpoint`
- `:XcodeDapPrintAtCursor` / `:XcodeDapVariables` /
  `:XcodeDapEvaluate`
- `:XcodeDapREPL` / `:XcodeDapToggleUI`
