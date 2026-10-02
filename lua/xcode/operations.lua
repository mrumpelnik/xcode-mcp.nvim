local state = require("xcode.state")

local M = {}

-- Operations are the shared lifecycle boundary for build, run, test, preview,
-- device, and DAP integrations. Domain modules own their details; this module
-- owns identity, context capture, and uncertain-completion semantics.
function M.begin(name, operation_context, details)
  return state.begin_operation(name, operation_context or state.context_snapshot(), details)
end

function M.current(name)
  return state.operation(name)
end

function M.build_guard()
  return state.build_guard()
end

function M.begin_build_guard(operation)
  return state.begin_build_guard(operation)
end

function M.confirm_build_completion(operation)
  return state.finish_build_guard(operation)
end

function M.mark_build_uncertain(operation, err, message)
  local error = err and (message and message(err) or err.message or tostring(err)) or nil
  return state.mark_build_guard_uncertain(operation, error)
end

function M.update(name, operation, details)
  return state.update_operation(name, operation, details)
end

function M.finish(name, operation, details)
  return state.finish_operation(name, operation, details)
end

function M.uncertain(name, operation, err, details, message)
  local values = vim.tbl_extend("force", {}, details or {}, {
    phase = "uncertain",
    uncertain = true,
  })
  if err then
    values.error = message and message(err) or err.message or tostring(err)
  end
  return M.finish(name, operation, values)
end

function M.reconcile(name, operation_id)
  return state.reconcile_operation(name, operation_id)
end

return M
