local M = {}

local function workspace_key(workspace)
  if type(workspace) ~= "table" then
    return nil
  end
  return tostring(workspace.id or "") .. "\0" .. tostring(workspace.path or "")
end

local function workspace_context_key(workspace)
  if type(workspace) ~= "table" then
    return nil
  end
  return table.concat({
    workspace_key(workspace) or "",
    tostring(workspace.scheme or ""),
    tostring(workspace.destination or ""),
  }, "\0")
end

local function key(value)
  if type(value) == "string" then
    return value
  end
  if type(value) ~= "table" then
    value = {}
  end
  return table.concat({
    tostring(value.workspace_id or value.workspaceIdentifier or value.id or ""),
    tostring(value.workspace_path or value.workspacePath or value.path or ""),
    tostring(value.scheme or value.schemeName or ""),
    tostring(value.destination or value.destinationName or ""),
    tostring(value.test_plan or value.testPlanName or ""),
    tostring(value.test_plan_path or value.testPlanPath or ""),
  }, "\0")
end

local function workspace_value(value)
  if type(value) == "table" then
    if value.key ~= nil then
      value = value.key
    else
      return workspace_context_key({
        id = value.workspace_id or value.workspaceIdentifier or value.id,
        path = value.workspace_path or value.workspacePath or value.path,
        scheme = value.scheme or value.schemeName,
        destination = value.destination or value.destinationName,
      })
    end
  end
  if type(value) ~= "string" then
    return nil
  end
  local parts = vim.split(value, "\0", { plain = true })
  if #parts < 4 then
    return value
  end
  return table.concat({ parts[1], parts[2], parts[3], parts[4] }, "\0")
end

function M.workspace_key(workspace)
  return workspace_key(workspace)
end

function M.workspace_context_key(workspace)
  return workspace_context_key(workspace)
end

function M.key(value)
  return key(value)
end

function M.workspace_value(value)
  return workspace_value(value)
end

function M.snapshot(workspace, test_plans, overrides)
  workspace = workspace or {}
  test_plans = test_plans or {}
  local active_plan = test_plans.active_item or {}
  local snapshot = {
    workspace_id = workspace.id,
    workspace_path = workspace.path,
    scheme = workspace.scheme,
    destination = workspace.destination,
    test_plan = workspace.test_plan or test_plans.active,
    test_plan_path = workspace.test_plan_path or active_plan.path,
  }
  if type(overrides) == "table" then
    snapshot = vim.tbl_extend("force", snapshot, overrides)
  end
  snapshot.key = key(snapshot)
  return snapshot
end

function M.with_result(snapshot, result)
  local metadata = vim.deepcopy(snapshot or {})
  metadata.result = result
  return metadata
end

function M.matches(value, workspace, test_plans)
  if type(value) == "table" then
    value = value.key or key(value)
  end
  return value == M.snapshot(workspace, test_plans).key or value == workspace_context_key(workspace)
end

function M.matches_workspace(value, workspace)
  local requested = workspace_value(value)
  local current = workspace_context_key(workspace)
  return requested ~= nil and current ~= nil and requested == current
end

return M
