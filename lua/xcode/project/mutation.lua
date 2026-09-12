local M = {}
local queues = {}

local function start(queue, request)
  queue.active = true
  local completed = false
  local function done()
    if completed then
      return
    end
    completed = true
    local next_request = queue.pending
    queue.pending = nil
    if next_request then
      start(queue, next_request)
    else
      queue.active = false
    end
  end

  local ok, run_error = pcall(request.run, done)
  if not ok then
    done()
    if request.on_error then
      request.on_error(run_error)
    end
  end
end

function M.enqueue(name, run, on_cancel, on_error)
  local queue = queues[name]
  if not queue then
    queue = { active = false, pending = nil }
    queues[name] = queue
  end

  local request = {
    run = run,
    on_cancel = on_cancel,
    on_error = on_error,
  }
  if queue.active then
    local previous = queue.pending
    queue.pending = request
    if previous and previous.on_cancel then
      pcall(previous.on_cancel)
    end
    return
  end
  start(queue, request)
end

return M
