local vec = require("dynamic_battle_camera.vec")
local director = require("dynamic_battle_camera.director")
local facing = require("dynamic_battle_camera.facing")
local framing = require("dynamic_battle_camera.framing")
local rig = require("dynamic_battle_camera.rig")
local scout = require("dynamic_battle_camera.scout")
local spells = require("dynamic_battle_camera.spells")
local trouble = require("dynamic_battle_camera.trouble")

local M = {}
M.__index = M

local SAMPLE_SECONDS = 0.1
local MAX_STEP = 0.1
local INTRO_WAIT_SECONDS = 2   -- a fight often starts on the run; sweep in once the leader stops, or not at all
local ATTACK = 150             -- the plain attack's action number
local LEADER_DOWN_SECONDS = 6  -- hold the shot this long for the player to pick a new leader

function M.new(observer, camera, settings, log)
  return setmetatable({
    observer = observer, camera = camera, settings = settings, log = log,
    director = director.new(settings), rig = rig.new(), scout = scout.new(),
    spells = spells.new(), trouble = trouble.new(), facing = facing.new(), actions = {},
    sinceSample = SAMPLE_SECONDS, snapshot = nil, shot = nil, status = nil,
    leader = nil, leaderDown = 0, introWait = 0, fov = nil,
  }, M)
end

-- Gives the camera back at once.
function M:standDown()
  local tilt = self.rig.nativeTilt
  local follow = tilt and self.camera:readFollow()
  if follow then self.camera:steer(follow.yaw, tilt) end
  self.camera:release()
  self.rig:reset()
  self.scout:reset()
end

function M:reset()
  self:standDown()
  self.observer:reset()
  self.director:reset()
  self.spells:reset()
  self.trouble:reset()
  self.facing:reset()
  self.trace = nil
  self.snapshot, self.shot, self.sinceSample = nil, nil, SAMPLE_SECONDS
  self.leader, self.leaderDown, self.introWait = nil, 0, 0
end

-- Takes new settings at once, in the middle of a fight too. The director shares the table.
function M:applySettings(settings)
  for key, value in pairs(settings) do self.settings[key] = value end
end

