local vec = require("dynamic_battle_camera.vec")
local director = require("dynamic_battle_camera.director")
local framing = require("dynamic_battle_camera.framing")
local rig = require("dynamic_battle_camera.rig")
local scout = require("dynamic_battle_camera.scout")

local M = {}
M.__index = M

local SAMPLE_SECONDS = 0.1
local MAX_STEP = 0.1
local INTRO_WAIT_SECONDS = 2   -- a fight often starts on the run; sweep in once the leader stops, or not at all
local LEADER_DOWN_SECONDS = 6  -- hold the shot this long for the player to pick a new leader

function M.new(observer, camera, settings, log)
  return setmetatable({
    observer = observer, camera = camera, settings = settings, log = log,
    director = director.new(settings), rig = rig.new(), scout = scout.new(),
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
  local before = self.shot
  self.shot = self.director:update(snapshot, elapsed)
  if self.director:takePunch() and self.settings.punch then self.rig:punch(math.min(self.settings.intensity, 1)) end
  if not before and self.shot and self.settings.intro then self.introWait = INTRO_WAIT_SECONDS end
  if self.shot then
    local goal = framing.compose(self.shot, snapshot, self.settings, self.fov)
    if goal then
      self.rig:aim(goal)
      self.scout:aim(framing.places(self.shot, snapshot, self.settings))
      local before = self.shot.turn
      self.scout:place(self.shot, goal.angle, elapsed)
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
