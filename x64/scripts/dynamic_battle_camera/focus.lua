-- Decides where the picture is sharp and how far the lens opens. Never touches game memory.
-- The focus is on the leader, and the lens opens only as far as keeps their enemy almost sharp too. A fight starts with the game's own picture;
-- the lens opens the longer it goes on.
local vec = require("dynamic_battle_camera.vec")

local M = {}
M.__index = M

local START_SECONDS, FULL_SECONDS = 10, 45  -- nothing before the first, all of it from the second
local FINALE = 1.3               -- this much more when a tough enemy is almost beaten
local WIDEST = 1.2               -- f-number at full strength; smaller blurs more
local LIMIT = 0.7                -- smallest f-number, whatever the setting
local FILM = 0.035               -- metres, the film size the game gives its lens
local LEADER_SOFT, OTHER_SOFT = 0.0007, 0.0025  -- most blur on the leader and on the others, as a share of the picture's height
local SHOTS = { side = 1, duel = 1, reverse = 1, party = 0.4 }
local CHEST = 1.2                -- metres above the feet
local NEAREST = 0.5
local OPEN_SECONDS, PULL_SECONDS = 1.5, 0.35
local NOTHING = 0.004            -- below this the lens is the game's again

function M.new() return setmetatable({}, M):reset() end

function M:reset()
  self.open, self.distance = 0, nil
  return self
end

-- What a shot shows for a moment instead, unless it only moves in.
local function special(shot) return shot.spread and shot.spread.group ~= "cast" and shot.spread or nil end

-- Share of the full effect a shot gets. `time` is how long the fight has lasted.
function M.strength(shot, time)
  local other = shot and special(shot)
  if not shot or other and other.group ~= "front" then return 0 end
  local build = vec.clamp((time - START_SECONDS) / (FULL_SECONDS - START_SECONDS), 0, 1)
  return build * (other and 1 or SHOTS[shot.kind] or 0) * (shot.finale and FINALE or 1)
end

local function depth(pose, position)
  local view, to = vec.sub(pose.lookAt, pose.position), vec.sub(position, pose.position)
  local length = math.max(vec.length(view), 1e-3)
  return (to.x * view.x + (to.y + CHEST) * view.y + to.z * view.z) / length
end

-- How far the lens may open with the focus at `distance` before somebody at depth `d` gets softer than `soft`.
local function widest(distance, d, soft, focal)
  local blur = focal * focal / math.max(distance - focal, 0.1) * math.abs(d - distance) / d
  return blur > 0 and soft * FILM / blur or math.huge
end

-- Returns { distance, fNumber } or nil to leave the lens to the game. `own` is the game's f-number.
function M:update(pose, shot, snapshot, time, setting, own, dt)
  local wanted, most = 0, math.huge
  if shot and snapshot then
    local leader = math.max(depth(pose, snapshot.leader.position), NEAREST)
    self.distance = self.distance and vec.mix(self.distance, leader, 1 - math.exp(-dt / PULL_SECONDS)) or leader
    local focal = FILM / 2 / math.tan(pose.fov / 2)
    local function keep(position, soft)
      most = math.min(most, widest(self.distance, math.max(depth(pose, position), NEAREST), soft, focal))
    end
    keep(snapshot.leader.position, LEADER_SOFT)
    if not special(shot) then
      for _, enemy in ipairs(snapshot.enemies) do if enemy.id == shot.target then keep(enemy.position, OTHER_SOFT) end end
      if shot.kind == "party" then
        for _, member in ipairs(snapshot.party) do
          if depth(pose, member.position) > NEAREST then keep(member.position, OTHER_SOFT) end
        end
      end
    end
    wanted = math.min(M.strength(shot, time) * setting / WIDEST, 1 / LIMIT)
  end
  self.open = math.min(vec.mix(self.open, wanted, 1 - math.exp(-dt / OPEN_SECONDS)), most)  -- closes at once
  if wanted == 0 and self.open < NOTHING then self.open = 0 end
  if self.open == 0 or not self.distance or self.open <= 1 / own then return nil end
  return { distance = self.distance, fNumber = 1 / self.open }
end

return M
