std = "lua51"

ignore = {
  "211", -- unused locals are allowed in adapter and fixture modules
  "212", -- callback arguments are often required by stable callback contracts
  "311", -- staged parser values may intentionally be replaced
  "411", -- local names may be reused in separate command scopes
  "421", -- test scopes may intentionally shadow fixture helpers
  "431", -- domain terms such as context and value are intentionally reused
  "631", -- line length is handled by StyLua and style review
}

globals = {
  "vim",
}
