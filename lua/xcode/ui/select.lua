local config = require("xcode.config")

local M = {}

local function matches_item(items, candidate)
  for _, item in ipairs(items) do
    if item == candidate then
      return true
    end
    if type(item) == "table" and type(candidate) == "table" and vim.deep_equal(item, candidate) then
      return true
    end
  end
  return false
end

function M.select(items, opts, callback)
  opts = opts or {}
  callback = callback or function() end
  if #items == 0 then
    callback(nil)
    return
  end

  local selector = config.get().ui.select or vim.ui.select
  local completed = false
  local function done(item, index)
    if completed then
      return
    end
    completed = true
    callback(item, index)
  end
  local ok, result = pcall(selector, items, {
    prompt = opts.prompt,
    kind = opts.kind,
    format_item = opts.format_item or function(item)
      return tostring(item)
    end,
  }, done)
  if not ok then
    if not completed then
      done(nil, {
        message = "Xcode picker failed: " .. tostring(result),
        code = "selection_failed",
        raw = result,
      })
    end
    return
  end
  if result ~= nil and matches_item(items, result) then
    done(result)
  end
end

return M
