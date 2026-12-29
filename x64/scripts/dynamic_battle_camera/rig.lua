-- Moves the camera towards the goals. Direction and height are steered through the game's own follow
-- camera, so the movement controls keep working. The pose is worked out from that direction and height, not
-- from the native position: near a wall the game lifts its camera and looks down on the leader. The lens
-- (pan, push-in, field of view) comes on top, and `clearWalls` keeps the result out of walls.
local vec = require("dynamic_battle_camera.vec")
local followShape = require("dynamic_battle_camera.follow")

local M = {}
M.__index = M

local TAU = 2 * math.pi
local SWING_SECONDS = 0.55       -- time constant of the camera swing
local MAX_SWING = math.rad(130)  -- per second
local TILT_SECONDS = 0.6
local LENS_SECONDS = 0.4
local BACK_SECONDS = 0.8
local QUICK = 0.55               -- share of the usual time for a goal that asks for it
local HOME_SECONDS = 4           -- longest wait for the leader to stand still before going behind them
local ENGAGE_SECONDS = 0.8
local HANDS_OFF_SECONDS = 3      -- wait after the player last turned the camera
local RUN_SPEED, RUN_MEMORY = 2.0, 0.6
local MIN_EYE_DISTANCE = 2.2
local REAIM_SECONDS = 0.4        -- turning back to the pair after a wall moved the camera
local JUMP = 1.5                 -- metres in one frame: the camera changed character, nobody runs that fast
local PUNCH_IN, PUNCH_HOLD, PUNCH_OUT = 0.12, 0.2, 0.7
local PUNCH_PUSH, PUNCH_FOV = 0.14, 0.10          -- share of the distance, and of the field of view
local INTRO_SECONDS = 1.6
local INTRO_LIFT, INTRO_WIDEN = 2.4, 1.2            -- metres up and out at the top of the sweep
local MIN_REACH, REACH_SECONDS = 1.2, 0.5          -- metres from the leader a wall may push the camera in to, and the way back out
local GLIDE_SECONDS, GLIDE_TURN_SECONDS = 0.9, 0.6  -- glide to a new leader, and extra for a half turn

function M.new()
  return setmetatable({}, M):reset()
end

function M:reset()
  self.weight, self.lens, self.goal, self.swing = 0, nil, nil, 0
  self.sinceInput, self.sinceRun, self.lastLook, self.speed = math.huge, math.huge, nil, 0
  self.nativeTilt, self.move, self.shown, self.heading, self.home = nil, nil, nil, nil, nil
  self.reach, self.sent, self.punchAge, self.punchSize = 1, nil, nil, 0
  self.reaim = { yaw = 0, pitch = 0 }
  return self
end

function M:aim(goal) self.goal = goal end

-- After a fight: swings round to `yaw`, unless the player turns the camera or runs first.
function M:goHome(yaw) self.home = { yaw = yaw, left = HOME_SECONDS } end

-- False while the player turns the camera or runs, and shortly after.
function M:isFree() return self.sinceInput >= HANDS_OFF_SECONDS and self.sinceRun >= RUN_MEMORY end

local function wrap(a) return (a + math.pi) % TAU - math.pi end
local function approach(dt, seconds) return 1 - math.exp(-dt / seconds) end

-- A pose as seen from the character it follows, so that blending two of them travels around the characters
-- rather than through them.
local function toOrbit(pose, focus)
  local offset, view = vec.sub(pose.position, focus), vec.sub(pose.lookAt, pose.position)
  local reach = math.max(vec.length(view), 1e-3)
  local yaw = math.atan(offset.x, offset.z)
  return { focus = focus, yaw = yaw, radius = math.sqrt(offset.x * offset.x + offset.z * offset.z), height = offset.y,
           pan = wrap(math.atan(view.x, view.z) - yaw - math.pi),
           pitch = math.asin(vec.clamp(view.y / reach, -1, 1)), reach = reach, fov = pose.fov }
end

