-- Decides which shot to show from battle snapshots. Never touches game memory.
--   shot = { kind, target = enemy id, side = 1 | -1, age, rest = seconds since the last cut or
--            change of target, ranged = made for a leader with a ranged weapon, build = 0 to 1, how far special
--            touches have built up, raise = 0 to 1, how far the camera goes up over a crowd or out of a tight spot, calm = with a large enemy: it hardly drifts, near = the same while a leader with a melee weapon is at their enemy, else 0, opening = the first of a fight, pan = 1 | -1, the way it pans first, turn = angle the scout moved it to }
-- The leader and the enemy they fight are in every shot. Kinds: "duel" (from behind the leader), "side"
-- (from the side, one on each half of the picture), "party" (from behind, with the allies) and "reverse" (from
-- behind the enemy, with the leader facing the camera further away).
local framing = require("dynamic_battle_camera.framing")
local vec = require("dynamic_battle_camera.vec")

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
local RANGED = { "duel", "party", "duel", "side" }  -- a leader with a ranged weapon is mostly filmed from behind
local HEAVY = 1.6                -- a hit this many times the usual one is a big one
local PUNCH_COOLDOWN = 6
local LONG_FIGHT_SECONDS = 10     -- special shots wait until a fight has lasted this long
local SPELL_SECONDS, TARGET_SECONDS = 3.5, 2  -- after it goes off; the effect takes about a second from each target to the next
local CHARGE_SECONDS = 3         -- longest wait for an announced action to go off
local TROUBLE_SECONDS, FRONT_SECONDS = 3, 3.5
local CLOSE_LEAST, CLOSE_FULL_SECONDS = 0.45, 45  -- how far to move in on a casting leader at first, and when all the way
local REVERSE_SECONDS = 30       -- the view from behind the enemy waits until a fight has lasted this long
local REVERSE_NEAR, REVERSE_FAR = 2, 8  -- metres between the leader and the enemy that suit it
local RANGED_REVERSE_FAR, RANGED_SIDE_FAR = 11, 8  -- the same for one with a ranged weapon, and for their side shot
local NEAR_SECONDS = 1.5          -- time constant of moving in on a melee leader at their enemy, and out again
local LEADER_RADIUS, AT_ENEMY, GONE = 0.4, 0.5, 3  -- metres: this far beyond their reach a melee leader is at the enemy, until this far from it
local RANK = { cast = -1, target = 0, party = 1, enemies = 1, ally = 2, front = 3, fallen = 4 }  -- what may take over from what
local FINALE_HP, FINALE_PACE = 0.3, 0.55  -- share of HP left, and how much shorter shots get then
local TOUGH_SECONDS = 30         -- an enemy of ordinary size counts as tough after this long
local CROWD, CROWD_RANGE, CROWD_OVER = 3, 15, 1  -- this many enemies this near the leader make a crowd, until so few are left
local RAISE_FROM, RAISE_FULL = 2, 6      -- the camera goes up over more enemies than this, all the way for this many
local RAISE_TIGHT, RAISE_SECONDS = 0.7, 1.5  -- how far it goes up where walls leave no room, and the time constant of it
local LOST_SECONDS = 0.8         -- wait for the leader's next target before choosing one for them
local KILL_SECONDS = 0.35        -- stay on a beaten enemy this long when the next target is already known
local WHIP_SECONDS = 3           -- the swing to the next enemy waits this long for the leader to stop running
local WHIP_COOLDOWN = 6          -- when enemies fall faster than this, the running shot just follows

function M.new(settings)
  return setmetatable({ settings = settings }, M):reset()
end

function M:reset()
  self.held = false
  self.shot, self.combatTime, self.quietTime, self.lostTime = nil, 0, 0, 0
  self.lastAction, self.leader, self.sinceWhip = nil, nil, WHIP_COOLDOWN
  self.step, self.usualHit, self.lastHp, self.sincePunch, self.punch = 1, nil, nil, PUNCH_COOLDOWN, false
  self.crowd, self.reversed, self.atEnemy, self.nearness = false, false, false, 0
  self.raise = 0
  return self
end

