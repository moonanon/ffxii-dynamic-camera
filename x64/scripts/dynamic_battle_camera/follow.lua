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

return M