local function toPose(o)
  local position = vec.add(o.focus, vec.new(o.radius * math.sin(o.yaw), o.height, o.radius * math.cos(o.yaw)))
  local heading, flat = o.yaw + math.pi + o.pan, math.cos(o.pitch)
  local view = vec.new(flat * math.sin(heading), math.sin(o.pitch), flat * math.cos(heading))
  return { position = position, lookAt = vec.add(position, vec.scale(view, o.reach)), fov = o.fov }
end

-- Turns `wanted` back towards `forward` until the angle between them is at most `limit`.
local function limitTurn(forward, wanted, limit)
  local fl, wl = vec.length(forward), vec.length(wanted)
  if fl < 1e-3 or wl < 1e-3 then return forward end
  local f, w = vec.scale(forward, 1 / fl), vec.scale(wanted, 1 / wl)
  local angle = math.acos(vec.clamp(f.x * w.x + f.y * w.y + f.z * w.z, -1, 1))
  if angle <= limit then return w end
  if angle > math.pi - 0.05 then return f end
  local t = limit / angle
  local a, b = math.sin((1 - t) * angle) / math.sin(angle), math.sin(t * angle) / math.sin(angle)
  return vec.add(vec.scale(f, a), vec.scale(w, b))
end

-- Travels from the pose on screen to the new leader's, turning the shorter way, instead of cutting.
function M:glide()
  if self.shown then self.move = { from = self.shown, t = 0, turn = 0 } end
end

-- Opens a fight: up from wherever the camera is, then down behind the leader. `size` scales the arc.
function M:sweepIn(native, size)
  self.move = { from = self.shown or toOrbit(native, native.lookAt), t = 0, turn = 0, lift = size }
end

-- A quick push towards the action and back.
function M:punch(size) self.punchAge, self.punchSize = 0, size end

function M:punchNow(dt)
  local age = self.punchAge
  if not age then return 0 end
  self.punchAge = age + dt
  local t
  if age < PUNCH_IN then t = age / PUNCH_IN
  elseif age < PUNCH_IN + PUNCH_HOLD then t = 1
  else t = 1 - (age - PUNCH_IN - PUNCH_HOLD) / PUNCH_OUT end
  if t < 0 then self.punchAge = nil; return 0 end
  return self.punchSize * t * t * (3 - 2 * t)
end

-- 0 at both ends of a move, 1 a little before the middle.
local function arc(t)
  local p = t ^ 0.75
  return 16 * p * p * (1 - p) * (1 - p)
end

function M:applyGlide(pose, focus, dt)
  local to, move = toOrbit(pose, focus), self.move
  if move then
    local from = move.from
    -- Staying near the previous turn keeps the direction once chosen, even around a half turn.
    move.turn = move.turn + wrap(to.yaw - from.yaw - move.turn)
    local seconds = move.lift and INTRO_SECONDS or GLIDE_SECONDS
    move.t = move.t + dt / (seconds + GLIDE_TURN_SECONDS * math.min(math.abs(move.turn) / math.pi, 1))
    if move.t >= 1 then
      self.move = nil
    else
      local t = move.t * move.t * (3 - 2 * move.t)
      to = { focus = vec.lerp(from.focus, focus, t), yaw = from.yaw + move.turn * t }
      local goal = toOrbit(pose, focus)
      for _, key in ipairs({ "radius", "height", "pan", "pitch", "reach", "fov" }) do
        to[key] = vec.mix(from[key], goal[key], t)
      end
      if move.lift then
        local up = arc(move.t) * move.lift
        to.height, to.radius = to.height + up * INTRO_LIFT, to.radius + up * INTRO_WIDEN
        to.pitch = to.pitch - math.atan(up * INTRO_LIFT, math.max(to.radius, 1))
      end
    end
  end
  self.shown = to
  local shown = move and toPose(to) or pose
  shown.pivot = to.focus
  return shown
end

local function angles(from, to)
  local d = vec.sub(to, from)
  return math.atan(d.x, d.z), math.atan(d.y, math.sqrt(d.x * d.x + d.z * d.z))
end

