-- Decides which shot to show from battle snapshots. Never touches game memory.
--   shot = { kind, target = enemy id, side = 1 | -1, age, rest = seconds since the last cut or
--            change of target, pan = 1 | -1, the way it pans first, turn = angle the scout moved it to }
-- The leader and the enemy they fight are in every shot. Kinds: "duel" (from behind the leader), "side"
-- (from the side, one on each half of the picture) and "party" (from behind, with the allies).
local framing = require("dynamic_battle_camera.framing")

local M = {}
M.__index = M

local ENTER_SECONDS = 0.2        -- combat must last this long before the first shot
local LEAVE_SECONDS = 1.5        -- and be over this long before the camera is given back
local OPENING_SECONDS = 2.0
local MIN_SHOT_SECONDS = 3.0
local SHORT = 0.35               -- the shots between the main ones are this much shorter
local BEHIND, AROUND = { "duel", "party" }, { "duel", "side", "party", "side" }
local HEAVY = 1.6                -- a hit this many times the usual one is a big one
local PUNCH_COOLDOWN = 6
local LOST_SECONDS = 0.8         -- wait for the leader's next target before choosing one for them

function M.new(settings)
  return setmetatable({ settings = settings }, M):reset()
end

function M:reset()
  self.shot, self.combatTime, self.quietTime, self.lostTime = nil, 0, 0, 0
  self.lastAction, self.leader = nil, nil
  self.step, self.usualHit, self.lastHp, self.sincePunch, self.punch = 1, nil, nil, PUNCH_COOLDOWN, false
  return self
end

function M:cut(kind, snapshot, target, hold)
  local side = self.shot and self.shot.side or 1
  if kind ~= "side" then side = framing.side(snapshot, target, side) end
  self.shot, self.hold = { kind = kind, target = target, side = side, age = 0, rest = 0,
                           pan = self.shot and -self.shot.pan or 1 }, hold
end

function M:order() return self.settings.side > 0 and AROUND or BEHIND end

-- Moves on to the next kind of shot in the order; without allies there is no party shot.
function M:advance(snapshot, target, allies)
  local order = self:order()
  repeat self.step = self.step % #order + 1 until allies or order[self.step] ~= "party"
  if order[self.step] == self.shot.kind then return end
  self:cut(order[self.step], snapshot, target, MIN_SHOT_SECONDS)
end

-- Notices when the target takes a much bigger hit than usual.
function M:watchHits(snapshot, target, dt)
  self.sincePunch = self.sincePunch + dt
  local hp
  for _, enemy in ipairs(snapshot.enemies) do if enemy.id == target then hp = enemy.hp end end
  local last = self.lastHp
  self.lastHp = { id = target, hp = hp }
  if not (last and last.id == target and hp and hp < last.hp) then return end
  local hit = last.hp - hp
  if self.usualHit and hit >= HEAVY * self.usualHit and self.sincePunch >= PUNCH_COOLDOWN then
    self.punch, self.sincePunch = true, 0
  end
  self.usualHit = self.usualHit and self.usualHit * 0.8 + hit * 0.2 or hit
end

-- True once for every big hit.
function M:takePunch()
  local punch = self.punch
  self.punch = false
  return punch
end

local function has(list, id)
  for _, a in ipairs(list) do if a.id == id then return true end end
  return false
end

-- The enemy the leader is fighting; between targets, the last one and then the nearest.
function M:pickTarget(snapshot, dt)
  local wanted, current = snapshot.leader.target, self.shot and self.shot.target
  if wanted and has(snapshot.enemies, wanted) then self.lostTime = 0; return wanted end
  if current and has(snapshot.enemies, current) then self.lostTime = 0; return current end
  self.lostTime = self.lostTime + dt
  if current and self.lostTime < LOST_SECONDS then return current end
  return framing.nearest(snapshot.leader, snapshot.enemies).id
end

-- Call once per snapshot. `snapshot` is nil when battle state could not be read, which ends the shot at once.
function M:update(snapshot, dt)
  if not snapshot then self:reset(); return nil end
  if not snapshot.inCombat then
    self.quietTime = self.quietTime + dt
    if self.quietTime >= LEAVE_SECONDS or not self.shot then self:reset() end
    if self.shot then self.shot.age = self.shot.age + dt end
    return self.shot
  end
  self.combatTime, self.quietTime = self.combatTime + dt, 0

  local leader, allies = snapshot.leader, #snapshot.party > 1
  local newLeader = self.leader ~= leader.id
  if newLeader then self.leader, self.lastAction = leader.id, nil end
  local target = self:pickTarget(snapshot, dt)
  local acts = self.lastAction ~= nil and self.lastAction ~= leader.action
    and leader.target ~= nil and has(snapshot.enemies, leader.target)
  self.lastAction = leader.action
  self:watchHits(snapshot, target, dt)

  local shot = self.shot
  if not shot then
    if self.combatTime >= ENTER_SECONDS then
      local kind = allies and not self.settings.intro and "party" or "duel"
      for i, name in ipairs(self:order()) do if name == kind then self.step = i; break end end
      self:cut(kind, snapshot, target, OPENING_SECONDS)
    end
    return self.shot
  end

  shot.rest = shot.target == target and not newLeader and shot.rest + dt or 0
  if newLeader or shot.target ~= target then shot.turn = nil end
  shot.age, shot.target = shot.age + dt, target
  local main = shot.kind == (self.settings.side > 0 and "side" or "duel")
  local longest = math.max(self.hold, self.settings.shotSeconds * (main and 1 or SHORT))
  if shot.kind == "side" and self.settings.side == 0 then
    self.step = 1
    self:cut("duel", snapshot, target, MIN_SHOT_SECONDS)
  elseif shot.age >= longest or (shot.kind == "party" and ((acts and shot.age >= self.hold) or not allies)) then
    self:advance(snapshot, target, allies)
  end
  return self.shot
end

return M
