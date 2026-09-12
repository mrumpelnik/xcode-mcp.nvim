local output = require("xcode.testing.test.output")
local results = require("xcode.testing.test.results")
local runner = require("xcode.testing.test.runner")

local M = {
  items = output.items,
  items_async = output.items_async,
  list = runner.list,
  all = runner.all,
  some = runner.some,
  at_cursor = runner.at_cursor,
  search = runner.search,
  filter = runner.filter,
  show_search = runner.show_search,
  complete = runner.complete,
  repeat_last = runner.repeat_last,
  artifacts = runner.artifacts,
  read_artifact = runner.read_artifact,
  open_artifact = runner.open_artifact,
  open_console_log = runner.open_console_log,
  failure_items = results.failure_items,
  summary = results.summary,
  result_items = results.result_items,
  normalize_status = results.normalize_status,
}

M.test_all = M.all
M.test = M.some
M.test_at_cursor = M.at_cursor

return M