-- From closer in, the same direction no longer shows both the leader and the enemy: turns the pose by as much
-- as the shot's aim differs between the two places. `strength` 0 leaves it alone.
function M:aimAgain(pose, strength, dt)
  local yaw, pitch = 0, 0
  if self.reach < 0.999 and self.goal and self.goal.aim then
    local yaw0, pitch0 = angles(pose.wanted, self.goal.aim(pose.wanted))
    local yaw1, pitch1 = angles(pose.position, self.goal.aim(pose.position))
    yaw, pitch = wrap(yaw1 - yaw0) * strength, (pitch1 - pitch0) * strength
  end
  local turn, a = self.reaim, approach(dt, REAIM_SECONDS)
  turn.yaw, turn.pitch = vec.mix(turn.yaw, yaw, a), vec.mix(turn.pitch, pitch, a)
  local reach, viewYaw, viewPitch = vec.distance(pose.position, pose.lookAt), angles(pose.position, pose.lookAt)
  viewYaw, viewPitch = viewYaw + turn.yaw, vec.clamp(viewPitch + turn.pitch, -1.4, 1.4)
  local flat = reach * math.cos(viewPitch)
  pose.lookAt = vec.add(pose.position, vec.new(flat * math.sin(viewYaw), reach * math.sin(viewPitch), flat * math.cos(viewYaw)))
end

-- Pulls the pose in towards its pivot when a wall is in the way: at once, and gently back out.
-- `blocked` is where the wall stopped the pose sent last.
function M:clearWalls(pose, blocked, strength, dt)
  local sent, allowed = self.sent, 1
  if blocked and sent then
    local way = math.max(vec.distance(sent.wanted, sent.pivot), MIN_REACH)
    allowed = vec.clamp(vec.distance(blocked, sent.pivot) / way, MIN_REACH / way, 1)
  end
  self.reach = allowed < self.reach and allowed or vec.mix(self.reach, allowed, approach(dt, REACH_SECONDS))
  pose.wanted = pose.position
  local shift = vec.scale(vec.sub(pose.pivot, pose.position), 1 - self.reach)
  pose.position, pose.lookAt = vec.add(pose.position, shift), vec.add(pose.lookAt, shift)
  self:aimAgain(pose, strength, dt)
  self.sent = pose
  return pose
end

function M:trackPlayer(native, follow, dt)
  self.sinceInput = follow.input and 0 or self.sinceInput + dt
  if self.lastLook and dt > 0 then
    local d = vec.sub(native.lookAt, self.lastLook)
    local moved = math.sqrt(d.x * d.x + d.z * d.z)
    if moved < JUMP then
      self.speed = vec.mix(self.speed, moved / dt, approach(dt, 0.15))
    else
      self:glide()
    end
  end
  self.lastLook = native.lookAt
  self.heading = { yaw = follow.yaw, tilt = follow.tilt }
  self.sinceRun = self.speed > RUN_SPEED and 0 or self.sinceRun + dt
end

-- Returns the yaw and tilt to steer to, or nil to leave the follow camera alone.
function M:steer(follow, engaged, dt)
  local free = self:isFree()
  if self.sinceInput == 0 then self.nativeTilt = nil end
  local yaw, tilt = follow.yaw, follow.tilt

  -- During a glide the game's camera is off screen, so it goes straight to its place behind the new leader.
  if self.move and engaged and self.goal and self.goal.yaw and not follow.input then
    self.nativeTilt, self.swing = self.nativeTilt or tilt, 0
    return self.goal.yaw % TAU, vec.clamp(self.goal.tilt, 0, 1)
  end

  local home = self.home
  if home then
    home.left = home.left - dt
    local stopped = follow.input or (home.moving and self.sinceRun == 0)
    if engaged or stopped or home.left <= 0 then self.home, home = nil, nil end
  end
  if home and free then home.moving = true end

  local wanted = engaged and self.goal and self.goal.yaw or home and home.yaw
  if free and wanted then
    local error = wrap(wanted - yaw)
    local w = 2 / SWING_SECONDS
    self.swing = self.swing + (w * w * error - 2 * w * self.swing) * math.min(dt, 1 / 30)
    self.swing = vec.clamp(self.swing, -MAX_SWING, MAX_SWING)
    yaw = (yaw + self.swing * dt) % TAU
  else
    self.swing = 0
  end

  if engaged and free and self.goal then
    self.nativeTilt = self.nativeTilt or tilt
    tilt = vec.mix(tilt, self.goal.tilt, approach(dt, TILT_SECONDS * (self.goal.quick and QUICK or 1)))
  elseif not engaged and self.nativeTilt then
    tilt = vec.mix(tilt, self.nativeTilt, approach(dt, TILT_SECONDS))
    if math.abs(tilt - self.nativeTilt) < 0.005 then self.nativeTilt = nil end
  end

  if yaw == follow.yaw and tilt == follow.tilt then return nil end
  return yaw, vec.clamp(tilt, 0, 1)
