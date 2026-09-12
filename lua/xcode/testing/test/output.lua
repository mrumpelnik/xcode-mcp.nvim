local workspace = require("xcode.project.workspace")
local util = require("xcode.util")
local artifacts = require("xcode.artifacts")

local M = {}
local MAX_OUTPUT_BYTES = 10 * 1024 * 1024

local function list_source(result)
  return util.list(result, { "tests", "testList", "items", "results" })
end

local output_fields = {
  TEST_TARGET = "targetName",
  TEST_TARGET_NAME = "targetName",
  TARGET_NAME = "targetName",
  TEST_IDENTIFIER = "testIdentifier",
  TEST_ID = "testIdentifier",
  TEST_NAME = "name",
  TEST_DISPLAY_NAME = "name",
  TEST_FILE_PATH = "filePath",
  TEST_SOURCE_FILE_PATH = "filePath",
  TEST_LINE = "lineNumber",
  TEST_LINE_NUMBER = "lineNumber",
  TEST_SOURCE_LINE_NUMBER = "lineNumber",
  TEST_COLUMN = "columnNumber",
  TEST_COLUMN_NUMBER = "columnNumber",
  TEST_SOURCE_COLUMN_NUMBER = "columnNumber",
  TEST_ENABLED = "isEnabled",
  TEST_IS_ENABLED = "isEnabled",
  TEST_STATUS = "status",
  TEST_STATE = "status",
  TEST_RESULT = "status",
  TEST_OUTCOME = "status",
  TEST_ERROR = "errorMessages",
  TEST_ERROR_MESSAGE = "errorMessages",
  TEST_FAILURE = "errorMessages",
  TEST_FAILURE_MESSAGE = "errorMessages",
}

local function output_value(value, field)
  if field == "lineNumber" or field == "columnNumber" then
    return tonumber(value) or value
  end
  if field == "isEnabled" then
    value = tostring(value):lower()
    return not (value == "false" or value == "no" or value == "0")
  end
  return value
end

local function parse_output_records(lines)
  return artifacts.parse_records(lines, output_fields, {
    TEST_TARGET = true,
    TEST_TARGET_NAME = true,
    TARGET_NAME = true,
  }, {
    value = function(value, field)
      return output_value(value, field)
    end,
    append_fields = { errorMessages = true },
    record = function(record)
      return record.testIdentifier ~= nil or record.identifier ~= nil
    end,
  })
end

local function labeled_error(err, path, label)
  local result = vim.deepcopy(err or {})
  result.path = result.path or path
  if result.limit then
    result.message = label .. " is too large to read safely"
  elseif result.message and result.message:find("not a readable local file", 1, true) then
    result.message = label .. " is not readable: " .. tostring(path)
  elseif result.message and result.message:find("could not read artifact", 1, true) then
    result.message = "could not read " .. label .. ": " .. result.message:gsub("^could not read artifact:%s*", "")
  end
  return result
end

local function decode_output(lines, path, label, kind)
  if #lines == 0 then
    return {}, nil
  end
  local text = table.concat(lines, "\n")
  local decoded, decoded_ok = nil, false
  decoded_ok, decoded = pcall(vim.json.decode, text)
  if decoded_ok and type(decoded) == "table" then
    return decoded, nil
  end

  local records = parse_output_records(lines)
  if #records == 0 then
    if kind == "full_summary_path" then
      return { __xcode_raw_text = text }, nil
    end
    return nil, { message = "could not parse " .. label .. ": " .. path, path = path }
  end
  return records, nil
end

local function read_output(path, label, kind)
  local lines, err = artifacts.read(path, { kind = kind, max_bytes = MAX_OUTPUT_BYTES })
  if err then
    return nil, labeled_error(err, path, label)
  end
  return decode_output(lines, path, label, kind)
end

local function read_output_async(path, label, callback, kind)
  artifacts.read_async(path, { kind = kind, max_bytes = MAX_OUTPUT_BYTES }, function(lines, err)
    if err then
      callback(nil, labeled_error(err, path, label))
      return
    end
    local value, decode_error = decode_output(lines, path, label, kind)
    callback(value, decode_error)
  end)
end

local function decoded_entries(decoded, keys)
  if vim.islist(decoded) then
    return decoded
  end
  local entries = util.list(decoded, keys)
  if #entries == 0 and type(decoded) == "table" and type(decoded.summary) == "table" then
    entries = util.list(decoded.summary, keys)
  end
  if #entries == 0 and type(decoded) == "table" and type(decoded.testSummary) == "table" then
    entries = util.list(decoded.testSummary, keys)
  end
  if #entries == 0 and type(decoded) == "table" and type(decoded.testIdentifier) == "string" then
    entries = { decoded }
  end
  return entries
end

local function output_entries(result, path_key, label, keys)
  local kind = path_key:gsub("([A-Z])", function(letter)
    return "_" .. letter:lower()
  end)
  local path = artifacts.path(result, kind) or (type(result) == "table" and result[path_key])
  if type(path) ~= "string" or path == "" then
    return nil, nil, nil
  end
  local decoded, err = read_output(path, label, kind)
  if err then
    return nil, nil, err
  end
  return decoded, decoded_entries(decoded, keys), nil
end

