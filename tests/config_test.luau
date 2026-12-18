-- Self-check for lib/config.luau. Run from the plugin root:
--   luau tests/config_test.luau -a "$(cat lib/config.luau)"
-- The Luau CLI sandboxes each required module, so the source comes in as an
-- argument and is loaded in this file's environment instead.
local source = ...
if source == nil then
  error("pass lib/config.luau as an argument, see the header", 0)
end
local raw
local files = {}
local failRename = false

noctalia = {
  expandPath = function(path) return path end,
  readFile = function(path) return files[path] or "from disk" end,
  writeFile = function(path, text)
    files[path] = text
    return true
  end,
  renameFile = function(from, to)
    if failRename then return false end
    files[to] = files[from]
    files[from] = nil
    return true
  end,
  json = {
    decode = function() return raw end,
    encode = function() return "encoded" end,
  },
}

local config = assert(loadstring(source, "lib/config.luau"))()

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

-- A missing or unreadable file falls back to one group with 1 and 2.
raw = nil
local cfg = config.load()
expect(cfg.active == 1 and #cfg.groups == 1, "defaults")
expect(same(cfg.groups[1].workspaces, { 1, 2 }), "default workspaces")

-- Overlapping hand-edited bases snap onto the ten-slot grid.
raw = {
  active = 5,
  groups = {
    { base = 5, workspaces = { 3 } },
    { base = 1, workspaces = { 2, 2, 11, 0 } },
  },
}
cfg = config.load()
expect(cfg.groups[1].base == 1 and cfg.groups[2].base == 11, "bases snapped and unique")
expect(same(cfg.groups[1].workspaces, { 3 }), "first group workspaces")
expect(same(cfg.groups[2].workspaces, { 2 }), "deduplicated and clamped workspaces")
expect(cfg.active == 1, "active falls back to the first group")

-- Fractional workspace ids are floored, like the CLI's int().
raw = { active = 1, groups = { { base = 1, workspaces = { 2.5, 3 } } } }
cfg = config.load()
expect(same(cfg.groups[1].workspaces, { 2, 3 }), "fractional workspace")

-- Old files stored system ids and a group name.
raw = {
  active = "old",
  groups = {
    { name = "old", workspaces = { 1, 2 } },
    { name = "next", workspaces = { 11 } },
  },
}
cfg = config.load()
expect(cfg.groups[1].base == 1 and cfg.groups[2].base == 11, "legacy bases")
expect(same(cfg.groups[1].workspaces, { 1, 2 }), "legacy first group")
expect(same(cfg.groups[2].workspaces, { 1 }), "legacy second group")
expect(cfg.active == 1, "legacy active name")

-- Saves go through a temp file and a rename.
files = {}
expect(config.save({ active = 1, groups = { { base = 1, workspaces = { 1 } } } }), "save result")
expect(files[config.PATH] == "encoded", "saved to the real path")
expect(files[config.PATH .. ".plugin.tmp"] == nil, "temp file renamed away")

-- A new group lands in base order.
raw = { active = 1, groups = { { base = 1, workspaces = { 1 } }, { base = 21, workspaces = { 1 } } } }
cfg = config.load()
expect(config.addGroup(cfg), "add group")
expect(cfg.groups[2].base == 11 and cfg.groups[3].base == 21, "new group sorted")

-- A failed rename reports failure.
failRename = true
expect(not config.save({ active = 1, groups = { { base = 1, workspaces = { 1 } } } }), "failed save")

-- A failed save rolls the change back.
cfg = { active = 1, groups = { { base = 1, workspaces = {} }, { base = 11, workspaces = {} } } }
expect(not config.setActive(cfg, 11), "failed set active")
expect(cfg.active == 1, "active rolled back")
failRename = false

-- The lists follow the widget's occupancy table: a slot is listed while it
-- holds windows and no longer. A special workspace (negative id) is nobody's.
local occupied = { [2] = 1, [31] = 2, [32] = 0, [-94] = 1 }
cfg = {
  active = 31,
  groups = {
    { base = 1, workspaces = { 1, 2, 3 } },
    { base = 11, workspaces = { 1 } },
    { base = 31, workspaces = { 1, 2 } },
  },
}
files = {}
expect(config.reconcile(cfg, occupied), "reconcile")
expect(same(cfg.groups[1].workspaces, { 2 }), "emptied slots dropped, used slot added")
expect(same(cfg.groups[2].workspaces, {}), "group without windows")
expect(same(cfg.groups[3].workspaces, { 1 }), "a workspace with no windows is not listed")
expect(files[config.PATH] == "encoded", "reconcile saves")

-- Matching lists are not written again.
files = {}
expect(config.reconcile(cfg, occupied), "reconcile without changes")
expect(files[config.PATH] == nil, "nothing to save")

-- A failed save rolls the lists back.
cfg = { active = 1, groups = { { base = 1, workspaces = { 1 } } } }
failRename = true
expect(not config.reconcile(cfg, occupied), "failed reconcile")
expect(same(cfg.groups[1].workspaces, { 1 }), "lists rolled back")
failRename = false

-- Roman numerals by position.
expect(config.roman(4) == "IV" and config.roman(14) == "XIV", "roman")

print("config tests passed")
