-- How steep the ground is around the leader, from where others stand and where the leader has just walked. Never touches game memory.
local vec = require("dynamic_battle_camera.vec")

local M = {}

local RANGE = 12                 -- metres from the leader; further off is other ground
local STILL = 1                  -- how much it takes to believe in a slope, in square metres of people spread out along it
local STEEPEST = 0.6             -- metres up per metre
local DOWN = 0.5                 -- share of the way down a camera on the downhill side goes
local STRIDE, STEPS, LEAP = 0.5, 12, 2  -- metres between two points of the leader's path, how many are kept, and what is no walking
local LEDGE = 1                  -- somebody steeper than this from the leader flies, or stands on a ledge

-- Remembers the way the leader came, the ground a camera behind them is over. Returns the path to pass in again.
function M.walk(path, feet)
  local last = path and path[#path]
  local far = last and vec.distance(last, feet)
  if not last or far > LEAP then return { feet } end
  if far >= STRIDE then
    path[#path + 1] = feet
    if #path > STEPS then table.remove(path, 1) end
  end
  return path
end

-- Metres the ground rises per metre along x and z: { x, z }. `path` is from `walk`; it and the snapshot may be nil.
function M.of(snapshot, path, feet)
  feet = feet or snapshot.leader.position
  local xx, xz, zz, xy, zy = STILL, 0, STILL, 0, 0
  local function add(p, nearest)
    local x, y, z = p.x - feet.x, p.y - feet.y, p.z - feet.z
    local far = x * x + z * z
    if far > nearest and far < RANGE * RANGE and y * y < LEDGE * LEDGE * far then
      xx, xz, zz, xy, zy = xx + x * x, xz + x * z, zz + z * z, xy + x * y, zy + z * y
    end
  end
  if snapshot then
    for _, list in ipairs({ snapshot.party, snapshot.enemies }) do
      for _, a in ipairs(list) do if a.id ~= snapshot.leader.id then add(a.position, 1) end end
    end
  end
  for _, p in ipairs(path or {}) do add(p, 0) end
  local d = xx * zz - xz * xz
  local gx, gz = (xy * zz - zy * xz) / d, (zy * xx - xy * xz) / d
  local steep = math.sqrt(gx * gx + gz * gz)
  local share = steep > STEEPEST and STEEPEST / steep or 1
  return { x = gx * share, z = gz * share }
end

-- Metres a camera at `eye` goes up so that it is as far above the ground as it would be on flat ground. On the downhill
-- side, with the leader going up, it comes down part of the way, to look up the slope instead of into it.
function M.lift(ground, eye, leader)
  local rise = ground and ground.x * (eye.x - leader.x) + ground.z * (eye.z - leader.z) or 0
  return rise > 0 and rise or rise * DOWN
end

return M
