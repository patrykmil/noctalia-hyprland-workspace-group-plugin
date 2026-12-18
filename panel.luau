--!nonstrict
-- Group picker: one row per group (roman numeral + icons of its open
-- programs). Hovering the numeral turns it into a delete button.
local config = require("./lib/config.luau")
local hypr = require("./lib/hypr.luau")

local cfg = config.load()
local activeSystem = nil
local hovered = nil -- group base under the pointer
local programs = {} -- group base -> sorted list of { address, class, workspace }
local iconCache = {} -- app class -> icon path, or false when none
local render

local ROW = 44
-- Wide enough for the longest numeral in practice (VIII); every row uses it.
local INDEX_WIDTH = 56
local MAX_ICONS = 8

local dispatch = hypr.dispatch

local function focusWindow(address)
  -- Put the cursor back after the focus: switching workspace warps it to the
  -- workspace center otherwise (cursor:no_warps defaults to false).
  noctalia.runAsync({
    "hyprctl",
    "eval",
    "local pos = hl.get_cursor_pos() "
      .. "hl.dispatch(hl.dsp.focus({ window = 'address:" .. address .. "' })) "
      .. "hl.dispatch(hl.dsp.cursor.move({ x = pos.x, y = pos.y }))",
  })
end

local function iconFor(class)
  if iconCache[class] == nil then
    iconCache[class] = noctalia.appIconPath(class, 18) or false
  end
  return iconCache[class] or nil
end

-- Windows of every group, by buffer: hyprctl clients carries each window's
-- workspace id, which maps back into exactly one group. One entry per window,
-- sorted by workspace and then by where it sits on screen.
local byAddress = {}

-- Read every window once, sorted by workspace and then on-screen position.
local function queryClients(done)
  local started = noctalia.runAsync({ "hyprctl", "-j", "clients" }, function(result)
    if result.exitCode ~= 0 then return done(nil) end
    local ok, clients = pcall(noctalia.json.decode, result.stdout)
    if not ok or type(clients) ~= "table" then return done(nil) end
    local list = {}
    for _, client in ipairs(clients) do
      local workspace = client.workspace
      local id = type(workspace) == "table" and workspace.id or nil
      local class = client.class
      local address = client.address
      local at = client.at
      if id ~= nil and type(class) == "string" and class ~= "" and type(address) == "string" then
        table.insert(list, {
          address = address,
          class = class,
          workspace = id,
          x = type(at) == "table" and at[1] or 0,
          y = type(at) == "table" and at[2] or 0,
        })
      end
    end
    table.sort(list, function(a, b)
      if a.workspace ~= b.workspace then return a.workspace < b.workspace end
      if a.y ~= b.y then return a.y < b.y end
      if a.x ~= b.x then return a.x < b.x end
      return a.address < b.address
    end)
    done(list)
  end)
  if not started then done(nil) end
end

-- Re-read the focused workspace: the panel stays open while keybinds can move it.
local function refreshActive()
  noctalia.runAsync({ "hyprctl", "-j", "activeworkspace" }, function(result)
    if result.exitCode ~= 0 then return end
    local ok, workspace = pcall(noctalia.json.decode, result.stdout)
    if ok and type(workspace) == "table" then
      activeSystem = workspace.id
      render()
    end
  end)
end

local refreshSerial = 0
local function refreshPrograms()
  refreshSerial = refreshSerial + 1
  local serial = refreshSerial
  queryClients(function(list)
    -- A slow, older query must not overwrite a newer answer.
    if list == nil or serial ~= refreshSerial then return end
    programs, byAddress = {}, {}
    for _, program in ipairs(list) do
      byAddress[program.address] = program
      for _, group in ipairs(cfg.groups) do
        if config.localNumber(group, program.workspace) ~= nil then
          programs[group.base] = programs[group.base] or {}
          table.insert(programs[group.base], program)
        end
      end
    end
    render()
  end)
end

