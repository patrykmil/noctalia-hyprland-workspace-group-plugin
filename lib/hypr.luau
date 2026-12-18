--!nonstrict
-- Hyprland dispatch helpers shared by the widget and the panel.
local M = {}

function M.dispatch(systemId)
  -- This Hyprland is configured in Lua: plain `dispatch workspace N` is parsed
  -- as Lua and fails, so go through the same hl.dsp dispatchers as the binds.
  noctalia.runAsync({
    "hyprctl",
    "eval",
    "hl.dispatch(hl.dsp.focus({ workspace = " .. tostring(systemId) .. " }))",
  })
end

return M
