-- Switches between the presets while the game runs and remembers the choice in the player's config.
local settings = require("dynamic_battle_camera.settings")

local M = {}
M.__index = M

local ORDER = { "cinematic", "tactical" }

-- `user` is the player's config table or nil; its own values keep winning over every preset.
-- `load(name)` returns a preset's table or nil, `save(user)` returns false when it could not be written.
function M.new(user, load, save)
  user = type(user) == "table" and user or {}
  local order, known = {}, false
  for i, name in ipairs(ORDER) do
    order[i] = name
    known = known or name == user.preset
  end
  if user.preset and not known and load(user.preset) then table.insert(order, 1, user.preset) end
  return setmetatable({ user = user, load = load, save = save, order = order }, M)
end

function M:current()
  for i, name in ipairs(self.order) do if name == self.user.preset then return i end end
  return 1
end

-- What the game shows for a preset: "tactical" is "Tactical View", "my_preset" is "My Preset View".
function M.title(name)
  local words = name:gsub("[_%-]+", " "):gsub("(%a)(%w*)", function(first, rest) return first:upper() .. rest end)
  return words .. " View"
end

-- Returns the next preset's name, the resulting settings, and whether the choice was saved.
function M:next()
  local name = self.order[self:current() % #self.order + 1]
  self.user.preset = name
  return name, settings.resolve(self.user, self.load), self.save(self.user)
end

return M
