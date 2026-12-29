-- Notices when the party is in trouble: the leader takes a huge hit, someone gets low on HP, or an ally falls.
local M = {}
M.__index = M

local HUGE_HIT = 0.3               -- share of the leader's full HP lost at once
local LOW, RECOVERED = 0.25, 0.4   -- share of HP that counts as low, and that ends it
local REST_SECONDS = 25            -- before the same kind of trouble is shown again
local FALL_SECONDS = 2             -- how long a fall stays worth showing
local RANGE = 15                   -- metres from the leader

function M.new() return setmetatable({ rest = {} }, M):reset() end

function M:reset()
  self.leader, self.leaderHp, self.alive, self.fell, self.shownLow = nil, nil, {}, nil, {}
  return self
end

local function isNear(a, b)
  local x, z = a.position.x - b.position.x, a.position.z - b.position.z
  return x * x + z * z <= RANGE * RANGE
end

-- Call once per snapshot. Returns { kind = "fallen", "leader" or "ally", actor } for what is worth showing now, or
-- nil, and whether the leader has just taken a huge hit. Call `shown` when it is shown.
function M:update(snapshot, dt)
  for kind, left in pairs(self.rest) do self.rest[kind] = left > dt and left - dt or nil end
  if not snapshot or not snapshot.inCombat then self:reset(); return nil, false end
  local leader = snapshot.leader
  local hurt = self.leader == leader.id and leader.maxHp ~= nil and self.leaderHp - leader.hp >= HUGE_HIT * leader.maxHp
  self.leader, self.leaderHp = leader.id, leader.hp

  if self.fell then
    self.fell.age = self.fell.age + dt
    if self.fell.age > FALL_SECONDS then self.fell = nil end
  end
  for _, actor in ipairs(snapshot.fallen or {}) do
    if self.alive[actor.id] and isNear(actor, leader) then self.fell = { actor = actor, age = 0 } end
    self.alive[actor.id] = nil
  end

  local low
  for _, actor in ipairs(snapshot.party) do
    self.alive[actor.id] = true
    local share = actor.maxHp and actor.maxHp > 0 and actor.hp / actor.maxHp or 1
    if share > RECOVERED then self.shownLow[actor.id] = nil end
    local kind = actor.id == leader.id and "leader" or "ally"
    if share <= LOW and not self.shownLow[actor.id] and not self.rest[kind] and isNear(actor, leader)
       and (not low or kind == "leader") then
      low = { kind = kind, actor = actor }
    end
  end
  if self.fell and not self.rest.fallen then return { kind = "fallen", actor = self.fell.actor }, hurt end
  return low, hurt
end

function M:shown(event)
  self.rest[event.kind] = REST_SECONDS
  if event.kind == "fallen" then self.fell = nil else self.shownLow[event.actor.id] = true end
end

return M
