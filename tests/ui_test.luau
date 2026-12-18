-- Self-check for widget.luau and panel.luau, run headless on a fake host: the
-- compositor answers with Lua tables and the group file is a table too, so
-- the JSON codec is a deep copy. Run from the plugin root:
--   luau tests/ui_test.luau -a "$(cat lib/config.luau)" "$(cat widget.luau)" "$(cat panel.luau)"
-- The Luau CLI sandboxes each required module, so the sources come in as
-- arguments and are loaded in this file's environment instead.
local configSource, widgetSource, panelSource = ...
if panelSource == nil then
  error("pass lib/config.luau, widget.luau and panel.luau as arguments, see the header", 0)
end

local disk = nil -- what config.load reads
local files = {}
local answers = {} -- hyprctl query -> decoded answer
local pending = {} -- runAsync callbacks waiting for the compositor
local listeners = {} -- compositor event callbacks
local dispatched = {} -- system workspace ids sent by hypr.dispatch
local rendered = {} -- entry -> last rendered tree

-- A decoded value is a fresh table, as it would be from real JSON: the file
-- on disk and a component's copy of it are different tables.
local function copy(value)
  if type(value) ~= "table" then return value end
  local result = {}
  for key, item in pairs(value) do result[key] = copy(item) end
  return result
end

noctalia = {
  expandPath = function(path) return path end,
  readFile = function(path) return disk end,
  writeFile = function(path, text)
    files[path] = text
    return true
  end,
  renameFile = function(from, to)
    disk = files[from]
    files[from] = nil
    return true
  end,
  json = {
    decode = copy,
    encode = copy,
  },
  setUpdateInterval = function() end,
  getSetting = function() return {} end,
  togglePanel = function() end,
  appIconPath = function() return nil end,
  runAsync = function(args, callback)
    if callback ~= nil then table.insert(pending, { query = args[3], callback = callback }) end
    return true
  end,
  compositor = {
    subscribe = function(_, callback)
      table.insert(listeners, callback)
      return #listeners
    end,
    unsubscribe = function() end,
  },
}

local function node(kind)
  return function(props, children)
    return { kind = kind, props = props, children = children }
  end
end
-- Globals the entries read through the environment they run in.
ui = {}
for _, kind in ipairs({ "row", "column", "label", "button", "scroll", "box", "image", "glyph", "dragSource", "dropZone" }) do
  ui[kind] = node(kind)
end
barWidget = {
  isVertical = function() return false end,
  render = function(tree) rendered.widget = tree end,
}
panel = { render = function(tree) rendered.panel = tree end }

local config = assert(loadstring(configSource, "lib/config.luau"))()
local hypr = {
  dispatch = function(systemId) table.insert(dispatched, systemId) end,
}

-- Run an entry the way the host does; its globals (update, onOpen, ...) land
-- in the returned table.
local function host(source, name)
  local env = setmetatable({
    require = function(path)
      if path:match("hypr") then return hypr end
      return config
    end,
  }, { __index = getfenv() })
  local chunk = assert(loadstring(source, name))
  setfenv(chunk, env)
  chunk()
  return env
end

local function expect(condition, message)
  if not condition then error(message, 2) end
end

local function same(list, expected)
  if #list ~= #expected then return false end
  for index, value in ipairs(expected) do
    if list[index] ~= value then return false end
  end
  return true
end

-- Let the compositor answer everything that was asked for so far.
local function flush()
  while #pending > 0 do
    local job = table.remove(pending, 1)
    job.callback({ exitCode = 0, stdout = answers[job.query] })
  end
end

local function emit(event)
  for _, listener in ipairs(listeners) do listener(event) end
  flush()
end

-- Nodes of a rendered tree whose key starts with `prefix`, in render order.
local function keyed(tree, prefix)
  local found = {}
  local function walk(item)
    if type(item) ~= "table" then return end
    local props = item.props
    if type(props) == "table" and type(props.key) == "string" and props.key:match("^" .. prefix) then
      table.insert(found, item)
    end
    for _, child in ipairs(item.children or {}) do walk(child) end
  end
  walk(tree)
  return found
