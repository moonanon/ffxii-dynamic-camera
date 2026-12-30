-- The shape of the game's follow camera.
local vec = require("dynamic_battle_camera.vec")

local M = {}

M.FOCUS = 1.3  -- metres above the leader's feet that the camera orbits

-- From the focus to the camera when no wall is in the way. `back` steps further away.
function M.offset(yaw, tilt, back)
  local d = 2.8 + 6 * tilt
  local height = 0.205 * d * d - 0.995 * d + 0.4788
  d = d + (back or 0)
  return vec.new(d * math.sin(yaw), height, d * math.cos(yaw))
end

-- Metres to step back for a leader `size` times as tall as a person, to see them as large as one.
function M.further(tilt, size) return (2.8 + 6 * tilt) * (size - 1) end

-- Metres to go from `from` in the flat direction (x, z), of length 1, to get out of a circle of `radius` around `centre`.
function M.wayOut(from, x, z, centre, radius)
  local dx, dz = from.x - centre.x, from.z - centre.z
  local inside = radius * radius - dx * dx - dz * dz
  if inside <= 0 then return 0 end
  local along = dx * x + dz * z
  return math.sqrt(along * along + inside) - along
end

return M