function M:report(reason)
  local snapshot, shot = self.snapshot, self.shot
  local status = reason or (snapshot.inCombat and "combat, " .. #snapshot.enemies .. " engaged" or "exploring")
  if status ~= self.status then self.status = status; self.log(status) end
  if shot and shot ~= self.loggedShot then
    local size = "unknown"
    for _, enemy in ipairs(snapshot.enemies) do
      if enemy.id == shot.target and enemy.height then
        size = string.format("%.1f high, %.1f wide", enemy.height, 2 * enemy.radius)
      end
    end
    self.log(string.format("shot %s, lens %.0f, enemy %s", shot.kind, math.deg(self.fov or 0), size))
  end
  self.loggedShot = shot
end

function M:watchSpells(snapshot, dt)
  local spell, reason = self.spells:update(snapshot, dt, snapshot and self.director:isShortFight(snapshot))
  if spell then
    if not self.settings.spells then reason = "switched off" end
    if not reason and not self.director:showSpell(spell) then reason = "something else is" end
    self.log(string.format("spell on %s, area %d, %s", spell.group, spell.area, reason and "not shown: " .. reason or "shown"))
  end
  if snapshot and snapshot.inCombat then
    self:logActions(snapshot)
    self:traceCast(snapshot.leader, spell ~= nil, dt)
  end
end

-- A huge hit on the leader gets a push in at any time; the rest waits like every special shot in a short fight.
function M:watchTrouble(snapshot, dt)
  local event, hurt = self.trouble:update(snapshot, dt)
  if not self.settings.reactions or not self.shot then return end
  if hurt and self.settings.punch then self.director:punchNow() end
  if event and not self.director:isShortFight(snapshot) and self.director:showTrouble(event) then
    self.trouble:shown(event)
    self.log("in trouble: " .. event.kind)
  end
end

-- One log line per area spell with how the raw cast values changed until the MP was taken.
function M:traceCast(leader, paid, dt)
  local spell, trace = leader.spell, self.trace
  if trace then trace.age = trace.age + dt end
  if spell and spell.area > 0 and not (trace and trace.action == leader.action) then
    trace = { action = leader.action, age = 0, steps = {} }
    self.trace = trace
    self.log(string.format("area spell %d, area %d, cost %d, from %s", leader.action, spell.area, spell.cost, spell.from or "?"))
  end
  if not trace then return end
  if leader.castState and leader.castState ~= trace.last and #trace.steps < 20 then
    trace.last = leader.castState
    trace.steps[#trace.steps + 1] = string.format("%.1f %s", trace.age, leader.castState)
  end
  if paid or not spell then
    if not trace.done then
      self.log(string.format("%s after %.1f s: %s", paid and "paid" or "gone", trace.age, table.concat(trace.steps, ", ")))
    end
    trace.done = true
    if not spell then self.trace = nil end
  end
end

-- After a short fight the player walks on at once, so the camera goes back behind the leader.
function M:watchFacing(snapshot)
  local over = self.director:takeShortFightOver()
  if not snapshot then return end
  local offset = self.facing:update(snapshot.leader)
  if offset then self.log(string.format("facing known, off by %d degrees", math.deg(offset))) end
  if over and self.settings.behind then
    local yaw = self.facing:behind(snapshot.leader)
    if yaw then self.rig:goHome(yaw) end
    self.log("short fight over, " .. (yaw and "going behind the leader" or "facing not known"))
  end
end

-- What the leader and their enemy do besides attacking, to learn which numbers are special moves, and how the
-- source of a chosen command differs from that of a gambit.
function M:logActions(snapshot)
  local target = self.shot and self.shot.target
  local function note(who, actor)
    if self.actions[who] == actor.action then return end
    self.actions[who] = actor.action
    if actor.action == 0xFFFF or actor.action == ATTACK then return end
    local source = actor.source and string.format(", source %X (actor %X)", actor.source, actor.id) or ""
    self.log(string.format("%s action %d, mp %d%s", who, actor.action, actor.mp or 0, source))
  end
  note("leader", snapshot.leader)
  for _, enemy in ipairs(snapshot.enemies) do if enemy.id == target then note("enemy", enemy) end end
end

-- Fights with ordinary enemies are often over in seconds, too short for the opening sweep.
function M:facesLarge()
  for _, enemy in ipairs(self.snapshot.enemies) do
    if enemy.id == self.shot.target then return framing.isLarge(enemy) end
  end
  return false
end

function M:sample()
  local elapsed = self.sinceSample
  self.sinceSample = 0
  local snapshot, reason = self.observer:sample(elapsed)
  if reason == "leader unavailable" and self.shot and self.leaderDown < LEADER_DOWN_SECONDS then
    self.leaderDown = self.leaderDown + elapsed
    return
  end
  self.leaderDown = 0
  self.snapshot = snapshot
  if snapshot then snapshot.cameraYaw = self.rig.heading and self.rig.heading.yaw end
  local before = self.shot
  self.shot = self.director:update(snapshot, elapsed)
  self:watchSpells(snapshot, elapsed)
  self:watchTrouble(snapshot, elapsed)
  self:watchFacing(snapshot)
  if self.director:takePunch() and self.settings.punch then self.rig:punch(math.min(self.settings.intensity, 1)) end
  if not before and self.shot and self.settings.intro and self:facesLarge() then self.introWait = INTRO_WAIT_SECONDS end
  if self.shot then
    local goal = framing.compose(self.shot, snapshot, self.settings, self.fov)
    if goal then
      self.rig:aim(goal)
      self.scout:aim(framing.places(self.shot, snapshot, self.settings, self.fov))
      local before = self.shot.turn
      if not self.shot.spread then self.scout:place(self.shot, goal.angle, elapsed) end
      if self.shot.turn ~= before then self.log(string.format("no room, moving round to %d degrees", self.shot.turn)) end
    end
  end
  self:report(reason)
end

-- Starts the opening sweep when the leader stands still.
function M:stage(native, dt)
  if not self.shot then self.introWait = 0; return end
  if self.introWait > 0 then
    self.introWait = self.introWait - dt
    if self.rig:isFree() then
      self.introWait = 0
      self.rig:sweepIn(native, math.min(self.settings.intensity, 1))
    end
  end
end

function M:frame(dt)
  if self.observer:isPaused() then return end
  dt = vec.clamp(dt, 0, MAX_STEP)

  if self.camera:isFreeCameraOn() then
    self.camera:release()
    self.rig:reset()
    return
  end
  local native = self.camera:isGameplayCamera() and self.camera:readNative()
  if not native then
    self.camera:release()
    self.rig.weight = 0
    return
  end

  self.fov = native.fov
  self.sinceSample = self.sinceSample + dt
  local leader = self.observer:leaderMember()
  local swapped = self.leader ~= nil and leader ~= self.leader
  self.leader = leader
  if swapped or self.sinceSample >= SAMPLE_SECONDS then self:sample() end
  if self.settings.probe then return end
  if swapped and self.shot then self.rig:glide() end

  local engaged = self.shot ~= nil
  local follow = self.camera:readFollow()
  if follow then
    self.rig:trackPlayer(native, follow, dt)
    self:stage(native, dt)
    local yaw, tilt = self.rig:steer(follow, engaged, dt)
    if yaw then self.camera:steer(yaw, tilt) end
  end
  local pose = self.rig:pose(native, engaged, dt, self.camera:blockedAt())
  if pose then
    pose.probe = self.scout:step(native.lookAt, self.camera:probed())
    self.camera:show(pose)
  else
    self.camera:release()
  end
end

return M
