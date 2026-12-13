--!nonstrict
-- Persistent group map, shared with the `workgroups` CLI at the same path.
-- A group owns a ten-workspace buffer: system = base + local - 1. Local
-- numbers are what the user sees; they can be sparse (1, 2, 7). Groups have
-- no custom name: they are shown as roman numerals by position.
local M = {}

M.SLOTS = 10
M.PATH = noctalia.expandPath("~/.config/workgroups.json")

local ROMAN = {
  { 1000, "M" }, { 900, "CM" }, { 500, "D" }, { 400, "CD" }, { 100, "C" },
  { 90, "XC" }, { 50, "L" }, { 40, "XL" }, { 10, "X" }, { 9, "IX" },
  { 5, "V" }, { 4, "IV" }, { 1, "I" },
}

function M.roman(value)
  local parts = {}
  for _, pair in ipairs(ROMAN) do
    local count = math.floor(value / pair[1])
    value = value - count * pair[1]
    for _ = 1, count do table.insert(parts, pair[2]) end
  end
  return table.concat(parts)
end

local function defaults()
  return { active = 1, groups = { { base = 1, workspaces = { 1, 2 } } } }
end

function M.byBase(cfg, base)
  for _, group in ipairs(cfg.groups) do
    if group.base == base then return group end
  end
  return nil
end

function M.active(cfg)
  return M.byBase(cfg, cfg.active) or cfg.groups[1]
end

-- Roman numeral of a group, by its position in the (base-sorted) list.
function M.label(cfg, group)
  for index, item in ipairs(cfg.groups) do
    if item == group then return M.roman(index) end
  end
  return "?"
end

function M.owner(cfg, systemId)
  if systemId ~= nil then
    for _, group in ipairs(cfg.groups) do
      if M.localNumber(group, systemId) ~= nil then return group end
    end
  end
  return M.active(cfg)
end

function M.system(group, number)
  return group.base + number - 1
end

function M.localNumber(group, systemId)
  local number = systemId - group.base + 1
  if number >= 1 and number <= M.SLOTS then return number end
  return nil
end

-- Fix a hand-edited or older file: unique bases, local numbers in 1..10, an
-- active group that exists, no names. Files from before `base` existed stored
-- system workspace ids and named groups; those are converted in place.
local function normalize(raw)
  if type(raw) ~= "table" or type(raw.groups) ~= "table" then return defaults() end
  local groups, bases, nameToBase = {}, {}, {}
  for index, group in ipairs(raw.groups) do
    if type(group) == "table" then
      local legacy = type(group.base) ~= "number"
      local base = legacy and ((index - 1) * M.SLOTS + 1) or math.floor(group.base)
      while bases[base] do base = base + M.SLOTS end
      bases[base] = true
      if type(group.name) == "string" then nameToBase[group.name] = base end
      local seen, list = {}, {}
      if type(group.workspaces) == "table" then
        for _, value in ipairs(group.workspaces) do
          local number = tonumber(value)
          if number ~= nil then
            if legacy then number = number - base + 1 end
            if number >= 1 and number <= M.SLOTS and not seen[number] then
              seen[number] = true
              table.insert(list, number)
            end
          end
        end
      end
      table.sort(list)
      table.insert(groups, { base = base, workspaces = list })
    end
  end
  if #groups == 0 then return defaults() end
  table.sort(groups, function(a, b) return a.base < b.base end)
  local active = raw.active
  if type(active) == "string" then active = nameToBase[active] end
  if type(active) ~= "number" or M.byBase({ groups = groups }, active) == nil then
    active = groups[1].base
  end
  return { active = active, groups = groups }
end

function M.load()
  local text = noctalia.readFile(M.PATH)
  if text == nil then return defaults() end
  local ok, raw = pcall(noctalia.json.decode, text)
  if not ok then return defaults() end
  return normalize(raw)
end

function M.save(cfg)
  return noctalia.writeFile(M.PATH, noctalia.json.encode(cfg))
end

function M.nextBase(cfg)
  local used = {}
  for _, group in ipairs(cfg.groups) do used[group.base] = true end
  local base = 1
  while used[base] do base = base + M.SLOTS end
  return base
end

function M.addGroup(cfg)
  local base = M.nextBase(cfg)
  table.insert(cfg.groups, { base = base, workspaces = { 1 } })
  cfg.active = base
  M.save(cfg)
  return true
end

function M.addWorkspace(cfg, base)
  local group = M.byBase(cfg, base) or M.active(cfg)
  if #group.workspaces >= M.SLOTS then return false end
  local used = {}
  for _, number in ipairs(group.workspaces) do used[number] = true end
  for number = 1, M.SLOTS do
    if not used[number] then
      table.insert(group.workspaces, number)
      M.save(cfg)
      return true
    end
  end
  return false
end

function M.removeWorkspace(cfg, base, number)
  local group = M.byBase(cfg, base) or M.active(cfg)
  if #group.workspaces == 0 then return false end
  table.remove(group.workspaces, number or #group.workspaces)
  M.save(cfg)
  return true
end

function M.removeGroup(cfg, base)
  if #cfg.groups < 2 then return false end
  for index, group in ipairs(cfg.groups) do
    if group.base == base then
      table.remove(cfg.groups, index)
      if cfg.active == base then cfg.active = cfg.groups[1].base end
      M.save(cfg)
      return true
    end
  end
  return false
end

function M.setActive(cfg, base)
  if M.byBase(cfg, base) == nil then return false end
  cfg.active = base
  M.save(cfg)
  return true
end

return M
