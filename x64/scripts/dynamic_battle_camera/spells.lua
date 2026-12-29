-- Notices when a spell of the leader's that hits several targets goes off. The game takes the MP at that
-- moment, just before the effect starts to travel from one target to the next.
local M = {}
M.__index = M

local REST_SECONDS = 25          -- before the same kind of spell is worth showing again
local PAID_SHARE = 0.4           -- of the listed cost: licenses and equipment lower it
local MEMORY_SECONDS = 0.5       -- the action may change in the same moment the MP is taken

function M.new() return setmetatable({ rest = {} }, M):reset() end

-- The rests stay, so that the next short fight does not start with the same thing again.
function M:reset()
  self.leader, self.mp, self.pending, self.age = nil, nil, nil, 0
  return self
end

local function has(list, id)
  for _, a in ipairs(list) do if a.id == id then return true end end
  return false
end

-- Call once per snapshot. Returns { group = "party" or "enemies", target = id, area = metres } when a spell
-- goes off, and why it should not be shown, if there is a reason. `short` tells that the fight is a short one so far.
function M:update(snapshot, dt, short)
  for group, left in pairs(self.rest) do self.rest[group] = left > dt and left - dt or nil end
  if not snapshot or not snapshot.inCombat then self:reset(); return nil end
  local leader = snapshot.leader
  if self.leader ~= leader.id then self:reset(); self.leader = leader.id end
  local paid = self.mp and leader.mp and self.mp - leader.mp or 0
  self.mp, self.age = leader.mp, self.age + dt

  if leader.spell and leader.spell.area > 0 then
    local before = self.pending and self.pending.spell.id == leader.action and self.pending.target
    self.pending = { spell = { area = leader.spell.area, cost = leader.spell.cost, id = leader.action },
                     target = leader.target or before or leader.id }
    self.age = 0
  elseif self.age > MEMORY_SECONDS then
    self.pending = nil
  end
  local pending = self.pending
  if not pending or paid <= 0 or paid < PAID_SHARE * pending.spell.cost then return nil end

  local group = has(snapshot.party, pending.target) and "party" or "enemies"  -- a target that died was an enemy
  local reason = short and "short fight" or self.rest[group] and "shown lately" or nil
  if not reason then self.rest[group] = REST_SECONDS end
  self.pending = nil
  return { group = group, target = pending.target, area = pending.spell.area }, reason
end

return M