end

-- Returns the pose to display, or nil once the native camera is fully restored.
function M:pose(native, engaged, dt, blocked)
  local step = dt / ENGAGE_SECONDS
  local on = engaged and self.goal ~= nil
  self.weight = vec.clamp(self.weight + (on and step or -step), 0, 1)
  if self.weight == 0 then
    self.lens, self.move, self.shown, self.reach, self.sent = nil, nil, nil, 1, nil
    self.reaim = { yaw = 0, pitch = 0 }
    return nil
  end

  local goal, ease = self.goal, self:isFree() and 1 or 0.25
  local w = self.weight * self.weight * (3 - 2 * self.weight)
  local base = native.position
  if self.heading then
    base = vec.lerp(base, vec.add(native.lookAt, followShape.offset(self.heading.yaw, self.heading.tilt)), w)
  end
  local forward = vec.sub(native.lookAt, base)
  local behind = vec.new(-forward.x, 0, -forward.z)
  local stepped = self.lens and self.lens.back * w / math.max(vec.length(behind), 1e-3) or 0
  local eye = vec.add(base, vec.scale(behind, stepped))
  if self.lens then eye = vec.add(eye, vec.scale(self.lens.shift, w)) end
  local direction = limitTurn(forward, vec.sub(goal.look, eye), goal.pan * ease)
  local distance = math.max(vec.length(vec.sub(goal.look, eye)), MIN_EYE_DISTANCE)
  local pan = vec.sub(direction, vec.scale(forward, 1 / math.max(vec.length(forward), 1e-3)))

  local lens = self.lens
  if not lens then
    lens = { pan = pan, push = 0, fov = 1, back = 0, shift = vec.new(0, 0, 0) }
    self.lens = lens
  end
  local pace = goal.quick and QUICK or 1
  local a = approach(dt, LENS_SECONDS * pace)
  lens.pan = self.move and pan or vec.lerp(lens.pan, pan, a)
  lens.push = vec.mix(lens.push, math.min(goal.push * ease * distance, distance - MIN_EYE_DISTANCE), a)
  lens.fov = vec.mix(lens.fov, goal.fov, a)
  local slow = approach(dt, BACK_SECONDS * pace)
  lens.back = vec.mix(lens.back, goal.back * ease, slow)
  lens.shift = vec.lerp(lens.shift, vec.scale(goal.shift, ease), slow)

  local view = vec.add(vec.scale(forward, 1 / math.max(vec.length(forward), 1e-3)), vec.scale(lens.pan, w))
  view = vec.scale(view, 1 / vec.length(view))
  local punch = self:punchNow(dt) * ease * w
  local push = math.max(lens.push, 0) * w + math.min(PUNCH_PUSH * distance, math.max(distance - MIN_EYE_DISTANCE, 0)) * punch
  local position = vec.add(eye, vec.scale(view, push))
  local pose = self:applyGlide({
    position = position,
    lookAt = vec.add(position, vec.scale(view, math.max(vec.length(forward), 1))),
    fov = native.fov * vec.mix(1, lens.fov, w) * (1 - PUNCH_FOV * punch),
  }, native.lookAt, dt)
  return self:clearWalls(pose, blocked, w * ease, dt)
end

return M
