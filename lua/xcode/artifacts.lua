local util = require("xcode.util")
local config = require("xcode.config")
local workspace = require("xcode.project.workspace")

local M = {}
local MAX_READ_BYTES = 10 * 1024 * 1024
local MAX_RECORD_CACHE = 32
local record_cache = {}
local record_cache_order = {}

local fields = {
  full_log_path = { "fullLogPath", "full_log_path", "logPath", "buildLogPath" },
  full_summary_path = { "fullSummaryPath", "full_summary_path", "testSummaryPath" },
  full_console_logs_path = {
    "fullConsoleLogsPath",
    "full_console_logs_path",
    "fullConsoleLogPath",
    "testConsoleLogsPath",
  },
  xcresult_bundle_path = { "xcresultBundlePath", "xcresult_bundle_path", "resultBundlePath" },
  full_test_list_path = { "fullTestListPath", "full_test_list_path" },
  full_scheme_list_path = { "fullSchemeListPath", "full_scheme_list_path" },
  full_run_destination_list_path = {
    "fullRunDestinationListPath",
    "full_run_destination_list_path",
  },
  full_test_plan_list_path = { "fullTestPlanListPath", "full_test_plan_list_path" },
  full_target_list_path = { "fullTargetListPath", "full_target_list_path" },
  full_template_list_path = { "fullTemplateListPath", "full_template_list_path" },
}

local function first_path(value, keys)
  if type(value) ~= "table" then
    return nil
  end
  for _, key in ipairs(keys) do
    if type(value[key]) == "string" and value[key] ~= "" then
      return value[key]
    end
  end
  for _, key in ipairs({ "summary", "result", "data", "artifacts", "log" }) do
    local nested = first_path(value[key], keys)
    if nested then
      return nested
    end
  end
  return nil
end

function M.path(result, kind)
  local keys = fields[kind]
  if not keys then
    return nil
  end
  return first_path(result, keys)
end

local kind_patterns = {
  full_log_path = {
    fragments = { "log", "build", "run", "output" },
    extensions = { ".log", ".txt", ".xcactivitylog" },
  },
  full_summary_path = {
    fragments = { "summary", "test", "result" },
    extensions = { ".json", ".txt" },
  },
  full_console_logs_path = {
    fragments = { "console", "log", "test" },
    extensions = { ".log", ".txt", ".json" },
  },
  xcresult_bundle_path = {
    extensions = { ".xcresult" },
  },
  full_test_list_path = {
    fragments = { "test", "list" },
    extensions = { ".json", ".txt" },
  },
  full_scheme_list_path = {
    fragments = { "scheme", "list" },
    extensions = { ".json", ".txt" },
  },
  full_run_destination_list_path = {
    fragments = { "destination", "run", "list" },
    extensions = { ".json", ".txt" },
  },
  full_test_plan_list_path = {
    fragments = { "test", "plan", "list" },
    extensions = { ".json", ".txt" },
  },
  full_target_list_path = {
    fragments = { "target", "list" },
    extensions = { ".json", ".txt" },
  },
  full_template_list_path = {
    fragments = { "template", "list" },
    extensions = { ".json", ".txt" },
  },
  preview_image_path = {
    fragments = { "preview", "snapshot", "render" },
    extensions = { ".png", ".jpg", ".jpeg", ".heic", ".webp" },
  },
}

local action_artifact_tools = {
  full_log_path = { "BuildProject", "GetBuildLog", "RunProject" },
  full_summary_path = { "RunAllTests", "RunSomeTests" },
  full_console_logs_path = { "RunAllTests", "RunSomeTests" },
  xcresult_bundle_path = { "RunAllTests", "RunSomeTests" },
  full_test_list_path = { "GetTestList" },
  full_scheme_list_path = { "XcodeListSchemes" },
  full_run_destination_list_path = { "XcodeListRunDestinations" },
  full_test_plan_list_path = { "XcodeListTestPlans" },
  full_target_list_path = { "XcodeListTargets" },
  full_template_list_path = { "XcodeListTemplates" },
  preview_image_path = { "RenderPreview" },
}

