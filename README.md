# xcode-mcp.nvim

Use [Xcode 27's headless MCP server](https://github.com/artemnovichkov/xcode-tools-docs) from Neovim.
Build, run, test, inspect console output, switch schemes and destinations,
and render SwiftUI previews without leaving your editor. Most project
operations use MCP and one explicitly selected Xcode workspace with the
headless `workspaceIdentifier` context. Optional interactive LLDB debugging
uses Neovim's DAP integration and Xcode's `lldb-dap`.

## Requirements

- macOS
- Neovim 0.10 or newer
- Xcode 27 with `xcrun mcpbridge` available

Optional integrations are available for interactive debugging and
SourceKit-LSP build settings.

## Installation

Install the plugin with your preferred plugin manager. For
[lazy.nvim](https://github.com/folke/lazy.nvim), add a spec like this and
use the GitHub repository directly:

```lua
{
  "mrumpelnik/xcode-mcp.nvim",
  lazy = false,
  config = function()
    require("xcode").setup({
      startup = { mode = "single" },
    })
  end,
}
```

The plugin starts its included `xcrun mcpbridge` transport on the first
connection or tool call. To use another MCP client, pass it as `mcp`:

```lua
require("xcode").setup({ mcp = client })
```

The default transport supports optional standard MCP progress notifications.
For raw tool calls, pass `on_progress` as the fourth argument; servers that do
not send progress continue to complete normally. The plugin also exposes
`require("xcode").activity()` and the optional `ui.progress` callback so
users can integrate progress with a statusline or Neovim's message area
without the plugin depending on a UI framework. A configured `ui.progress`
callback receives a terminal event for every request with `terminal = true`,
`done = true`, and `status` set to `success`, `failure`, `cancelled`, or
`disconnected`, so integrations can clear or update their message area.

For personal wire debugging, set `mcp_stdio.trace = true` to append complete
JSON-RPC traffic to `mcp_stdio.trace_path` as JSONL. Tracing is disabled by
default. Trace files contain unredacted request and response payloads, which
may include paths, source, credentials, or other sensitive data. Do not commit
or share them; protect and remove them according to your retention policy. The
plugin does not rotate or delete trace files.

### Enable Xcode's headless service

Enable headless mode once in Terminal, outside Neovim:

```sh
sudo xcrun mcp-server enable
xcrun mcp-server open /absolute/path/to/MyApp.xcodeproj
xcrun mcp-server status
```

`open` starts or reuses the headless service and opens the specified project or
workspace. The explicit `open` command is optional when the plugin opens a
workspace through `XcodeOpenWorkspace`.

`enable` changes Xcode's permission setting and requires `sudo`. The plugin
connects to the service but does not change its permissions or manage its
lifecycle. The first `XcodeOpenWorkspace` request is the permission handshake;
Xcode Service owns the approval prompt. If a request is denied without a
prompt, inspect the service state with:

```sh
xcrun mcp-server status --format json
```

The plugin opens a configured startup project through `XcodeOpenWorkspace` so
headless Xcode can request approval before workspace listing begins.

## Configuration

Most users can start with the default configuration. Useful options include:

```lua
require("xcode").setup({
  developer_dir = nil,                -- use the active Xcode by default
  startup = {
    mode = "single",                 -- "single", "nearest", or "select"
  },
  quickfix = {
    open_on_error = true,
  },
  console = {
    tail = 500,
    refresh_interval_sec = 0,       -- opt-in polling; 5 is a useful value
    output_type = "all",            -- all, stdio, or oslog
    oslog_severity = nil,
    pattern = nil,
    context_lines = 0,
    include_metadata = false,
  },
  preview = {
    refresh_on_save = false,
    refresh_debounce_ms = 250,
  },
  test_explorer = {
    split = "vertical",               -- or "horizontal"
    width = 72,
    line_numbers = true,
  },
})
```

Additional options are available for MCP request/approval timeouts, build
server synchronization, artifact roots, preview rendering, DAP debugging,
custom picker/notification handlers, and debug logging. See the complete
configuration and API reference in [REFERENCE.md](REFERENCE.md).

`project` takes precedence over startup discovery. When it is omitted, the
plugin looks for an Xcode project or workspace near the current file or
working directory. `startup` is opt-in; omit it to open a workspace manually
with `:XcodeOpenWorkspace`. Use `startup = { mode = "nearest" }` to choose the
project or workspace in the closest ancestor directory. Use
`startup = { mode = "select" }` when more than one local project or workspace
is a startup candidate.

## Optional integrations

### Interactive debugging

Install [nvim-dap](https://github.com/mfussenegger/nvim-dap):

```lua
{
  "mrumpelnik/xcode-mcp.nvim",
  lazy = false,
  dependencies = { "mfussenegger/nvim-dap" },
  config = function()
    require("xcode").setup()
  end,
}
```

Xcode's MCP surface also exposes LLDB debugger commands, so it can be useful
for occasional inspection or one-off commands. For a smooth interactive
session, however, this plugin uses DAP: MCP debugger calls are individual
request/response operations through Xcode and can be slower, while DAP provides
a persistent, structured session for breakpoints, stepping, stack frames, and
variables. Xcode ships `lldb-dap` as its DAP-compatible debugger, so the plugin
detects it and registers the adapter automatically. Start a session with
`:XcodeDapStart`.

[`nvim-dap-ui`](https://github.com/rcarriga/nvim-dap-ui) is optional. When it
is installed, xcode-mcp.nvim uses it for variables, evaluation, and the DAP
layout; its dependency [`nvim-nio`](https://github.com/nvim-neotest/nvim-nio)
is installed by nvim-dap-ui.

### SourceKit-LSP build settings

Install [xcode-build-server](https://github.com/SolaWing/xcode-build-server),
for example with Homebrew:

```sh
brew install xcode-build-server
```

Enable synchronization explicitly:

```lua
require("xcode").setup({
  build_server = {
    enabled = true,
    sync_on_workspace_open = true,
    sync_on_scheme_change = true,
    restart_sourcekit = true,
  },
})
```

This creates or refreshes `buildServer.json` beside the selected Xcode
project or workspace. A matching config alone does not mean compiler settings
are available: `:XcodeBuildServerStatus` also checks for usable Swift source
mappings and referenced file lists in the parsed compiler database. Use `:XcodeLspRepair` to recover from
an existing log; if that is not enough, it asks before running `xcodebuild
clean`, an Xcode MCP build, and a SourceKit-LSP refresh. Normal workspace opens
and builds never clean automatically. `:XcodeClean` asks before cleaning the
selected scheme with Apple's `xcodebuild clean`, using the configured DerivedData
path when available. Cleaning and MCP builds cannot run concurrently, even
across scheme or destination changes. Clean uses `build_server.timeout_sec`
(falling back to the MCP request timeout, then 120 seconds), terminates a
stalled process, and keeps its guard until exit is confirmed. An MCP build
whose completion is uncertain still blocks cleaning until explicitly
reconciled with `:XcodeReconcileOperation`. After a standalone clean, use
`:XcodeBuild` followed by `:XcodeBuildServerSync`.
Compiler-cache inspection currently targets xcode-build-server 1.3's macOS cache
layout. These commands are separate from MCP build and run support.

### Pickers and notifications

Pickers and notifications use Neovim's standard `vim.ui.select` and
`vim.notify` APIs. Any plugin that implements either API works without an
xcode-mcp.nvim adapter. Explicit backends can be supplied with
`ui.select` and `ui.notify`; set `notify = false` to disable notifications.

### Snacks image previews

[snacks.nvim](https://github.com/folke/snacks.nvim) can display rendered
SwiftUI previews inside a Neovim buffer instead of opening them in macOS
Preview. Enable its image module and use a preview handler:

```lua
{
  "folke/snacks.nvim",
  opts = { image = { enabled = true } },
}

require("xcode").setup({
  preview = {
    handler = function(path)
      vim.cmd("botright vsplit")
      Snacks.image.buf.attach(0, { src = path })
      return true
    end,
  },
})
```

Snacks image rendering requires a terminal with graphics protocol support,
such as Kitty or Ghostty. See the [Snacks image documentation](https://github.com/folke/snacks.nvim/blob/main/docs/image.md)
for supported terminals and formats.

## Commands

Commands cover workspace and context selection, build and run, tests and
previews, diagnostics, device interaction, SourceKit-LSP repair and cleaning,
build-server synchronization, and optional DAP-based interactive debugging.

```vim
:XcodeOpenWorkspace [path]
:XcodeBuild
:XcodeClean
:XcodeLspRepair
:XcodeBuildServerStatus
:XcodeRunProject
:XcodeRunAllTests
:XcodeTestExplorer
:XcodeStatus
```

See the [complete command reference](REFERENCE.md#commands) in REFERENCE.md.
For native Neovim help, use `:help xcode-mcp.nvim`. For environment and
connection diagnostics, use `:checkhealth xcode` or `:XcodeHealth`.

## Lua API

```lua
local xcode = require("xcode")

xcode.setup({})
xcode.open()
xcode.build()
```

See [REFERENCE.md](REFERENCE.md) for the complete Lua API, callback and error contract,
module helpers, command reference, artifacts, device sessions, actions, and
optional integrations. `xcode.status()` returns compact state by default;
use `xcode.status({ details = true })` for cached lists and raw results.

## Tests

Install the local tooling with Homebrew:

```sh
brew install neovim stylua luacheck
```

Run the complete local check (formatting, linting, and tests) with:

```sh
make check
```

Individual commands are also available as `make format`, `make format-check`,
`make lint`, and `make test`. The test suite uses mocked MCP responses and does
not require a live Xcode connection. The GitHub Actions workflow runs the
mocked checks on a standard GitHub-hosted macOS runner. It does not provide a
live Xcode MCP smoke test; perform that manually with Xcode 27 for
compatibility testing.

## References

- [Apple: Giving external agents access to Xcode](https://developer.apple.com/documentation/xcode/giving-external-agents-access-to-xcode)
- [Apple: Xcode 27 release notes](https://developer.apple.com/documentation/xcode-release-notes/xcode-27-release-notes)
- [Xcode Tools Documentation](https://github.com/artemnovichkov/xcode-tools-docs)

## License

MIT. See [LICENSE](LICENSE).