end

local function keys(tree, prefix)
  local list = {}
  for _, item in ipairs(keyed(tree, prefix)) do table.insert(list, item.props.key) end
  return list
end

-- Group I holds one window on workspace 1; 2 and 3 were emptied but are still
-- listed. Group IV holds one on 31, and the empty 32 is focused.
disk = {
  active = 31,
  groups = {
    { base = 1, workspaces = { 1, 2, 3 } },
    { base = 31, workspaces = { 1, 2, 3 } },
  },
}
answers.workspaces = {
  { id = 1, windows = 1, name = "1" },
  { id = 31, windows = 1, name = "31" },
  { id = 32, windows = 0, name = "32" },
}
answers.activeworkspace = { id = 32 }

local widget = host(widgetSource, "widget.luau")
flush()
expect(same(keys(rendered.widget, "ws%-"), { "ws-31", "ws-32" }), "bar shows the occupied and the focused slot only")
expect(same(disk.groups[1].workspaces, { 1 }), "emptied slots leave the group file")
expect(same(disk.groups[2].workspaces, { 1 }), "a focused but empty slot is not listed")

-- Scrolling past the last slot in use stays there; it used to reach 33.
widget.onScroll("y", 1)
expect(same(dispatched, { 32 }), "scroll does not reach an emptied slot")

-- The last window leaves 31: the pill goes, the focused empty one stays.
answers.workspaces[2].windows = 0
emit("closewindow")
expect(same(keys(rendered.widget, "ws%-"), { "ws-32" }), "closed window drops its slot")
expect(same(disk.groups[2].workspaces, {}), "a group without windows lists none")

-- A slot written into the file by hand is dropped again on the next tick.
disk.groups[1].workspaces = { 1, 2 }
widget.update()
expect(same(disk.groups[1].workspaces, { 1 }), "hand-added empty slot dropped")

-- Until the compositor has answered once, the lists are left alone.
disk = { active = 31, groups = { { base = 1, workspaces = { 1, 2 } } } }
local fresh = host(widgetSource, "widget.luau")
disk.active = 1
fresh.update()
expect(same(disk.groups[1].workspaces, { 1, 2 }), "no answer from the compositor, no change")

-- The picker: group I lists 1, 2, 3 and holds one window on 1; group II is
-- empty but still lists 1. The focus is on 21, outside both groups.
disk = {
  active = 1,
  groups = {
    { base = 1, workspaces = { 1, 2, 3 } },
    { base = 11, workspaces = { 1 } },
  },
}
answers.activeworkspace = { id = 21 }
answers.clients = {
  { class = "brave-browser", address = "0x1", workspace = { id = 1 }, at = { 0, 0 } },
}
local picker = host(panelSource, "panel.luau")
picker.onOpen()
flush()
expect(same(keys(rendered.panel, "slot%-1%-"), { "slot-1-1", "slot-1-2" }), "picker offers the used slot and one free slot")
expect(same(keys(rendered.panel, "slot%-11%-"), { "slot-11-1", "slot-11-2" }), "an empty group still offers workspace 1")

-- Clicking a group lands on its lowest workspace in use, or on 1 when empty.
keyed(rendered.panel, "index%-11")[1].props.onClick()
expect(same(dispatched, { 32, 11 }), "empty group lands on workspace 1")
expect(disk.active == 11, "clicked group becomes active")

answers.clients = {
  { class = "brave-browser", address = "0x1", workspace = { id = 1 }, at = { 0, 0 } },
  { class = "code", address = "0x2", workspace = { id = 12 }, at = { 0, 0 } },
}
emit("openwindow")
emit("workspace")
keyed(rendered.panel, "index%-11")[1].props.onClick()
expect(same(dispatched, { 32, 11, 12 }), "group lands on its lowest workspace in use")

print("widget and panel tests passed")