function M:cut(kind, snapshot, target, hold)
  local side = self.shot and self.shot.side or 1
  if not self.shot then
    side = framing.openingSide(snapshot, target) or framing.side(snapshot, target, side)
  elseif kind ~= "side" and kind ~= "reverse" then side = framing.side(snapshot, target, side) end
  self.first = self.shot == nil
  self.shot, self.hold = { kind = kind, target = target, side = side, age = 0, rest = 0,
                           pan = self.shot and -self.shot.pan or 1, base = self.shot and self.shot.base,
                           crowd = self.crowd, ranged = self:isRanged(snapshot, target), build = self:build(), near = self.nearness * self:build(), opening = self.first or nil,
                           raise = self.raise, tight = self.shot and self.shot.tight, calm = self:facesLarge(snapshot, target) }, hold
end

function M:facesLarge(snapshot, target)
  for _, enemy in ipairs(snapshot.enemies) do if enemy.id == target then return framing.isLarge(enemy) end end
  return false
end

-- Whether the fight is still too young for special shots. One with a large enemy never is.
function M:isShortFight(snapshot)
  local target = self.shot and self.shot.target
  for _, enemy in ipairs(snapshot.enemies) do
    if enemy.id == target and framing.isLarge(enemy) then return false end
  end
  return self.combatTime < LONG_FIGHT_SECONDS
end

-- Opens the running shot up to everyone an action of the leader's reaches, for a moment. `spell` comes from
-- spells.lua, first when the action is about to go off and again when it does.
function M:showSpell(spell)
  local running = self.shot and self.shot.spread
  local seconds = spell.group == "target" and TARGET_SECONDS or SPELL_SECONDS
  if spell.early or spell.cancelled then
    if not (running and running.waiting) then return false end
    running.waiting, running.left = nil, spell.cancelled and 0 or seconds
    return not spell.cancelled
  end
  return self:interrupt({ group = spell.group, target = spell.target, at = spell.at, area = spell.area, waiting = not spell.off or nil,
                          left = spell.off and seconds or CHARGE_SECONDS })
end

-- Moves in on the leader while they charge a spell, further the longer the fight has lasted. Returns whether it does.
function M:showCast()
  -- The leader is far away in the shot from behind the enemy. Among many enemies or beside a large one there is no
  -- room to move in.
  if self.shot and (self.shot.kind == "reverse" or self.shot.crowd or self.shot.calm) then return false end
  return self:interrupt({ group = "cast", left = CHARGE_SECONDS + 1, strength = self:strength() })
end

-- The same, and nothing at all while the fight is young.
function M:build() return self.combatTime >= LONG_FIGHT_SECONDS and self:strength() or 0 end

-- How strong an effect that builds up over a long fight is.
function M:strength()
  return vec.mix(CLOSE_LEAST, 1, vec.clamp((self.combatTime - LONG_FIGHT_SECONDS) / (CLOSE_FULL_SECONDS - LONG_FIGHT_SECONDS), 0, 1))
end

function M:endCast()
  local running = self.shot and self.shot.spread
  if running and running.group == "cast" then running.left = 0 end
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
  local again = running and running.group == "target" and spread.group == "target"
  if not self.shot or running and not again and RANK[running.group] >= RANK[spread.group] then return false end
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

local function find(list, id)
  for _, a in ipairs(list) do if a.id == id then return a end end
end

local function apart(a, b)
  local x, z = a.position.x - b.position.x, a.position.z - b.position.z
  return math.sqrt(x * x + z * z)
end

-- Whether the shots for a ranged weapon suit the fight. A crowd and a large enemy need their own.
function M:isRanged(snapshot, target)
  local enemy = find(snapshot.enemies, target)
  return self.settings.weaponShots and self.settings.side > 0 and snapshot.leader.ranged == true and not self.crowd
    and enemy ~= nil and not framing.isLarge(enemy)
end

