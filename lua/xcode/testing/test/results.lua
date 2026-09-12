local mcp = require("xcode.mcp")
local state = require("xcode.state")
local quickfix = require("xcode.ui.quickfix")
local util = require("xcode.util")
local artifacts = require("xcode.artifacts")

local M = {}

local function numeric(result, keys)
  if type(result) ~= "table" then
    return nil
  end
  for _, key in ipairs(keys) do
    if type(result[key]) == "number" then
      return result[key]
    end
  end
  return nil
end

local function first_numeric(sources, keys)
  for _, source in ipairs(sources) do
    local value = numeric(source, keys)
    if value ~= nil then
      return value
    end
  end
  return nil
end

local function normalize_status(value)
  local status = tostring(value or ""):lower():gsub("[%s_%-]", "")
  if status:find("running", 1, true) or status:find("progress", 1, true) then
    return "running"
  end
  if status:find("fail", 1, true) or status:find("error", 1, true) then
    return "failed"
  end
  if status:find("pass", 1, true) or status:find("success", 1, true) then
    return "passed"
  end
  if status:find("notrun", 1, true) or status:find("notexecut", 1, true) then
    return "not_run"
  end
  if status:find("skip", 1, true) then
    return "skipped"
  end
  return "not_executed"
end

local function item_status(item)
  return normalize_status(util.first(item, { "status", "outcome", "result", "state" }))
end

local function count_statuses(result)
  local nested = type(result) == "table" and (result.summary or result.testSummary) or nil
  local counts = type(result) == "table" and result.counts or nil
  local nested_counts = type(nested) == "table" and nested.counts or nil
  local sources = { result, counts, nested, nested_counts }
  local passed = first_numeric(sources, { "passedCount", "passCount", "testsPassed", "passed" })
  local failed = first_numeric(sources, { "failedCount", "failureCount", "testsFailed", "failed" })
  local skipped = first_numeric(sources, { "skippedCount", "skipCount", "testsSkipped", "skipped" })
  local not_run = first_numeric(sources, {
    "notRunCount",
    "notExecutedCount",
    "testsNotRun",
    "notRun",
    "notExecuted",
  })
  local source = type(result) == "table" and (result.testResults or result.results or result.tests) or nil
  local source_items = util.list(source)
  if #source_items == 0 and type(nested) == "table" then
    source = nested.testResults or nested.results or nested.tests
    source_items = util.list(source)
  end
  if #source_items > 0 and (passed == nil or failed == nil or skipped == nil or not_run == nil) then
    local computed = { passed = 0, failed = 0, skipped = 0, not_run = 0 }
    for _, item in ipairs(source_items) do
      if type(item) == "table" then
        local status = item_status(item)
        if computed[status] ~= nil then
          computed[status] = computed[status] + 1
        end
      end
    end
    passed = passed or computed.passed
    failed = failed or computed.failed
    skipped = skipped or computed.skipped
    not_run = not_run or computed.not_run
  end
  return passed, failed, skipped, not_run
end

local function summary(result, call_err)
  local passed, failed, skipped, not_run = count_statuses(result)
  if failed == nil then
    local success
    if type(result) == "table" then
      success = result.success
      if success == nil and type(result.summary) == "table" then
        success = result.summary.success
      end
    end
    failed = success == false and 1 or 0
  end
  if passed == nil then
    passed = 0
  end
  if skipped == nil then
    skipped = 0
  end
  if not_run == nil then
    not_run = 0
  end
  local result_artifacts = artifacts.collect(result)
  return {
    success = not call_err and failed == 0 and not_run == 0,
    passed = passed,
    failed = failed,
    skipped = skipped,
    not_run = not_run,
    full_summary_path = result_artifacts.full_summary_path,
    full_console_logs_path = result_artifacts.full_console_logs_path,
    xcresult_bundle_path = result_artifacts.xcresult_bundle_path,
    artifacts = result_artifacts,
    result = result,
    error = call_err and mcp.error_message(call_err) or nil,
  }
end

local function test_results(result)
  local results = util.list(result, { "results", "testResults", "tests" })
  if #results == 0 and type(result) == "table" then
    results = util.list(result.summary, { "results", "testResults", "tests" })
  end
  if #results == 0 and type(result) == "table" then
    results = util.list(result.testSummary, { "results", "testResults", "tests" })
  end
  return results
end

local function test_identifier(item)
  return util.first(item, { "testIdentifier", "identifier", "id", "testID" })
end

local function cached_test(identifier)
  local last_tests = state.get().last_tests
  for _, item in ipairs(last_tests and last_tests.items or {}) do
    if item.testIdentifier == identifier then
      return item.source or item
    end
  end
  return nil
end

