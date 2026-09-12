local M = {}

function M.parse(args)
  local raw = args.args or ""
  local values = {}
  local value = {}
  local quote
  local escaped = false

  local function finish_value()
    if #value == 0 then
      return
    end
    table.insert(values, table.concat(value))
    value = {}
  end

  for index = 1, #raw do
    local character = raw:sub(index, index)
    if escaped then
      table.insert(value, character)
      escaped = false
    elseif character == "\\" then
      escaped = true
    elseif quote then
      if character == quote then
        quote = nil
      else
        table.insert(value, character)
      end
    elseif character == '"' or character == "'" then
      quote = character
    elseif character:match("%s") then
      finish_value()
    else
      table.insert(value, character)
    end
  end

  if escaped then
    table.insert(value, "\\")
  end
  finish_value()
  return values
end

function M.value(args)
  return table.concat(M.parse(args), " ")
end

return M