-- Whether a leader with a melee weapon is at their enemy. A step back from it does not end that.
function M:watchReach(snapshot, target, dt)
  local leader, enemy = snapshot.leader, find(snapshot.enemies, target)
  if self.settings.weaponShots and leader.ranged == false and enemy then
    local gap, reach = apart(leader, enemy) - (enemy.radius or 0.5) - LEADER_RADIUS, leader.reach + AT_ENEMY
    self.atEnemy = gap <= (self.atEnemy and math.max(GONE, reach) or reach)
  else
    self.atEnemy = false
  end
  self.nearness = vec.mix(self.nearness, self.atEnemy and 1 or 0, 1 - math.exp(-dt / NEAR_SECONDS))
end

function M:order(ranged) return ranged and RANGED or self.settings.side > 0 and AROUND or BEHIND end

function M:mainKind(ranged) return self.settings.side > 0 and not ranged and "side" or "duel" end

-- Notices when the leader is among many enemies. The camera then turns as little as it can.
function M:watchCrowd(snapshot, dt)
  local near = 0
  for _, enemy in ipairs(snapshot.enemies) do
    if vec.distance(enemy.position, snapshot.leader.position) <= CROWD_RANGE then near = near + 1 end
  end
  if near >= CROWD then self.crowd = true elseif near <= CROWD_OVER then self.crowd = false end
  local up = self.crowd and vec.clamp((near - RAISE_FROM) / (RAISE_FULL - RAISE_FROM), 0, 1) or 0
  if self.shot and self.shot.tight then up = math.max(up, RAISE_TIGHT) end
  self.raise = vec.mix(self.raise, up, 1 - math.exp(-dt / RAISE_SECONDS))
end

-- Whether the enemy can be filmed from behind: late in a fight, and not one so large that it hides the leader.
function M:canReverse(snapshot, target)
  if self.settings.side == 0 or self.crowd or self.combatTime < REVERSE_SECONDS then return false end
  for _, enemy in ipairs(snapshot.enemies) do
    if enemy.id == target then
      local distance = vec.distance(enemy.position, snapshot.leader.position)
      local far = self:isRanged(snapshot, target) and RANGED_REVERSE_FAR or REVERSE_FAR
      return not framing.isLarge(enemy) and distance >= REVERSE_NEAR and distance <= far
    end
  end
  return false
end

-- Moves on to the next kind of shot in the order; without allies there is no party shot, in a crowd no close one, and
-- no side shot of a ranged leader far from the enemy.
function M:advance(snapshot, target, allies)
  local ranged = self:isRanged(snapshot, target)
  local order = self:order(ranged)
  local tooFar = ranged and apart(snapshot.leader, find(snapshot.enemies, target)) > RANGED_SIDE_FAR
  local kind
  repeat
    self.step = self.step % #order + 1
    kind = order[self.step]
  until (allies or kind ~= "party") and not (self.crowd and self.settings.side > 0 and kind == "duel")
    and not (tooFar and kind == "side")
  if kind == "duel" then  -- late in a fight, every other close shot is one from behind the enemy
    self.reversed = not self.reversed and self:canReverse(snapshot, target)
    if self.reversed then kind = "reverse" end
  end
  if kind == self.shot.kind then return end
  self:cut(kind, snapshot, target, MIN_SHOT_SECONDS)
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

local function has(list, id) return find(list, id) ~= nil end

-- The enemy the leader is fighting; between targets, the last one and then the nearest.
function M:pickTarget(snapshot, dt, newLeader)
  local wanted, current = snapshot.leader.target, self.shot and self.shot.target
  if wanted and not has(snapshot.enemies, wanted) then wanted = nil end
  if current and has(snapshot.enemies, current) then self.lostTime = 0; return wanted or current end
  self.lostTime = self.lostTime + dt
  if current and not (newLeader and wanted) and self.lostTime < (wanted and KILL_SECONDS or LOST_SECONDS) then return current end
  return wanted or framing.nearest(snapshot.leader, snapshot.enemies).id
end

-- Cuts to a kind of shot and goes on from there in the order.
function M:start(kind, snapshot, target, hold)
  for i, name in ipairs(self:order(self:isRanged(snapshot, target))) do if name == kind then self.step = i; break end end
  self:cut(kind, snapshot, target, hold)
end