local function merge_decoded_summary(result, decoded, entries)
  local merged = vim.deepcopy(result or {})
  if vim.islist(decoded) then
    merged.results = entries
    merged.counts = nil
  else
    local copied_results = false
    for _, key in ipairs({ "results", "testResults", "tests", "items", "counts", "summary" }) do
      if decoded[key] ~= nil then
        merged[key] = vim.deepcopy(decoded[key])
        if key == "results" or key == "testResults" or key == "tests" or key == "items" then
          copied_results = true
        end
      end
    end
    if not copied_results then
      merged.results = entries
      merged.counts = nil
    elseif decoded.counts == nil then
      merged.counts = nil
    end
  end
  return merged, nil
end

local function merge_test_summary_async(result, callback)
  local path = artifacts.path(result, "full_summary_path")
  if not path then
    callback(result, nil)
    return
  end
  read_output_async(path, "full Xcode test summary", function(decoded, err)
    if err then
      local merged = vim.deepcopy(result or {})
      merged.full_summary_error = err.message or tostring(err)
      callback(merged, err)
      return
    end
    if type(decoded) == "table" and decoded.__xcode_raw_text then
      local merged = vim.deepcopy(result or {})
      merged.full_summary_text = decoded.__xcode_raw_text
      callback(merged, nil)
      return
    end
    callback(
      merge_decoded_summary(result, decoded, decoded_entries(decoded, { "results", "testResults", "tests", "items" }))
    )
  end, "full_summary_path")
end

local function add_item(items, value, target_name)
  if type(value) ~= "table" then
    return
  end
  local nested_target = value.targetName
    or value.target
    or value.target_name
    or (type(value.test) == "table" and (value.test.targetName or value.test.target))
    or target_name
  if type(value.tests) == "table" and not value.testIdentifier and not value.identifier then
    for _, nested in ipairs(util.list(value, { "tests" })) do
      add_item(items, nested, nested_target)
    end
    return
  end

  local nested = type(value.test) == "table" and value.test or nil
  local identifier = value.testIdentifier
    or value.identifier
    or value.id
    or value.testID
    or (nested and (nested.testIdentifier or nested.identifier or nested.id))
  if not identifier then
    return
  end

  local source = nested or value
  local name = value.displayName or value.name or value.testName or source.displayName or source.name or source.testName
  if not name then
    name = identifier:match("([^/]+)$") or identifier
  end

  local is_enabled = value.isEnabled
  if is_enabled == nil then
    is_enabled = value.enabled
  end
  if is_enabled == nil then
    is_enabled = source.isEnabled
  end
  if is_enabled == nil then
    is_enabled = source.enabled
  end
  if is_enabled == nil then
    is_enabled = true
  end

  table.insert(items, {
    targetName = nested_target,
    testIdentifier = identifier,
    name = name,
    status = value.status or source.status,
    filePath = value.filePath or value.path or value.sourceFilePath or source.filePath or source.path,
    lineNumber = value.lineNumber or value.line or source.lineNumber or source.line,
    columnNumber = value.columnNumber or value.column or source.columnNumber or source.column,
    isEnabled = is_enabled,
    tags = value.tags or source.tags,
    source = value,
  })
end

local function unique_items(items)
  local unique = {}
  local indexes = {}
  for _, item in ipairs(items) do
    local key = tostring(item.targetName or "") .. "\0" .. item.testIdentifier
    if indexes[key] then
      unique[indexes[key]] = vim.tbl_extend("force", unique[indexes[key]], item)
    else
      table.insert(unique, item)
      indexes[key] = #unique
    end
  end
  table.sort(unique, function(left, right)
    if left.targetName == right.targetName then
      return left.testIdentifier < right.testIdentifier
    end
    return tostring(left.targetName) < tostring(right.targetName)
  end)
  return unique
end

local function inline_items(result)
  local items = {}
  for _, value in ipairs(list_source(result)) do
    add_item(items, value)
  end
  return items
end

function M.items(result)
  local items = inline_items(result)
  local _, full_values, full_err =
    output_entries(result, "fullTestListPath", "full Xcode test list", { "tests", "testList", "items", "results" })
  if full_err then
    -- Xcode always includes an inline portion of the list. A file-backed
    -- expansion is best-effort, so keep the usable inline entries when the
    -- artifact is unavailable or not yet readable.
    if #items > 0 then
      return unique_items(items), nil
    end
    return nil, full_err
  end
  for _, value in ipairs(full_values or {}) do
    add_item(items, value)
  end
  return unique_items(items)
end

function M.items_async(result, callback)
  local items = inline_items(result)
  local path = artifacts.path(result, "full_test_list_path")
  if not path then
    vim.schedule(function()
      callback(unique_items(items), nil)
    end)
    return
  end
  read_output_async(path, "full Xcode test list", function(decoded, err)
    if err then
      -- Do not make the explorer unusable just because the optional full list
      -- artifact cannot be read. The inline response is still valid.
      if #items > 0 then
        callback(unique_items(items), nil)
      else
        callback(nil, err)
      end
      return
    end
    for _, value in ipairs(decoded_entries(decoded, { "tests", "testList", "items", "results" })) do
      add_item(items, value)
    end
    callback(unique_items(items), nil)
  end, "full_test_list_path")
end

M.merge_summary_async = merge_test_summary_async

return M
