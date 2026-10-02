local test_source = debug.getinfo(1, "S").source
if test_source:sub(1, 1) == "@" then
  test_source = test_source:sub(2)
end
local test_dir = vim.fn.fnamemodify(test_source, ":h")
local context = dofile(test_dir .. "/helpers.lua")
dofile(test_dir .. "/unit/commands.lua")()

for _, spec_name in ipairs({
  "core",
  "bootstrap",
  "ui",
  "project",
  "testing",
  "mcp",
  "build_server",
  "build_clean_lifecycle",
  "lsp_repair",
  "operations",
  "command_contract",
}) do
  dofile(test_dir .. "/integration/" .. spec_name .. ".lua")(context)
end

context.cleanup()
print("xcode-mcp.nvim tests: ok")
