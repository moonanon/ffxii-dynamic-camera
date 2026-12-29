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
local SHORT_FIGHT_SECONDS, SHORT_LEAVE_SECONDS = 15, 0.7  -- a short fight gives it back sooner, before the leader walks off
local OPENING_SECONDS = 2.0
local FIRST_SECONDS = 9          -- longest for the first shot; most fights are over by then
local MIN_SHOT_SECONDS = 3.0
local SHORT = 0.35               -- the shots between the main ones are this much shorter
local BEHIND, AROUND = { "duel", "party" }, { "duel", "side", "party", "side" }
local HEAVY = 1.6                -- a hit this many times the usual one is a big one
local PUNCH_COOLDOWN = 6
local LONG_FIGHT_SECONDS = 10     -- special shots wait until a fight has lasted this long
local SPELL_SECONDS = 3.5        -- the effect takes about a second from each target to the next
local TROUBLE_SECONDS, FRONT_SECONDS = 3, 3.5
local RANK = { party = 1, enemies = 1, ally = 2, front = 3, fallen = 4 }  -- what may take over from what
local FINALE_HP, FINALE_PACE = 0.3, 0.55  -- share of HP left, and how much shorter shots get then
local TOUGH_SECONDS = 30         -- an enemy of ordinary size counts as tough after this long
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
  if not self.shot then
    side = framing.nearSide(snapshot, target, snapshot.cameraYaw) or framing.side(snapshot, target, side)
  elseif kind ~= "side" then side = framing.side(snapshot, target, side) end
  self.first = self.shot == nil
  self.shot, self.hold = { kind = kind, target = target, side = side, age = 0, rest = 0,
                           pan = self.shot and -self.shot.pan or 1 }, hold
end

-- Whether the fight is still too young for special shots. One with a large enemy never is.
function M:isShortFight(snapshot)
  local target = self.shot and self.shot.target
  for _, enemy in ipairs(snapshot.enemies) do
    if enemy.id == target and framing.isLarge(enemy) then return false end
  end
  return self.combatTime < LONG_FIGHT_SECONDS
end

-- Opens the running shot up to everyone a spell reaches, for a moment. `spell` comes from spells.lua.
function M:showSpell(spell)
  return self:interrupt({ group = spell.group, target = spell.target, area = spell.area, left = SPELL_SECONDS })
end

-- Shows party members in trouble. `event` comes from trouble.lua: a fallen or weak ally gets into the picture with
-- the leader, a weak leader is filmed from the front. Returns whether it is shown.
function M:showTrouble(event)
  local leader = event.kind == "leader"
  if leader and self.settings.side == 0 then return false end
  return self:interrupt({ group = leader and "front" or event.kind, target = event.actor.id, actor = event.actor,
                          left = leader and FRONT_SECONDS or TROUBLE_SECONDS })
end

-- Puts something else in the running shot for a moment, unless it is already showing something as important.
function M:interrupt(spread)
  local running = self.shot and self.shot.spread
  if not self.shot or running and RANK[running.group] >= RANK[spread.group] then return false end
  self.shot.spread = spread
  return true
end

-- Whether a tough enemy is almost beaten: a large one, or one that has lasted a while.
function M:isFinale(snapshot, target)
  if not self.settings.reactions then return false end
  for _, enemy in ipairs(snapshot.enemies) do
    if enemy.id == target and (enemy.maxHp or 0) > 0 and enemy.hp <= FINALE_HP * enemy.maxHp then
      return framing.isLarge(enemy) or self.combatTime >= TOUGH_SECONDS
    end
  end
  return false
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
  self.lastHp = hp and { id = target, hp = hp } or nil
  if not (last and hp and last.id == target and hp < last.hp) then return end
  local hit = last.hp - hp
  if self.usualHit and hit >= HEAVY * self.usualHit and self.sincePunch >= PUNCH_COOLDOWN then
    self.punch, self.sincePunch = true, 0
  end
  self.usualHit = self.usualHit and self.usualHit * 0.8 + hit * 0.2 or hit
end

-- True once after every short fight.
function M:takeShortFightOver()
  local over = self.shortFightOver
  self.shortFightOver = false
  return over
end

-- Asks for a push in, unless there was one a moment ago.
function M:punchNow()
  if self.sincePunch >= PUNCH_COOLDOWN then self.punch, self.sincePunch = true, 0 end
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
    local short = self.combatTime < SHORT_FIGHT_SECONDS
    if self.quietTime >= (short and SHORT_LEAVE_SECONDS or LEAVE_SECONDS) or not self.shot then
      if self.shot then self.shortFightOver = short end
      self:reset()
    end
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
      local kind = self.settings.side > 0 and "side" or allies and not self.settings.intro and "party" or "duel"
      for i, name in ipairs(self:order()) do if name == kind then self.step = i; break end end
      self:cut(kind, snapshot, target, OPENING_SECONDS)
    end
    return self.shot
  end

  shot.rest = shot.target == target and not newLeader and shot.rest + dt or 0
  if newLeader or shot.target ~= target then shot.turn = nil end
  shot.age, shot.target = shot.age + dt, target
  shot.finale = self:isFinale(snapshot, target)
  if shot.spread then
    shot.spread.left = shot.spread.left - dt
    if shot.spread.left <= 0 or newLeader then shot.spread = nil else return shot end
  end
  local main = shot.kind == (self.settings.side > 0 and "side" or "duel")
  local longest = math.max(self.hold, self.settings.shotSeconds * (main and 1 or SHORT))
  if shot.finale then longest = math.max(self.hold, longest * FINALE_PACE) end
  if self.first then longest = math.min(longest, FIRST_SECONDS) end
  if shot.kind == "side" and self.settings.side == 0 then
    self.step = 1
    self:cut("duel", snapshot, target, MIN_SHOT_SECONDS)
  elseif shot.age >= longest or (shot.kind == "party" and ((acts and shot.age >= self.hold) or not allies)) then
    self:advance(snapshot, target, allies)
  end
  return self.shot
end

return M