local function activate(base)
  cfg = config.load()
  local group = config.byBase(cfg, base)
  if group == nil then return end
  if not config.setActive(cfg, base) then return end
  -- Stay put when the current system workspace already belongs to the group.
  if activeSystem == nil or config.localNumber(group, activeSystem) == nil then
    -- Land on the group's lowest workspace in use; an empty group starts at 1.
    local first = programs[group.base] and programs[group.base][1]
    local target = config.system(group, first and config.localNumber(group, first.workspace) or 1)
    activeSystem = target
    dispatch(target)
  end
  -- The panel stays open: the clicked row just becomes the active one.
  render()
end

local function createGroup()
  cfg = config.load()
  if not config.addGroup(cfg) then return end
  render()
end

local function deleteGroup(base)
  -- The last group cannot be removed; leave its icons alone.
  cfg = config.load()
  if not config.removeGroup(cfg, base) then return end
  programs[base] = nil
  hovered = nil
  render()
end

local function moveWindowTo(address, workspace, done)
  -- Silent move: organizing windows should not yank you to that workspace.
  noctalia.runAsync({
    "hyprctl",
    "eval",
    "hl.dispatch(hl.dsp.window.move({ window = 'address:" .. address
      .. "', workspace = " .. workspace .. ", follow = false }))",
  }, done)
end

-- Refresh only once the compositor applied the change: a query issued in
-- parallel with the dispatch can still read the old geometry/workspaces.
local function afterDispatch(command)
  noctalia.runAsync(command, function() refreshPrograms() end)
end

local function onWindowDrop(address, value)
  local workspace = tonumber(value)
  if workspace == nil then return end
  moveWindowTo(address, workspace, refreshPrograms)
end

-- Reorder a workspace's windows to the order the panel shows. `order` is the
-- current spatial order; each adjacent swap exchanges two windows' positions.
local function swapCode(order, desired)
  local function list(values)
    local quoted = {}
    for _, value in ipairs(values) do table.insert(quoted, "'" .. value .. "'") end
    return "{ " .. table.concat(quoted, ", ") .. " }"
  end
  return table.concat({
    -- Swapping warps the cursor to the other window; put it back afterwards.
    "local pos = hl.get_cursor_pos()",
    "local order = " .. list(order),
    "local desired = " .. list(desired),
    "local function at(value)",
    "  for i, item in ipairs(order) do if item == value then return i end end",
    "end",
    "for i = 1, #desired do",
    "  local position = at(desired[i])",
    "  while position ~= nil and position > i do",
    "    hl.dispatch(hl.dsp.window.swap({ window = 'address:' .. desired[i], with = 'address:' .. order[position - 1] }))",
    "    order[position], order[position - 1] = order[position - 1], order[position]",
    "    position = position - 1",
    "  end",
    "end",
    "hl.dispatch(hl.dsp.cursor.move({ x = pos.x, y = pos.y }))",
  }, " ")
end

local function workspaceOrder(base, workspace)
  local order = {}
  for _, program in ipairs(programs[base] or {}) do
    if program.workspace == workspace then table.insert(order, program.address) end
  end
  return order
end

-- `order` without the dragged window, with it inserted before the target
-- (or appended when there is none). Dropping on a marker next to the window
-- itself changes nothing.
local function desiredOrder(order, draggedAddress, targetAddress)
  if targetAddress == draggedAddress then return order end
  local desired = {}
  for _, value in ipairs(order) do
    if value ~= draggedAddress then table.insert(desired, value) end
  end
  if targetAddress == nil then
    table.insert(desired, draggedAddress)
    return desired
  end
  local at = #desired + 1
  for index, value in ipairs(desired) do
    if value == targetAddress then
      at = index
      break
    end
  end
  table.insert(desired, at, draggedAddress)
  return desired
end