local function extension_matches(name, extensions)
  if not extensions or #extensions == 0 then
    return true
  end
  for _, extension in ipairs(extensions) do
    if name:sub(-#extension) == extension then
      return true
    end
  end
  return false
end

local function matches_kind(path, kind, opaque_name)
  local name = vim.fs.basename(path):lower()
  local pattern = kind and kind_patterns[kind]
  if pattern then
    if not extension_matches(name, pattern.extensions) then
      return false
    end
    if opaque_name or not pattern.fragments then
      return true
    end
    for _, fragment in ipairs(pattern.fragments) do
      if name:find(fragment, 1, true) then
        return true
      end
    end
    return false
  end

  -- Direct artifact reads do not carry a result kind. Keep this fallback
  -- deliberately narrow so names such as .git/config are not accepted.
  if name:sub(-#".xcresult") == ".xcresult" then
    return true
  end
  local known_extension = name:match("%.[%w]+$")
  if not known_extension then
    return false
  end
  if
    known_extension ~= ".log"
    and known_extension ~= ".txt"
    and known_extension ~= ".json"
    and known_extension ~= ".xcactivitylog"
  then
    return false
  end
  for _, fragment in ipairs({
    "artifact",
    "build",
    "run",
    "log",
    "console",
    "summary",
    "result",
    "test",
    "list",
    "scheme",
    "destination",
    "target",
    "plan",
  }) do
    if name:find(fragment, 1, true) then
      return true
    end
  end
  return false
end

local function action_artifact_root()
  local temporary_root = vim.env and vim.env.TMPDIR or nil
  if not temporary_root or temporary_root == "" then
    return nil
  end
  return vim.fs.joinpath(temporary_root, "ActionArtifacts")
end

local function action_artifact_parts(path, root)
  if not util.path_is_within(path, root) or path == root then
    return nil, nil, nil
  end
  local relative = path:sub(#root + 2)
  return relative:match("^([^/]+)/([^/]+)/([^/]+)$")
end

local function contains(values, expected)
  for _, value in ipairs(values or {}) do
    if value == expected then
      return true
    end
  end
  return false
end

local function matches_action_artifact(path, kind, root)
  local _, tool, name = action_artifact_parts(path, root)
  if not tool or not name then
    return false
  end

  local expected_tools = action_artifact_tools[kind]
  if expected_tools and not contains(expected_tools, tool) then
    return false
  end

  -- Xcode intentionally uses opaque UUID names for most ActionArtifacts. The
  -- tool directory is the provenance signal; do not guess from the basename.
  if kind == "preview_image_path" then
    return extension_matches(name:lower(), kind_patterns.preview_image_path.extensions)
  end
  if kind == "xcresult_bundle_path" then
    return name:sub(-#".xcresult") == ".xcresult"
  end
  return true
end

local function add_root(roots, root, seen)
  if type(root) ~= "string" or root == "" then
    return
  end
  root = util.normalize_path(root)
  if root and not seen[root] then
    seen[root] = true
    table.insert(roots, root)
  end
end

local function artifact_roots(workspace_root)
  local roots = {}
  local seen = {}
  local xcode_root = vim.fn.expand("~/Library/Developer/Xcode")
  add_root(roots, xcode_root .. "/DerivedData", seen)
  add_root(roots, xcode_root .. "/Archives", seen)
  -- A project may keep an output directory beside its workspace. These are
  -- output roots, not permission to read the whole project tree.
  if workspace_root then
    for _, name in ipairs({ "DerivedData", "Build", "build", ".build" }) do
      add_root(roots, workspace_root .. "/" .. name, seen)
    end
  end

  local options = config.get().artifacts or {}
  for _, root in ipairs(options.roots or {}) do
    add_root(roots, root, seen)
  end
  return roots
end

function M.safe_path(path, kind)
  local workspace_root = workspace.root()
  local normalized, canonical = util.validated_path(path, workspace_root or vim.fn.getcwd())
  if not normalized or not canonical then
    return nil
  end

  local action_root = action_artifact_root()
  local canonical_action_root = action_root and util.canonical_path(action_root) or nil
  if canonical_action_root and matches_action_artifact(canonical, kind, canonical_action_root) then
    return normalized
  end

  for _, root in ipairs(artifact_roots(workspace_root)) do
    local canonical_root = util.canonical_path(root)
    if canonical_root and util.path_is_within(canonical, canonical_root) and matches_kind(canonical, kind) then
      return normalized
    end
  end

  -- Xcode can return a result/log directly beside the selected workspace.
  -- Only accept a recognized artifact name at that one level.
  local canonical_workspace_root = util.canonical_path(workspace_root)
  if
    canonical_workspace_root
    and vim.fs.dirname(canonical) == canonical_workspace_root
    and matches_kind(canonical, kind)
  then
    return normalized
  end
  return nil
end

function M.collect(result)
  local artifacts = {}
  for kind in pairs(fields) do
    local raw = M.path(result, kind)
    if raw then
      artifacts[kind .. "_raw"] = raw
      local safe = M.safe_path(raw, kind)
      if safe then
        artifacts[kind] = safe
      else
        artifacts[kind .. "_error"] = "Xcode returned an artifact path outside an allowed output directory"
      end
    end
  end
  return artifacts
end

local function prepare_file(path, max_bytes, kind)
  local safe = M.safe_path(path, kind)
  local uv = vim.uv or vim.loop
  local stat = safe and uv and uv.fs_stat(safe) or nil
  local readable = safe and vim.fn.filereadable(safe) == 1
  if not readable or (stat and stat.type ~= "file") then
    return nil, nil, { message = "artifact is not a readable local file: " .. tostring(path), path = path }
  end
  if not stat then
    stat = { type = "file", size = vim.fn.getfsize(safe) }
  end
  if max_bytes and stat.size and stat.size > max_bytes then
    return nil,
      nil,
      {
        message = "artifact is too large to read safely",
        path = safe,
        size = stat.size,
        limit = max_bytes,
      }
  end
  return safe, stat, nil
end

local function read_file(safe, path)
  local ok, lines = pcall(vim.fn.readfile, safe)
  if not ok then
    return nil, { message = "could not read artifact: " .. tostring(lines), path = path or safe }
  end
  return lines, nil
end

function M.read(path, opts)
  opts = opts or {}
  local safe, _, prepare_error = prepare_file(path, opts.max_bytes or MAX_READ_BYTES, opts.kind)
  if prepare_error then
    return nil, prepare_error
  end
  return read_file(safe, safe)
end

function M.read_async(path, opts, callback)
  opts = opts or {}
  callback = callback or function() end
  local safe, stat, prepare_error = prepare_file(path, opts.max_bytes or MAX_READ_BYTES, opts.kind)
  if prepare_error then
    vim.schedule(function()
      callback(nil, prepare_error)
    end)
    return
  end

  local uv = vim.uv or vim.loop
  if not uv or type(uv.fs_open) ~= "function" or type(uv.fs_read) ~= "function" or type(uv.fs_close) ~= "function" then
    vim.schedule(function()
      local lines, err = read_file(safe, safe)
      callback(lines, err)
    end)
    return
  end

  local finished = false
  local function finish(lines, err)
    if finished then
      return
    end
    finished = true
    vim.schedule(function()
      callback(lines, err)
    end)
  end

  local ok, open_result = pcall(uv.fs_open, safe, "r", 438, function(open_error, fd)
    if open_error or not fd then
      finish(
        nil,
        { message = "could not open artifact: " .. tostring(open_error or "unknown file error"), path = safe }
      )
      return
    end

    local chunks = {}
    local offset = 0
    local closed = false
    local function close_file(err)
      if closed then
        return
      end
      closed = true
      local close_ok = pcall(uv.fs_close, fd, function(close_error)
        if err then
          finish(nil, err)
        elseif close_error then
          finish(nil, { message = "could not close artifact: " .. tostring(close_error), path = safe })
        else
          local text = table.concat(chunks)
          local lines = text == "" and {} or vim.split(text, "\n", { plain = true })
          if #lines > 0 and lines[#lines] == "" then
            table.remove(lines)
          end
          finish(lines, nil)
        end
      end)
      if not close_ok then
        finish(nil, err or { message = "could not close artifact", path = safe })
      end
    end

    local function read_chunk()
      local read_ok, read_result = pcall(uv.fs_read, fd, 64 * 1024, offset, function(read_error, data)
        if read_error then
          close_file({ message = "could not read artifact: " .. tostring(read_error), path = safe })
          return
        end
        data = data or ""
        if data ~= "" then
          table.insert(chunks, data)
          offset = offset + #data
        end
        if data == "" or (stat.size and offset >= stat.size) then
          close_file(nil)
          return
        end
        read_chunk()
      end)
      if not read_ok then
        close_file({ message = "could not read artifact: " .. tostring(read_result), path = safe })
      end
    end

    read_chunk()
  end)
  if not ok then
    finish(nil, { message = "could not open artifact: " .. tostring(open_result), path = safe })
  end
end

local function output_value(value)
  value = vim.trim(value or "")
  if #value >= 2 then
    local first = value:sub(1, 1)
    local last = value:sub(-1)
    if (first == '"' and last == '"') or (first == "'" and last == "'") then
      value = value:sub(2, -2)
    end
  end
  if value == "true" then
    return true
  end
  if value == "false" then
    return false
  end
  return value
end

local function parse_records(lines, fields, start_fields, options)
  options = options or {}
  local records = {}
  local current = {}
  local function finish()
    if next(current) ~= nil and (not options.record or options.record(current)) then
      table.insert(records, current)
    end
    current = {}
  end

  for _, line in ipairs(lines) do
    local key, value = line:match("^%s*([%w_]+)%s*[:=]%s*(.-)%s*$")
    if not key then
      key, value = line:match("^%s*([%w_]+)%s+(.-)%s*$")
    end
    key = key and key:upper() or nil
    local field = key and fields and fields[key] or nil
    if field then
      if start_fields and start_fields[key] and next(current) ~= nil then
        finish()
      end
      local parsed = output_value(value)
      if type(options.value) == "function" then
        parsed = options.value(parsed, field, key)
      end
      if options.append_fields and options.append_fields[field] then
        current[field] = current[field] or {}
        table.insert(current[field], parsed)
      else
        current[field] = parsed
      end
    end
  end
  finish()
  return records
end

local function record_cache_key(path, stat)
  local mtime = stat and stat.mtime or {}
  return table.concat({
    path,
    tostring(stat and stat.size or ""),
    tostring(type(mtime) == "table" and mtime.sec or mtime),
    tostring(type(mtime) == "table" and mtime.nsec or ""),
  }, "\0")
end

local function cache_records(key, records)
  if record_cache[key] == nil then
    table.insert(record_cache_order, key)
  end
  record_cache[key] = vim.deepcopy(records)
  while #record_cache_order > MAX_RECORD_CACHE do
    local oldest = table.remove(record_cache_order, 1)
    record_cache[oldest] = nil
  end
end

local function decode_records(lines, path, opts)
  if #lines == 0 then
    return {}, nil
  end

  local text = table.concat(lines, "\n")
  local decoded_ok, decoded = pcall(vim.json.decode, text)
  if decoded_ok and type(decoded) == "table" then
    return decoded, nil
  end

  local records = parse_records(lines, opts.fields, opts.start_fields, opts)
  if #records == 0 then
    return nil, { message = "could not parse Xcode artifact: " .. tostring(path), path = path }
  end
  return records, nil
end

function M.read_records(path, opts)
  opts = opts or {}
  local safe, stat, prepare_error = prepare_file(path, opts.max_bytes or MAX_READ_BYTES, opts.kind)
  if prepare_error then
    return nil, prepare_error
  end
  local key = record_cache_key(safe, stat)
  if record_cache[key] ~= nil then
    return vim.deepcopy(record_cache[key]), nil
  end
  local lines, read_error = read_file(safe, safe)
  if read_error then
    return nil, read_error
  end
  local decoded, decode_error = decode_records(lines, safe, opts)
  if not decode_error then
    cache_records(key, decoded)
  end
  return decoded, decode_error
end

function M.read_records_async(path, opts, callback)
  opts = opts or {}
  callback = callback or function() end
  local safe, stat, prepare_error = prepare_file(path, opts.max_bytes or MAX_READ_BYTES, opts.kind)
  if prepare_error then
    vim.schedule(function()
      callback(nil, prepare_error)
    end)
    return
  end
  local key = record_cache_key(safe, stat)
  if record_cache[key] ~= nil then
    vim.schedule(function()
      callback(vim.deepcopy(record_cache[key]), nil)
    end)
    return
  end
  M.read_async(safe, opts, function(lines, read_error)
    if read_error then
      callback(nil, read_error)
      return
    end
    local decoded, decode_error = decode_records(lines, safe, opts)
    if not decode_error then
      cache_records(key, decoded)
    end
    callback(decoded, decode_error)
  end)
end

function M.list_entries(result, kind, keys, opts)
  local path = M.path(result, kind)
  if not path then
    return {}, nil
  end
  local decoded, err = M.read_records(path, vim.tbl_extend("force", opts or {}, { kind = kind }))
  if err then
    return nil, err
  end
  return util.list(decoded, keys), nil
end

function M.list_entries_async(result, kind, keys, opts, callback)
  callback = callback or function() end
  local path = M.path(result, kind)
  if not path then
    vim.schedule(function()
      callback({}, nil)
    end)
    return
  end
  M.read_records_async(path, vim.tbl_extend("force", opts or {}, { kind = kind }), function(decoded, err)
    if err then
      callback(nil, err)
      return
    end
    callback(util.list(decoded, keys), nil)
  end)
end

function M.open(path, kind)
  local safe = M.safe_path(path, kind)
  if not safe then
    return false, "artifact path is outside an allowed Xcode output directory"
  end
  local uv = vim.uv or vim.loop
  local stat = uv and uv.fs_stat(safe) or nil
  if not stat then
    return false, "artifact does not exist: " .. safe
  end
  if stat.type == "directory" then
    if kind ~= "xcresult_bundle_path" then
      return false, "artifact is not a readable file: " .. safe
    end
    if vim.fn.executable("open") ~= 1 then
      return false, "the macOS open command is not available"
    end
    local job = vim.fn.jobstart({ "open", safe }, { detach = true })
    if job <= 0 then
      return false, "could not open artifact: " .. safe
    end
    return true, nil
  end
  if stat.type ~= "file" then
    return false, "artifact is not a readable file: " .. safe
  end
  local ok, err = pcall(vim.cmd, "edit " .. vim.fn.fnameescape(safe))
  if not ok then
    return false, tostring(err)
  end
  return true, nil
end

function M.open_from_result(result, kind)
  return M.open(M.path(result, kind), kind)
end

M.fields = fields
M.parse_records = parse_records

return M
