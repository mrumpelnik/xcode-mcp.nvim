local adapter = require("xcode.dap.adapter")
local destination = require("xcode.project.destination")
local state = require("xcode.state")
local workspace = require("xcode.project.workspace")

local M = {}

local function text_value(value)
  if type(value) == "string" or type(value) == "number" then
    return tostring(value)
  end
  if type(value) == "table" then
    return value.displayTitle or value.name or value.title or value.identifier or value.id
  end
  return nil
end

local function first_value(item, keys)
  if type(item) ~= "table" then
    return nil
  end
  for _, key in ipairs(keys) do
    local value = text_value(item[key])
    if value and value ~= "" then
      return value
    end
  end
  return nil
end

local function looks_like_udid(value)
  value = tostring(value or "")
  return #value >= 8 and value:match("^[%x%-]+$") ~= nil
end

local function lldb_quote(value)
  return "'" .. tostring(value):gsub("'", "'\\''") .. "'"
end

local function valid_device_selector(value)
  return type(value) == "string"
    and value ~= ""
    and #value <= 512
    and not value:find("[%z%c]")
    and value:sub(1, 1) ~= "-"
end

local function destination_info(item)
  local title = first_value(item, { "displayTitle", "name", "title", "identifier" })
  local platform = table
    .concat({
      first_value(item, { "platformIdentifier", "platform", "platformType", "platformName" }) or "",
      title or "",
    }, " ")
    :lower()
  local simulator = item.isSimulator == true or item.simulator == true or platform:find("simulator", 1, true)
  local device_id = first_value(item, {
    "udid",
    "deviceUDID",
    "deviceIdentifier",
    "serial",
  })
  if not device_id then
    local identifier = first_value(item, { "identifier", "id" })
    if looks_like_udid(identifier) then
      device_id = identifier
    end
  end

  local kind
  if simulator then
    kind = "simulator"
  elseif
    item.isSimulator == false
    or device_id ~= nil
    or platform:find("iphoneos", 1, true)
    or platform:find("ipados", 1, true)
    or platform:find("watchos", 1, true)
    or platform:find("tvos", 1, true)
    or platform:find("visionos", 1, true)
  then
    kind = "device"
  elseif
    platform:find("macos", 1, true)
    or platform:find("mac os", 1, true)
    or (title and title:lower():match("^my mac$"))
  then
    kind = "local"
  else
    kind = "unknown"
  end

  return {
    item = item,
    title = title or "selected destination",
    kind = kind,
    udid = device_id,
  }
end

local function selected_destination(items)
  local workspace = state.get().workspace or {}
  for _, item in ipairs(items or {}) do
    if item.active then
      return item
    end
  end
  if workspace.destination then
    for _, item in ipairs(items or {}) do
      if item.displayTitle == workspace.destination then
        return item
      end
    end
  end
  if #items == 1 then
    return items[1]
  end
  return nil
end

function M.active_destination(callback)
  destination.list(function(items, err)
    if err then
      callback(nil, err)
      return
    end

    local selected = selected_destination(items)
    if not selected then
      callback(nil, { message = "could not determine the active Xcode run destination" })
      return
    end
    callback(destination_info(selected), nil)
  end)
end

function M.process_identifier()
  local run_state = state.get().run or {}
  local process_id = run_state.process_identifier
  return tonumber(process_id) or process_id
end

function M.configuration(process_id, selected, options)
  options = options or {}
  if type(selected) ~= "table" or not selected.kind then
    return nil, "could not determine the selected Xcode run destination"
  end
  if selected.kind == "unknown" then
    return nil, "could not determine the selected Xcode run destination type"
  end
  local configuration = {
    type = adapter.name,
    request = "attach",
    cwd = workspace.root() or vim.fn.getcwd(),
    stopOnEntry = options.stop_on_entry == true,
  }

  if selected.kind == "device" then
    local pid = tonumber(process_id)
    if not pid or pid <= 0 or pid % 1 ~= 0 then
      return nil, "Xcode returned an invalid physical-device process identifier"
    end

    local device = selected.udid or selected.title
    if not device or device == "" then
      return nil, "Xcode did not identify the physical-device destination"
    end
    if not valid_device_selector(device) then
      return nil, "Xcode returned an unsafe physical-device selector"
    end

    configuration.name = "Attach to " .. selected.title .. " via lldb-dap"
    configuration.attachCommands = {
      -- Xcode 27's LLDB already knows how to reach Core Device destinations.
      "device select " .. lldb_quote(device),
      "device process attach -p " .. tostring(pid),
    }
    return configuration, nil
  end

  local pid = tonumber(process_id)
  if not pid or pid <= 0 or pid % 1 ~= 0 then
    return nil, "Xcode returned an invalid process identifier"
  end
  configuration.name = "Attach to Xcode process " .. tostring(process_id)
  configuration.pid = pid
  return configuration, nil
end

return M
