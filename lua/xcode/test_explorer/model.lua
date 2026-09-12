local quickfix = require("xcode.ui.quickfix")
local test = require("xcode.testing.test")
local test_context = require("xcode.testing.context")
local workspace = require("xcode.project.workspace")

local M = {}

M.icons = {
  unchecked = "[ ]",
  checked = "[x]",
  partial = "[~]",
  disabled = "[-]",
  not_executed = "·",
  running = "…",
  passed = "✔",
  failed = "✖",
  skipped = "‐",
  error = "!",
}

local status_highlights = {
  not_executed = "Comment",
  running = "DiagnosticWarn",
  passed = "DiagnosticOk",
  failed = "DiagnosticError",
  skipped = "DiagnosticInfo",
  error = "DiagnosticError",
}

local kind_order = {
  target = 1,
  directory = 2,
  file = 3,
  class = 3,
  test = 4,
}

function M.item_key(item)
  return tostring(item.targetName or "") .. "\0" .. tostring(item.testIdentifier or "")
end

function M.result_key(target, identifier)
  return tostring(target or "") .. "\0" .. tostring(identifier or "")
end

M.normalize_status = test.normalize_status

local function split_path(path)
  if type(path) ~= "string" or path == "" then
    return {}
  end

  local absolute = path
  if path:sub(1, 1) ~= "/" then
    absolute = quickfix.absolute_path(path) or path
  end
  local relative = workspace.relative_path(absolute)
  if relative == path and path:sub(1, 1) == "/" then
    relative = vim.fn.fnamemodify(path, ":~:.")
  end
  return vim.split(vim.fs.normalize(relative), "/", { plain = true, trimempty = true })
end

local function split_identifier(identifier)
  if type(identifier) ~= "string" or identifier == "" then
    return {}
  end
  return vim.split(identifier, "/", { plain = true, trimempty = true })
end

local function group_id(parent, kind, name)
  return parent.id .. "\0" .. kind .. "\0" .. name
end

local function add_group(parent, kind, name)
  parent.children_by_key = parent.children_by_key or {}
  local key = kind .. "\0" .. name
  local existing = parent.children_by_key[key]
  if existing then
    return existing
  end

  local node = {
    id = group_id(parent, kind, name),
    kind = kind,
    name = name,
    parent = parent,
    children = {},
    children_by_key = {},
  }
  parent.children_by_key[key] = node
  table.insert(parent.children, node)
  return node
end

