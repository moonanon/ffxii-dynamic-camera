-- Follows what the leader does to others: magicks, items, technicks and attacks. Tells a little before one goes
-- off, so that the camera is there in time. How long each takes is learned from the last time.
local M = {}
M.__index = M

local REST_SECONDS = 8           -- before pulling back for several targets again
local PAID_SHARE = 0.4           -- of the listed cost: licenses and equipment lower it
local MEMORY_SECONDS = 0.5       -- the action may change in the same moment it goes off
local MAGICK_SECONDS, OTHER_SECONDS = 3.4, 1.8  -- how long a magick or anything else takes, until it has been seen
local EARLY_SECONDS = 1.2
local LAST_MAGICK = 0x50
local CLOSE_REST_SECONDS = 20    -- before moving in on another spell of the leader's
local JOIN_SECONDS = 1           -- a spell that has been charging for longer is not worth moving in for

M.EARLY_SECONDS = EARLY_SECONDS

function M.new() return setmetatable({ rest = {}, takes = {} }, M):reset() end

-- The rests stay, so that the next short fight does not start with the same thing again.
function M:reset()
  self.leader, self.mp, self.cast = nil, nil, nil
  return self
end

local function find(list, id)
  for _, a in ipairs(list or {}) do if a.id == id then return a end end
end

local function start(leader)
  return { action = leader.action, area = leader.spell.area, cost = leader.spell.cost, target = leader.target or leader.id,
           age = 0, gone = 0, stale = leader.done }
end

-- The side an action is aimed at and how many on it stand close enough to its target to be hit.
local function hits(cast, snapshot)
  local ally = find(snapshot.party, cast.target)
  local target = ally or find(snapshot.enemies, cast.target)
  if target then cast.group, cast.at = ally and "party" or "enemies", target.position end
  local down = not target and find(snapshot.fallen, cast.target)
  if down and not cast.at then cast.group, cast.at = "party", down.position end
  if not cast.at or cast.area == 0 then return cast.group, 1 end
  local count = 0
  for _, a in ipairs(cast.group == "party" and snapshot.party or snapshot.enemies) do
    local x, z = a.position.x - cast.at.x, a.position.z - cast.at.z
    if x * x + z * z <= cast.area * cast.area then count = count + 1 end
  end
  return cast.group, count
end

-- Whether the leader is charging a magick: "new" while it is worth moving in on them, "running" until it goes off
-- or the camera has to show who it reaches, or nil.
function M:charging()
  local cast = self.cast
  if not cast or cast.action > LAST_MAGICK or cast.off or cast.told or cast.gone > 0 or cast.stale then return nil end
  return cast.age <= JOIN_SECONDS and not self.rest.close and "new" or "running"
end

function M:movedIn() self.rest.close = CLOSE_REST_SECONDS end

-- Call once per snapshot. Returns an event and, if there is one, the reason not to show it:
--   { group = "party" or "enemies" when it will hit several of them, "target" when it is aimed at one other,
--   target = id, at = its position, area = metres, hits = how many,
--   off = whether it has gone off, early = whether it was told before },
--   or { cancelled = true } when an action told early will not happen.
-- `short` tells that the fight is a short one so far, `inPicture(id)` whether somebody can be seen.
function M:update(snapshot, dt, short, inPicture)
  for group, left in pairs(self.rest) do self.rest[group] = left > dt and left - dt or nil end
  if not snapshot or not snapshot.inCombat then self:reset(); return nil end
  local leader = snapshot.leader
  if self.leader ~= leader.id then self:reset(); self.leader = leader.id end
  local paid = self.mp and leader.mp and self.mp - leader.mp or 0
  self.mp = leader.mp

  local cast = self.cast
  if cast then cast.age = cast.age + dt end
  if leader.spell and (not cast or cast.action ~= leader.action and (cast.off or cast.gone >= MEMORY_SECONDS)
                       or cast.action == leader.action and cast.off and not leader.done and cast.finished) then
    local cancelled = cast and cast.told and not cast.off
    cast = start(leader)
    self.cast = cast
    if cancelled then return { cancelled = true } end
  end
  if not cast then return nil end

  if cast.action == leader.action then
    cast.gone, cast.target = 0, leader.target or cast.target
    if not leader.done then cast.stale = false end
  else
    cast.gone = cast.gone + dt
  end
  if cast.off then
    -- The mark is cleared when the same action starts again; without a mark, wait a little.
    cast.finished = cast.finished or leader.done or cast.age - cast.off > 1
    if cast.gone >= MEMORY_SECONDS then self.cast = nil end
    return nil
  end
  if cast.gone >= MEMORY_SECONDS then
    self.cast = nil
    return cast.told and { cancelled = true } or nil
  end

  local group, count = hits(cast, snapshot)  -- every time, to know where a target stood that dies from it
  local off = cast.action == leader.action and leader.done and not cast.stale
    or cast.cost > 0 and paid > 0 and paid >= PAID_SHARE * cast.cost
  local takes = self.takes[cast.action] or cast.action <= LAST_MAGICK and MAGICK_SECONDS or OTHER_SECONDS
  if off then
    cast.off = cast.age
    if cast.age > 0.2 and cast.age < 10 then self.takes[cast.action] = cast.age end
  end
  if not off and (cast.gone > 0 or cast.told or cast.refused or cast.age < takes - EARLY_SECONDS) then return nil end
  if cast.refused then return nil end

  if not group then return nil end
  local event = { group = group, target = cast.target, at = cast.at, area = cast.area, hits = count, off = off, early = cast.told }
  if cast.told then return event end
  if count < 2 or self.rest[group] then
    if cast.target == leader.id then return nil end
    event.group = "target"
  end
  local reason = short and "short fight" or event.group == "target" and inPicture and inPicture(cast.target) and "in the picture" or nil
  if reason == "in the picture" and not off then return nil end  -- it may still leave the picture
  if reason then
    cast.refused = true
  else
    cast.told = true
    if event.group ~= "target" then self.rest[event.group] = REST_SECONDS end
  end
  return event, reason
end

return M
