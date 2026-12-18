--!nonstrict
-- Bar widget: the active group's workspace pills (styled after the built-in
-- `workspaces` widget) plus a group button that opens the picker panel.
-- Local pill numbers hide the system workspace mapping.
local config = require("./lib/config.luau")
local hypr = require("./lib/hypr.luau")

local PANEL = "patrykmil/groups:groups"
local cfg = config.load()
local occupancy = {} -- system workspace id -> window count
local names = {} -- system workspace id -> workspace name
local activeSystem = nil
local hovered = nil -- system workspace id under the pointer
local measured = false -- occupancy is a successful hyprctl answer, not the start value
local querying = false
local requery = false

noctalia.setUpdateInterval(1000)

local dispatch = hypr.dispatch

-- The slots in the buffer that hold windows, plus the active one: an emptied
-- workspace drops out with its last window.
local function visible(group)
  local slots = {}
  for systemId, windows in pairs(occupancy) do
    local number = config.localNumber(group, systemId)
    if number ~= nil and (windows > 0 or systemId == activeSystem) then slots[number] = true end
  end
  if activeSystem ~= nil then
    local number = config.localNumber(group, activeSystem)
    if number ~= nil then slots[number] = true end
  end
  local list = {}
  for number = 1, config.SLOTS do
    if slots[number] then table.insert(list, number) end
  end
  return list
end

local function signature(value)
  local parts = { tostring(value.active) }
  for _, group in ipairs(value.groups) do
    table.insert(parts, group.base .. ":" .. table.concat(group.workspaces, ","))
  end
  return table.concat(parts, "|")
end

-- The saved lists follow the compositor (see config.reconcile): a slot stays
-- registered while it holds windows, so an emptied one leaves the file, and
-- the CLI's focus-next, on its own. Only a successful query's answer counts,
-- and it is saved over a fresh read: the panel and the CLI write this file too.
local function syncRegistry(fresh)
  if measured and config.reconcile(fresh, occupancy) then cfg = fresh end
end

-- Cut a workspace name on a character boundary: `sub` counts bytes.
local function truncate(text, limit)
  local length = utf8.len(text)
  if length == nil or length <= limit then return text end
  return text:sub(1, utf8.offset(text, limit + 1) - 1)
end

