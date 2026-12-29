-- The way the leader faces, checked against the way they run before it is relied on.
local M = {}
M.__index = M

local MIN_STEP, MAX_STEP = 0.2, 1.5   -- metres between two snapshots: running, and not a jump
local CLOSE = 0.35                    -- radians the two may differ
local ENOUGH = 5                      -- snapshots in a row that agree

function M.new() return setmetatable({ offset = nil }, M):reset() end

function M:reset()
  self.leader, self.last, self.count, self.guess = nil, nil, 0, nil
  return self
end

local function wrap(a) return (a + math.pi) % (2 * math.pi) - math.pi end

-- Call once per snapshot. Returns the offset when it has just become known.
function M:update(leader)
  if self.leader ~= leader.id then self:reset(); self.leader = leader.id end
  local last, p = self.last, leader.position
  self.last = p
  if self.offset or not last or not leader.facing then return nil end
  local x, z = p.x - last.x, p.z - last.z
  local step = math.sqrt(x * x + z * z)
  if step < MIN_STEP or step > MAX_STEP then self.count = 0; return nil end
  local off = wrap(math.atan(x, z) - leader.facing)
  local guess = math.abs(off) < CLOSE and 0 or math.abs(wrap(off - math.pi)) < CLOSE and math.pi or nil
  self.count = guess and guess == self.guess and self.count + 1 or guess and 1 or 0
  self.guess = guess
  if self.count < ENOUGH then return nil end
  self.offset = guess
  return guess
end

-- Where the camera stands to be behind the leader, or nil while that is not known.
function M:behind(leader)
  if not self.offset or not leader.facing then return nil end
  return (leader.facing + self.offset + math.pi) % (2 * math.pi)
end

return M
