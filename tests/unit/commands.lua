local args = require("xcode.commands.args")

return function()
  local parsed = args.parse({ args = [[target "SETTING NAME" 'value with spaces' escaped\ value]] })
  assert(#parsed == 4)
  assert(parsed[1] == "target")
  assert(parsed[2] == "SETTING NAME")
  assert(parsed[3] == "value with spaces")
  assert(parsed[4] == "escaped value")
  assert(args.value({ args = "one two" }) == "one two")
end