-- The leader's enemy is beaten and another is left: a fast swing into a new main shot of the next one.
function M:swingTo(snapshot, target)
  if self.settings.side > 0 then
    self:start(self:mainKind(self:isRanged(snapshot, target)), snapshot, target, MIN_SHOT_SECONDS)
    self.shot.side = framing.nearSide(snapshot, target, snapshot.cameraYaw) or self.shot.side
  end
  self.shot.whip, self.sinceWhip = WHIP_SECONDS, 0
end

-- Whether a fight was interrupted by a menu or a scene and may go on after it.
function M:isHeld() return self.held end

-- Call once per snapshot. `snapshot` is nil when battle state could not be read. That takes the shot away at once, but the
-- fight goes on where it was if the same enemy is there on the first snapshot after it.
function M:update(snapshot, dt)
  if not snapshot then
    if self.shot then self.held = true else self:reset() end
    return nil
  end
  if self.held then
    if snapshot.inCombat and find(snapshot.enemies, self.shot.target) then
      self.held, self.shot.spread, self.resumed = false, nil, true
      return self.shot
    end
    self:reset()
  end
  self.resumed = false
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
  local target = self:pickTarget(snapshot, dt, newLeader)
  local acts = self.lastAction ~= nil and self.lastAction ~= leader.action
    and leader.target ~= nil and has(snapshot.enemies, leader.target)
  self.lastAction = leader.action
  self:watchHits(snapshot, target, dt)
  self:watchCrowd(snapshot, dt)
  self:watchReach(snapshot, target, dt)

  local shot = self.shot
  if not shot then
    if self.combatTime >= ENTER_SECONDS then
      local kind = self:mainKind(self:isRanged(snapshot, target))
      if self.settings.side == 0 and allies and not self.settings.intro then kind = "party" end
      self:start(kind, snapshot, target, OPENING_SECONDS)
    end
    return self.shot
  end

  self.sinceWhip = self.sinceWhip + dt
  if shot.whip then shot.whip = shot.whip > dt and shot.whip - dt or nil end
  if self.settings.reactions and not self.crowd and shot.target ~= target and not newLeader and not shot.spread
    and not has(snapshot.enemies, shot.target) and self.sinceWhip >= WHIP_COOLDOWN then
    self:swingTo(snapshot, target)
    shot = self.shot
  end

  shot.rest = shot.target == target and not newLeader and shot.rest + dt or 0
  if newLeader or shot.target ~= target then shot.turn = nil end
  if newLeader then shot.settle = MIN_SHOT_SECONDS end  -- let the camera get to them before the next shot
  shot.age, shot.target, shot.crowd = shot.age + dt, target, self.crowd
  shot.build, shot.raise, shot.calm = self:build(), self.raise, self:facesLarge(snapshot, target)
  shot.near = self.nearness * shot.build
  shot.finale = self:isFinale(snapshot, target)
  if shot.spread then
    shot.spread.left = shot.spread.left - dt
    if shot.spread.left > 0 and not newLeader then return shot end
    shot.spread, shot.settle = nil, MIN_SHOT_SECONDS
  end
  if shot.settle then  -- come back from a special shot before moving on to the next
    shot.settle = shot.settle > dt and shot.settle - dt or nil
    if shot.settle then return shot end
  end
  local main = shot.kind == self:mainKind(shot.ranged)
  local longest = math.max(self.hold, self.settings.shotSeconds * (main and 1 or SHORT))
  if shot.finale then longest = math.max(self.hold, longest * FINALE_PACE) end
  if self.first then longest = math.min(longest, FIRST_SECONDS) end
  -- Among many enemies one shot runs on; only a close one gives way.
  local stays = self.crowd and (self.settings.side == 0 or shot.kind == "side" or shot.kind == "party") and (allies or shot.kind ~= "party")
  if stays then
    self.first = false
  elseif shot.kind == "side" and self.settings.side == 0 then
    self.step = 1
    self:cut("duel", snapshot, target, MIN_SHOT_SECONDS)
  elseif shot.age >= longest or (shot.kind == "party" and ((acts and shot.age >= self.hold) or not allies)) then
    self:advance(snapshot, target, allies)
  end
  return self.shot
end

return M
