# xcode-mcp.nvim

Neovim integration for Xcode's Model Context Protocol tools.

## Project

- This is a Neovim plugin written in Lua.
- The compatibility target is Xcode 27's headless MCP configuration.
- Do not assume Xcode 26's windowed MCP behavior; tool names, arguments, and
  availability can differ between windowed and headless modes.
- Source lives in `lua/xcode/`; tests live in `tests/`.
- There is no separate build step or generated source.
- Keep transports and picker adapters optional; do not add local machine paths.

For the Xcode MCP and headless tool catalog, use the community-maintained
[Xcode Tools Documentation][xcode-tools-docs]. Treat Xcode's exposed MCP
schema and tool list as authoritative if the reference differs.

[xcode-tools-docs]: https://github.com/artemnovichkov/xcode-tools-docs

## Code

- Use two-space indentation, no tabs, and no trailing whitespace.
- Keep public APIs and asynchronous callback behavior stable unless the task says otherwise.
- Prefer small, focused functions and shared helpers over duplicated parsing or normalization logic.
- Route run/workspace state changes through `lua/xcode/state.lua`.
- Preserve unrelated working-tree changes.

## Documentation

- Update `README.md` when changes affect user-facing behavior, commands,
  configuration, integrations, requirements, or setup.
- Keep the README concise and aligned with the Xcode 27 headless MCP workflow.

## Tests

Run from the repository root with a clean Neovim environment:

```sh
nvim --headless -u NONE -i NONE --cmd 'set rtp^=.' -l tests/xcode_spec.lua
```

The suite uses temporary fixtures and mocked MCP responses. It does not require
a user Neovim configuration or a live Xcode connection.

Before finishing, also run:

```sh
git diff --check
```