local function render()
  local group = config.owner(cfg, activeSystem)
  local vertical = barWidget.isVertical()
  local container = vertical and ui.column or ui.row
  -- Read the whole table once: per-key getSetting calls warn for every key the
  -- user did not set, once per render. plugin.toml declares these settings for
  -- the settings editor; `noctalia plugins lint` cannot see a whole-table read.
  local options = noctalia.getSetting("widget.workspace-groups")
  if type(options) ~= "table" then options = {} end
  local function setting(key, fallback)
    local value = options[key]
    if value == nil then return fallback end
    return value
  end
  local function flag(key, fallback)
    local value = options[key]
    if value == nil then return fallback end
    return value == true or value == "true"
  end
  local scale = tonumber(setting("scale", 1)) or 1
  -- The built-in workspaces widget sizes pills from a 16px glyph at the
  -- widget's content scale; labels are 11px and gaps 4px, also scaled.
  local thickness = math.floor(16 * scale * (tonumber(setting("pill_scale", 1)) or 1) + 0.5)
  if thickness < 8 then thickness = 8 end
  local gap = math.floor(4 * scale + 0.5)
  local radius = tonumber(setting("capsule_radius", 0)) or 0
  radius = math.floor(radius * scale + 0.5)
  if radius <= 0 then radius = math.floor(thickness / 2) end
  if radius > thickness / 2 then radius = math.floor(thickness / 2) end
  local focusedColor = setting("focused_color", "primary")
  local occupiedColor = setting("occupied_color", "secondary")
  local emptyColor = setting("empty_color", "surface_container")
  local showLabels = flag("show_labels", true)
  local labelsOnlyOccupied = flag("labels_only_when_occupied", false)
  local hideEmpty = flag("hide_when_empty", false)
  local separator = tostring(setting("separator", "") or "")
  local separatorColor = setting("separator_color", "on_surface")
  local activeSize = tonumber(setting("active_pill_size", 2.2)) or 2.2
  local inactiveSize = tonumber(setting("inactive_pill_size", 1)) or 1
  local minimal = setting("style", "regular") == "minimal"
  local labelSource = setting("label_source", "id")
  local maxChars = tonumber(setting("max_label_chars", 1)) or 1
  local fontSize = math.floor(11 * scale + 0.5)
  if fontSize < 8 then fontSize = 8 end

  local title = config.label(cfg, group)
  local children = {
    -- A plain clickable row, not a button: no hover tint on the group name.
    ui.row({
      key = "group",
      align = "center",
      paddingH = 4,
      onClick = function() noctalia.togglePanel(PANEL) end,
    }, {
      ui.label({ text = title, fontSize = 11 }),
    }),
  }

  local first = true
  for _, number in ipairs(visible(group)) do
    local systemId = config.system(group, number)
    local focused = activeSystem == systemId
    local occupied = (occupancy[systemId] or 0) > 0
    if not (hideEmpty and not focused and not occupied) then
      if separator ~= "" and not first then
        table.insert(children, ui.label({ text = separator, fontSize = fontSize, color = separatorColor }))
      end
      first = false
      local label = tostring(number)
      if labelSource == "name" and names[systemId] ~= nil then
        label = truncate(names[systemId], maxChars)
      end
      local showLabel = showLabels and (not labelsOnlyOccupied or occupied or focused)
      local isHovered = hovered == systemId
      -- "hover" is the theme role the group button already uses on hover.
      local fill = isHovered and "hover" or (focused and focusedColor or (occupied and occupiedColor or emptyColor))
      local width = thickness * (focused and activeSize or inactiveSize)
      if showLabel then
        -- No text metrics in a bar widget; approximate the label width.
        width = math.max(width, fontSize * 0.6 * #label + thickness * 0.6)
      end
      width = math.floor(width + 0.5)
      local pillProps = {
        key = "ws-" .. systemId,
        width = width,
        height = thickness,
        align = "center",
        justify = "center",
        onClick = function() dispatch(systemId) end,
        onHover = "onPillHover",
      }
      if not minimal then
        pillProps.fill = fill
        pillProps.radius = radius
      end
      local pillChildren = {}
      if showLabel then
        local labelColor = minimal and fill or (focused and "on_primary" or "on_surface")
        if isHovered and not minimal then labelColor = "on_hover" end
        table.insert(pillChildren, ui.label({
          text = label,
          fontSize = fontSize,
          color = labelColor,
        }))
      end
      table.insert(children, container(pillProps, pillChildren))
    end
  end

  barWidget.render(container({ gap = gap, align = "center" }, children))
end

-- Named handler (not a closure): the callback name stays stable across
-- renders, so the hover leave edge is never rewired away.
function onPillHover(state, key)
  local systemId = tonumber(key:match("^ws%-(%d+)$"))
  if systemId == nil then return end
  if state == "true" then
    hovered = systemId
  elseif hovered == systemId then
    hovered = nil
  end
  render()
end

-- Occupancy and the focused workspace in two small hyprctl queries. Events
-- trigger this immediately; a poll is only the fallback without a subscription.
local function query()
  if querying then
    requery = true
    return
  end
  querying = true
  local pending = 2
  local function finish()
    pending = pending - 1
    if pending == 0 then
      querying = false
      render()
      if requery then
        requery = false
        query()
      end
    end
  end
  if not noctalia.runAsync({ "hyprctl", "-j", "workspaces" }, function(result)
    if result.exitCode == 0 then
      local ok, list = pcall(noctalia.json.decode, result.stdout)
      if ok and type(list) == "table" then
        occupancy, names = {}, {}
        for _, workspace in ipairs(list) do
          occupancy[workspace.id] = workspace.windows or 0
          names[workspace.id] = workspace.name
        end
        measured = true
        syncRegistry(config.load())
      end
    end
    finish()
  end) then finish() end
  if not noctalia.runAsync({ "hyprctl", "-j", "activeworkspace" }, function(result)
    if result.exitCode == 0 then
      local ok, workspace = pcall(noctalia.json.decode, result.stdout)
      if ok and type(workspace) == "table" then activeSystem = workspace.id end
    end
    finish()
  end) then finish() end
end

-- Hyprland events flip the active pill right away instead of waiting for the
-- next tick. "reset" means the event stream dropped; drop state and re-query.
local relevant = {
  workspace = true, focusedmon = true,
  createwindow = true, closewindow = true, movewindow = true, openwindow = true,
  moveworkspace = true, destroyworkspace = true,
}
local subscription = noctalia.compositor.subscribe(nil, function(event)
  if event == "reset" then
    activeSystem, occupancy, names, measured = nil, {}, {}, false
    query()
  elseif relevant[event] then
    query()
  end
end)

function update()
  -- The CLI and the panel write the same file; a 1s read picks up both.
  local fresh = config.load()
  if signature(fresh) ~= signature(cfg) then
    -- A slot added by hand goes right back out unless a window sits on it.
    syncRegistry(fresh)
    cfg = fresh
    render()
  end
  if subscription == nil then query() end
end

function onScroll(_axis, steps)
  local group = config.owner(cfg, activeSystem)
  local list = visible(group)
  if #list == 0 then return end
  local index = 0
  for position, number in ipairs(list) do
    if config.system(group, number) == activeSystem then index = position break end
  end
  local target = math.max(1, math.min(#list, index + ((steps or 0) > 0 and 1 or -1)))
  dispatch(config.system(group, list[target]))
end

render()
query()