local function add_test(root, item, tests_by_key)
  local target_name = (item.targetName and item.targetName ~= "" and item.targetName) or "Tests"
  local parent = add_group(root, "target", target_name)
  local path_parts = split_path(item.filePath)

  if #path_parts > 0 then
    if path_parts[1] == target_name then
      table.remove(path_parts, 1)
    end

    local filename = table.remove(path_parts)
    for _, part in ipairs(path_parts) do
      parent = add_group(parent, "directory", part)
    end
    if filename and filename ~= "" then
      parent = add_group(parent, "file", filename)
    end
  else
    local identifier_parts = split_identifier(item.testIdentifier)
    if identifier_parts[1] == target_name then
      table.remove(identifier_parts, 1)
    end
    for index = 1, math.max(0, #identifier_parts - 1) do
      parent = add_group(parent, "class", identifier_parts[index])
    end
  end

  local key = M.item_key(item)
  local node = {
    id = key,
    kind = "test",
    name = item.name or item.testIdentifier,
    item = item,
    parent = parent,
    children = {},
  }
  table.insert(parent.children, node)
  tests_by_key[key] = node
end

local function sort_tree(node)
  table.sort(node.children, function(left, right)
    local left_order = kind_order[left.kind] or 99
    local right_order = kind_order[right.kind] or 99
    if left_order == right_order then
      return left.name:lower() < right.name:lower()
    end
    return left_order < right_order
  end)
  for _, child in ipairs(node.children) do
    sort_tree(child)
  end
end

function M.rebuild(view, items, result)
  items = items or {}
  local next_context = test_context.key(test_context.snapshot(result, { items = items }))
  if view.context_key and view.context_key ~= next_context then
    view.selected = {}
    view.statuses = {}
    view.collapsed = {}
  end

  view.context_key = next_context
  view.items = items
  view.result = result
  view.root = {
    id = "root",
    kind = "root",
    name = "",
    children = {},
    children_by_key = {},
  }
  view.tests_by_key = {}

  local active = {}
  for _, item in ipairs(items) do
    local key = M.item_key(item)
    active[key] = true
    if view.statuses[key] == nil then
      view.statuses[key] = M.normalize_status(item.status)
    end
    add_test(view.root, item, view.tests_by_key)
  end
  for key in pairs(view.selected) do
    if not active[key] then
      view.selected[key] = nil
    end
  end
  for key in pairs(view.statuses) do
    if not active[key] then
      view.statuses[key] = nil
    end
  end
  sort_tree(view.root)
end

function M.leaf_nodes(node, result)
  result = result or {}
  if node.kind == "test" then
    table.insert(result, node)
    return result
  end
  for _, child in ipairs(node.children) do
    M.leaf_nodes(child, result)
  end
  return result
end

function M.node_selection(node, view, aggregates)
  if node.kind == "test" then
    if node.item.isEnabled == false then
      return M.icons.disabled
    end
    return view.selected[node.id] and M.icons.checked or M.icons.unchecked
  end

  local aggregate = aggregates and aggregates[node.id]
  if aggregate then
    if aggregate.enabled == 0 then
      return "-"
    end
    if aggregate.selected == 0 then
      return M.icons.unchecked
    end
    if aggregate.selected == aggregate.enabled then
      return M.icons.checked
    end
    return M.icons.partial
  end

  local leaves = M.leaf_nodes(node)
  if #leaves == 0 then
    return "-"
  end

  local selected = 0
  local enabled = 0
  for _, leaf in ipairs(leaves) do
    if leaf.item.isEnabled ~= false then
      enabled = enabled + 1
      if view.selected[leaf.id] then
        selected = selected + 1
      end
    end
  end
  if enabled == 0 then
    return "-"
  end
  if selected == 0 then
    return M.icons.unchecked
  end
  if selected == enabled then
    return M.icons.checked
  end
  return M.icons.partial
end

local function status_from_counts(statuses)
  if statuses.running then
    return "running"
  end
  if statuses.failed then
    return "failed"
  end
  if statuses.error then
    return "error"
  end
  if statuses.passed and (statuses.not_executed or statuses.skipped) then
    return "skipped"
  end
  if statuses.passed then
    return "passed"
  end
  if statuses.skipped then
    return "skipped"
  end
  return "not_executed"
end

function M.node_status(node, view, aggregates)
  if node.kind == "test" then
    return view.statuses[node.id] or "not_executed"
  end

  local aggregate = aggregates and aggregates[node.id]
  if aggregate then
    return status_from_counts(aggregate.statuses)
  end

  local statuses = {}
  for _, leaf in ipairs(M.leaf_nodes(node)) do
    statuses[view.statuses[leaf.id] or "not_executed"] = true
  end
  return status_from_counts(statuses)
end

local function node_line(node, depth, view, aggregates)
  local has_children = #node.children > 0
  local fold = has_children and (view.collapsed[node.id] and "▸" or "▾") or " "
  local indent = string.rep("  ", depth)
  local selection = M.node_selection(node, view, aggregates)
  local status_name = M.node_status(node, view, aggregates)
  local status = M.icons[status_name] or M.icons.not_executed
  local line = indent .. fold .. " " .. selection .. " " .. status .. " " .. node.name
  local columns = {
    fold = #indent,
    selection = #indent + #fold + 1,
    status = #indent + #fold + 1 + #selection + 1,
    text = #indent + #fold + 1 + #selection + 1 + #status + 1,
  }
  return line, columns, status_name
end

function M.counts(view)
  local result = {
    total = #view.items,
    selected = 0,
    running = 0,
    passed = 0,
    failed = 0,
    skipped = 0,
    errors = 0,
  }
  for _, item in ipairs(view.items) do
    local key = M.item_key(item)
    if view.selected[key] then
      result.selected = result.selected + 1
    end
    local status = view.statuses[key] or "not_executed"
    if result[status] ~= nil then
      result[status] = result[status] + 1
    end
  end
  return result
end

local function aggregate_node(node, view, aggregates)
  if node.kind == "test" then
    local status = view.statuses[node.id] or "not_executed"
    local aggregate = {
      enabled = node.item.isEnabled ~= false and 1 or 0,
      selected = view.selected[node.id] and 1 or 0,
      statuses = { [status] = 1 },
    }
    aggregates[node.id] = aggregate
    return aggregate
  end

  local aggregate = { enabled = 0, selected = 0, statuses = {} }
  for _, child in ipairs(node.children) do
    local child_aggregate = aggregate_node(child, view, aggregates)
    aggregate.enabled = aggregate.enabled + child_aggregate.enabled
    aggregate.selected = aggregate.selected + child_aggregate.selected
    for status, count in pairs(child_aggregate.statuses) do
      aggregate.statuses[status] = (aggregate.statuses[status] or 0) + count
    end
  end
  aggregates[node.id] = aggregate
  return aggregate
end

local function render_node(node, depth, view, lines, line_nodes, highlights, aggregates)
  local line, columns, status = node_line(node, depth, view, aggregates)
  table.insert(lines, line)
  table.insert(line_nodes, node)
  local row = #lines - 1
  table.insert(highlights, { row, columns.fold, columns.fold + 1, "XcodeTestExplorerFold" })
  table.insert(highlights, {
    row,
    columns.status,
    columns.text - 1,
    status_highlights[status] or "Comment",
  })
  table.insert(highlights, {
    row,
    columns.text,
    -1,
    "XcodeTestExplorer" .. node.kind:sub(1, 1):upper() .. node.kind:sub(2),
  })

  if not view.collapsed[node.id] then
    for _, child in ipairs(node.children) do
      render_node(child, depth + 1, view, lines, line_nodes, highlights, aggregates)
    end
  end
end

local function render_header(view)
  local summary = M.counts(view)
  local context = test_context.snapshot(view.result, {
    items = view.items,
    selected = summary.selected,
  })
  local title = "Xcode Tests · " .. (context.scheme or "project")
  local plan = context.test_plan
  if not plan or plan == "" then
    plan = context.uses_test_plans == false and "scheme test settings" or "active test plan"
  end
  local details = {}
  if summary.passed > 0 then
    table.insert(details, summary.passed .. " passed")
  end
  if summary.failed > 0 then
    table.insert(details, summary.failed .. " failed")
  end
  if summary.running > 0 then
    table.insert(details, summary.running .. " running")
  end
  if summary.errors > 0 then
    table.insert(details, summary.errors .. " errors")
  end
  local counts_line =
    string.format("%d selected / %d enabled / %d listed", summary.selected, context.enabled, context.total)
  if #details > 0 then
    counts_line = counts_line .. " · " .. table.concat(details, ", ")
  end
  return {
    title,
    "Plan: " .. plan,
    counts_line,
    "",
  }
end

function M.render(view)
  local lines = render_header(view)
  local line_nodes = {}
  local highlights = {}
  local aggregates = {}
  if view.root then
    aggregate_node(view.root, view, aggregates)
  end
  for _, child in ipairs(view.root and view.root.children or {}) do
    render_node(child, 0, view, lines, line_nodes, highlights, aggregates)
  end
  if #line_nodes == 0 then
    table.insert(lines, "No tests found")
  end
  return lines, line_nodes, highlights
end

function M.selected_items(view)
  local result = {}
  for _, item in ipairs(view.items) do
    if item.isEnabled ~= false and view.selected[M.item_key(item)] then
      table.insert(result, {
        targetName = item.targetName,
        testIdentifier = item.testIdentifier,
      })
    end
  end
  return result
end

function M.find_test_key(view, target, identifier)
  local exact = M.result_key(target, identifier)
  if view.tests_by_key[exact] then
    return exact
  end
  for key, node in pairs(view.tests_by_key) do
    if node.item.testIdentifier == identifier then
      return key
    end
  end
  return nil
end

return M