local function failed_test(item)
  if item_status(item) == "failed" then
    return true
  end
  local messages = item.errorMessages or item.errors
  return type(messages) == "table" and #messages > 0
end

local function test_messages(item)
  local messages = item.errorMessages or item.errors
  if type(messages) == "string" then
    return { messages }
  end
  if type(messages) ~= "table" then
    return {}
  end
  local result = {}
  for _, message in ipairs(messages) do
    if message ~= nil and tostring(message) ~= "" then
      table.insert(result, tostring(message))
    end
  end
  return result
end

local function message_location(message)
  if type(message) ~= "string" then
    return nil
  end
  local path, line, column = message:match("([%w%._%-%/]+%.[%w]+):(%d+):(%d+)")
  if not path then
    path, line = message:match("([%w%._%-%/]+%.[%w]+):(%d+)")
  end
  if not path or not line then
    return nil
  end
  return {
    path = path,
    line = tonumber(line),
    column = column and tonumber(column) or nil,
  }
end

local function clean_message(message, location, identifier)
  local cleaned = tostring(message)
  if location then
    local marker = location.path .. ":" .. tostring(location.line)
    if location.column then
      marker = marker .. ":" .. tostring(location.column)
    end
    local _, finish = cleaned:find(marker, 1, true)
    if finish then
      cleaned = cleaned:sub(finish + 1):gsub("^%s+", "")
    end
  end
  if identifier and vim.startswith(cleaned, identifier) then
    cleaned = cleaned:sub(#identifier + 1):gsub("^:%s*", "")
  end
  return cleaned
end

local function format_expectation(message)
  local prefix, details = message:match("^(.-Expectation failed:)%s*(.*)$")
  if not prefix or details == "" then
    return { headline = message, details = {} }
  end

  local markers = {}
  local search = 1
  while true do
    local start, finish, key = details:find("([%w%._]+)%s+→%s+", search)
    if not start then
      break
    end
    table.insert(markers, { start = start, finish = finish, key = key })
    search = finish + 1
  end
  if #markers == 0 then
    return { headline = message, details = {} }
  end

  local expression = details:sub(1, markers[1].start - 1):gsub("%s+$", "")
  local expectation = prefix
  if expression ~= "" then
    expectation = expectation .. " " .. expression
  end

  local formatted_details = {}
  for index, marker in ipairs(markers) do
    local value_end = markers[index + 1] and (markers[index + 1].start - 1) or #details
    local value = details:sub(marker.finish + 1, value_end):gsub("^%s+", ""):gsub("%s+$", "")
    table.insert(formatted_details, marker.key .. " = " .. value)
  end
  return { headline = expectation, details = formatted_details }
end

local function failure_label(value, source, identifier)
  local target = value.targetName or value.target or (source and (source.targetName or source.target))
  local label = identifier or value.displayName or value.name or "failed test"
  if target and target ~= "" and identifier then
    return target .. " / " .. identifier
  end
  return label
end

local function failure_item(value, source, identifier, label, message)
  local location = message and message_location(message) or nil
  local text = label
  local formatted
  if message then
    formatted = format_expectation(clean_message(message, location, identifier))
    if formatted.headline ~= "" then
      text = text .. ": " .. formatted.headline
    end
  end

  local path = location and location.path
    or value.filePath
    or value.path
    or value.sourceFilePath
    or (source and (source.filePath or source.path or source.sourceFilePath))
  local line = location and location.line
    or value.lineNumber
    or value.line
    or (source and (source.lineNumber or source.line))
  local column = location and location.column
    or value.columnNumber
    or value.column
    or (source and (source.columnNumber or source.column))
  local item = { text = text, type = "E" }
  if formatted and #formatted.details > 0 then
    item.text = label
    item.user_data = {
      xcode_message = formatted.headline,
      xcode_virtual_lines = { formatted.headline, unpack(formatted.details) },
    }
  end
  if path and line then
    item.filename = quickfix.absolute_path(path)
    item.lnum = math.max(1, tonumber(line) or 1)
    item.col = math.max(1, tonumber(column) or 1)
  end
  return item
end

local function failure_items(result)
  local items = {}
  for _, value in ipairs(test_results(result)) do
    if type(value) == "table" and failed_test(value) then
      local identifier = test_identifier(value)
      local source = identifier and cached_test(identifier) or nil
      local label = failure_label(value, source, identifier)
      local messages = test_messages(value)
      if #messages == 0 then
        messages = { nil }
      end
      for _, message in ipairs(messages) do
        table.insert(items, failure_item(value, source, identifier, label, message))
      end
    end
  end
  return items
end

M.summary = summary
M.result_items = test_results
M.failure_items = failure_items
M.normalize_status = normalize_status

return M