-- Drop on an insertion marker (the glow between two icons): insert the window
-- exactly there, moving it to the marker's workspace first when it comes from
-- another one (the move decides the new layout, so order afterwards).
local function onMarkerDrop(address, base, localNumber, targetAddress)
  local dragged = byAddress[address]
  if dragged == nil then return end
  local group = config.byBase(cfg, base)
  if group == nil then return end
  local workspace = config.system(group, localNumber)
  if dragged.workspace == workspace then
    local order = workspaceOrder(group.base, workspace)
    afterDispatch({
      "hyprctl",
      "eval",
      swapCode(order, desiredOrder(order, dragged.address, targetAddress)),
    })
    return
  end
  moveWindowTo(dragged.address, workspace, function()
    queryClients(function(list)
      if list == nil then return end
      local order = {}
      for _, program in ipairs(list) do
        if program.workspace == workspace then table.insert(order, program.address) end
      end
      afterDispatch({
        "hyprctl",
        "eval",
        swapCode(order, desiredOrder(order, dragged.address, targetAddress)),
      })
    end)
  end)
end

local function markerNode(base, localNumber, targetAddress, position, active, slop)
  local props = {
    key = "marker-" .. base .. "-" .. localNumber .. "-" .. position,
    accepts = { "window" },
    value = targetAddress or "end",
    direction = "row",
    -- Sub-pixel: collapses to nothing when idle (the cover would otherwise
    -- show as a tick between every icon) but still counts as a width, which
    -- `expandOnDrag` requires to widen it to the dragged icon size.
    width = 0.01,
    height = ROW - 8,
    -- Proximity target: wide enough to cover the icons on both sides, so the
    -- nearest gap always wins over the empty slot and shows the exact drop
    -- position. It expands to the dragged icon's width.
    hitSlop = slop or 16,
    expandOnDrag = true,
    radius = 3,
    onDrop = function(payload)
      onMarkerDrop(payload, base, localNumber, targetAddress)
    end,
  }
  if active then
    -- The host paints the drag highlight in `primary`, which vanishes on the
    -- primary-filled active row. Cover it so the marker reads as a gap in the
    -- row instead.
    return ui.dropZone(props, {
      ui.box({ flexGrow = 1, height = ROW - 8, fill = "surface", radius = 3 }),
    })
  end
  return ui.dropZone(props)
end

local function iconNode(program, color)
  local path = iconFor(program.class)
  local child
  if path ~= nil then
    child = ui.image({ path = path, width = 18, height = 18 })
  else
    child = ui.glyph({ name = "app-window", size = 14, color = color })
  end
  return ui.dragSource({
    key = "app-" .. program.address,
    dragType = "window",
    payload = program.address,
    onClick = function()
      focusWindow(program.address)
      -- Focusing the window activates its workspace; keep the panel in sync.
      activeSystem = program.workspace
      render()
    end,
  }, { child })
end

-- The icons row is split into one drop zone per workspace, so a window can be
-- dropped on a used workspace, an empty slot before/between them, or the one
-- free slot after the last used workspace.
local function workspaceSegments(group, color, active)
  local list = programs[group.base] or {}
  local bySlot, highest = {}, 0
  for _, program in ipairs(list) do
    local number = config.localNumber(group, program.workspace)
    if number ~= nil then
      if number > highest then highest = number end
      bySlot[number] = bySlot[number] or {}
      table.insert(bySlot[number], program)
    end
  end
  -- An empty group still offers workspace 1 and the free slot after it.
  local count = math.min(config.SLOTS, math.max(highest + 1, 2))
  local children, shown, hidden = {}, 0, #list
  for number = 1, count do
    local segment = {}
    if number > 1 then
      table.insert(segment, ui.box({
        key = "line-" .. group.base .. "-" .. number,
        width = 1,
        height = ROW - 16,
        fill = "outline",
      }))
    end
    local items = bySlot[number] or {}
    -- Mark the slot start even when it is empty (drop appends there). The free
    -- tail slot is wide, so give its marker a drag range covering the tail.
    table.insert(segment, markerNode(
      group.base,
      number,
      items[1] and items[1].address,
      0,
      active,
      #items == 0 and 128 or nil
    ))
    for index, program in ipairs(items) do
      if shown < MAX_ICONS then
        shown = shown + 1
        hidden = hidden - 1
        table.insert(segment, iconNode(program, color))
      end
      table.insert(segment, markerNode(group.base, number, items[index + 1] and items[index + 1].address, index, active))
    end
    if number == count and hidden > 0 then
      table.insert(segment, ui.label({ text = "+" .. hidden, fontSize = 11, color = color }))
    end
    table.insert(children, ui.dropZone({
      key = "slot-" .. group.base .. "-" .. number,
      accepts = { "window" },
      value = tostring(config.system(group, number)),
      direction = "row",
      -- Icons stay left-aligned; the last (free) slot takes the rest of the row
      -- so the empty tail is still a drop target. The zone only widens while a
      -- window is dragged over it (the API exposes no global drag state).
      flexGrow = number == count and 1 or nil,
      expandOnDrag = true,
      minWidth = 16,
      height = ROW,
      gap = 4,
      paddingH = 4,
      align = "center",
      onDrop = onWindowDrop,
    }, segment))
  end
  return children
end

render = function()
  local current = config.owner(cfg, activeSystem)
  local rows = {}
  for _, group in ipairs(cfg.groups) do
    local isActive = group.base == current.base
    local variant = isActive and "primary" or "default"
    local color = isActive and "on_primary" or "on_surface"
    -- No delete affordance for the last group.
    local isHovered = #cfg.groups > 1 and hovered == group.base
    local numeral = config.label(cfg, group)
    local indexProps = {
      key = "index-" .. group.base,
      width = INDEX_WIDTH,
      height = ROW,
      controlSize = "sm",
      variant = variant,
      onClick = function()
        if #cfg.groups > 1 and hovered == group.base then
          deleteGroup(group.base)
        else
          activate(group.base)
        end
      end,
      onHover = "onGroupHover",
    }
    indexProps.text = isHovered and "×" or numeral
    table.insert(rows, ui.row({ gap = 8, align = "center" }, {
      ui.button(indexProps),
      ui.row({
        key = "icons-" .. group.base,
        height = ROW,
        flexGrow = 1,
        fill = isActive and "primary" or "surface_container",
        radius = 8,
        paddingH = 12,
        gap = 6,
        align = "center",
        onClick = function() activate(group.base) end,
      }, workspaceSegments(group, color, isActive)),
    }))
  end
  table.insert(rows, ui.row({ gap = 8, align = "center" }, {
    ui.button({
      key = "create",
      glyph = "plus",
      width = ROW,
      height = ROW,
      variant = "secondary",
      onClick = createGroup,
    }),
    ui.label({ text = "New group", fontSize = 12, color = "on_surface_variant", flexGrow = 1 }),
  }))
  panel.render(ui.scroll({ gap = 8, padding = 12, flexGrow = 1 }, rows))
end

function onGroupHover(state, key)
  local base = tonumber(key:match("^index%-(%d+)$"))
  if base == nil then return end
  if state == "true" then
    hovered = base
  elseif hovered == base then
    hovered = nil
  end
  render()
end

-- Keep the rows current while the panel is open: any window opened, closed or
-- moved (including by a drop) changes them. Events arrive after the compositor
-- applied the change, so this also beats the immediate post-drop refresh race.
local refreshEvents = {
  openwindow = true, createwindow = true, closewindow = true, movewindow = true,
}
local activeEvents = { workspace = true, focusedmon = true }
local subscription

local function subscribe()
  if subscription ~= nil then return end
  subscription = noctalia.compositor.subscribe(nil, function(event)
    if event == "reset" or refreshEvents[event] then refreshPrograms() end
    if event == "reset" or activeEvents[event] then refreshActive() end
  end)
end

function onOpen()
  cfg = config.load()
  hovered = nil
  render()
  subscribe()
  refreshActive()
  refreshPrograms()
end

function onClose()
  if subscription ~= nil then
    noctalia.compositor.unsubscribe(subscription)
    subscription = nil
  end
end
