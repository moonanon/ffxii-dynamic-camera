-- Moves the camera towards the goals. Direction and height are steered through the game's own follow
-- camera, so the movement controls keep working. The pose is worked out from that direction and height, not
-- from the native position: near a wall the game lifts its camera and looks down on the leader. The lens
-- (pan, push-in, field of view) comes on top, and `clearWalls` keeps the result out of walls.
local vec = require("dynamic_battle_camera.vec")
local followShape = require("dynamic_battle_camera.follow")
local spring = require("dynamic_battle_camera.spring")
local slope = require("dynamic_battle_camera.slope")

local M = {}
M.__index = M

local TAU = 2 * math.pi
local SWING_SECONDS = 0.55       -- time constant of the camera swing
local MAX_SWING = math.rad(130)  -- per second
local START, BRAKE = math.rad(500), math.rad(1200)  -- per second squared: how fast the swing gets going, and stops or turns round
local COAST_SECONDS = 0.15       -- time constant of coming to rest when the leader runs off in the middle of a move
local WHIP, MAX_WHIP = 0.5, math.rad(240)  -- share of the swing's usual time, and its top speed, on the way to the next enemy
local TILT_SECONDS = 0.6
local LENS_SECONDS = 0.4
local BACK_SECONDS = 0.8
local QUICK = 0.55               -- share of the usual time for a goal that asks for it
local ASPECT, KEEP = 16 / 9, 0.9  -- the leader stays within this share of half the picture's width
local GENTLE = 2                 -- how much longer than usual everything takes in the opening of a fight and going home after it
local GENTLE_SWING, GENTLE_START = math.rad(70), math.rad(160)  -- top speed and acceleration of the swing then
local HOME_SECONDS = 4           -- longest wait for the leader to stand still before going behind them
local ENGAGE_SECONDS, LEAVE_SECONDS = 2.4, 1.5  -- from the camera outside battle to the battle camera, and back
local COME_ROUND = {             -- degrees between the leader's way and the view, and how fast the camera then turns, per second
  { 30, 0 }, { 90, 35 }, { 135, 55 }, { 180, 45 },
}
local COME_ROUND_WAIT, COME_ROUND_START = 0.4, math.rad(90)  -- seconds of running before it turns, and how fast it gets going
local AT_CAMERA, HALF_TURN = math.rad(150), math.pi  -- running straight at the camera, it turns this far and then lets be
local HANDS_OFF_SECONDS = 3      -- wait after the player last turned the camera
local RUN_SPEED, RUN_MEMORY = 2.0, 0.6
local MIN_EYE_DISTANCE = 2.2
local REAIM_SECONDS = 0.4        -- turning back to the pair after a wall moved the camera
local JUMP = 1.5                 -- metres in one frame: the camera changed character, nobody runs that fast
local FAR_JUMP = 30              -- and this far it changed place, which is a cut
local PUNCH_IN, PUNCH_HOLD, PUNCH_OUT = 0.12, 0.2, 0.7
local PUNCH_PUSH, PUNCH_FOV = 0.14, 0.10          -- share of the distance, and of the field of view
local INTRO_SECONDS = 1.6
local INTRO_LIFT, INTRO_WIDEN = 2.4, 1.2            -- metres up and out at the top of the sweep
local MIN_REACH, REACH_SECONDS = 1.2, 0.5          -- metres from the leader a wall may push the camera in to, and the way back out
local SNAP_SECONDS = 0.1         -- at the start of a move, while the picture is still where it was, the camera behind it may jump
local WALL = 0.95                -- share of the way below which a wall counts as holding the camera
local COMFORT, WIDEN, WIDEN_SECONDS = 3.4, 1.4, 0.4  -- metres from the leader below which a wall opens the lens, by how much at most
local ASIDE, ASIDE_SECONDS = 0.5, 0.4  -- metres to the side to keep a corner next to the camera out of the picture
local GLIDE_SECONDS, GLIDE_TURN_SECONDS = 0.9, 0.6  -- glide to a new leader, and extra for a half turn

function M.new()
  return setmetatable({}, M):reset()
end

function M:reset()
  self.weight, self.lens, self.goal, self.swing = 0, nil, nil, 0
  self.sinceInput, self.sinceRun, self.lastLook, self.speed = math.huge, math.huge, nil, 0
  self.nativeTilt, self.move, self.shown, self.heading, self.home = nil, nil, nil, nil, nil
  self.tiltSpeed = 0
  self.course, self.runTime, self.turned, self.turnSide = vec.new(0, 0, 0), 0, 0, nil
  self.reach, self.sent, self.punchAge, self.punchSize = 1, nil, nil, 0
  self.widen, self.widenSpeed, self.aside, self.asideSpeed, self.corner = 1, 0, 0, 0, 0
  self.reaim, self.leaving = { yaw = 0, pitch = 0 }, false
  self.fresh, self.straight = false, false
  return self
end

-- The game showed something else in between: starts from its picture again.
function M:cut()
  self.weight, self.lens, self.move, self.shown, self.lastLook, self.speed = 0, nil, nil, nil, nil, 0
  self.course, self.runTime = vec.new(0, 0, 0), 0
  self.reach, self.sent = 1, nil
  self.widen, self.widenSpeed, self.aside, self.asideSpeed, self.corner = 1, 0, 0, 0, 0
  self.fresh, self.straight = true, false
end

-- The first picture after a cut. In a fight the camera is at its place at once: the picture was cut anyway, and the way there
-- from the game's own place can lead through a large enemy.
function M:arrive(engaged)
  if self.fresh and engaged and self.goal then self.weight, self.straight = 1, true end
  self.fresh = false
end

function M:aim(goal) self.goal = goal end

-- After a fight: swings round to `yaw`, unless the player turns the camera or runs first.
function M:goHome(yaw) self.home = { yaw = yaw, left = HOME_SECONDS } end

-- False while the player turns the camera or runs, and shortly after.
function M:isFree() return self.sinceInput >= HANDS_OFF_SECONDS and self.sinceRun >= RUN_MEMORY end

local function wrap(a) return (a + math.pi) % TAU - math.pi end
local function approach(dt, seconds) return 1 - math.exp(-dt / seconds) end

local function springVec(value, speed, goal, dt, seconds)
  local v, s = {}, {}
  for _, axis in ipairs({ "x", "y", "z" }) do v[axis], s[axis] = spring(value[axis], speed[axis], goal[axis], dt, seconds) end
  return vec.new(v.x, v.y, v.z), vec.new(s.x, s.y, s.z)
end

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
  if self.shown then self.move = { from = self.shown, t = 0, age = 0, turn = 0 } end
end

function M:isSnapping() return self.move ~= nil and self.move.age < SNAP_SECONDS end

-- Opens a fight: up from wherever the camera is, then down behind the leader. `size` scales the arc.
function M:sweepIn(native, size)
  self.move = { from = self.shown or toOrbit(native, native.lookAt), t = 0, age = 0, turn = 0, lift = size }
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
    move.age = move.age + dt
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
  if strength > 0 and self.reach < 0.999 and self.goal and self.goal.aim then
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

-- Turns the view sideways until the leader is in the picture.
local function keepInPicture(position, view, leader, fov)
  local to, flat = vec.sub(leader, position), math.sqrt(view.x * view.x + view.z * view.z)
  if to.x * to.x + to.z * to.z < 0.25 or flat < 1e-3 then return view end
  local toLeader = math.atan(to.x, to.z)
  local off, limit = wrap(math.atan(view.x, view.z) - toLeader), math.atan(math.tan(fov / 2) * ASPECT) * KEEP
  if math.abs(off) <= limit then return view end
  local yaw = toLeader + vec.clamp(off, -limit, limit)
  return vec.new(flat * math.sin(yaw), view.y, flat * math.cos(yaw))
end

-- To the right of somebody at `eye` who looks at `pivot`.
function M.rightOf(eye, pivot)
  local x, z = eye.x - pivot.x, eye.z - pivot.z
  local far = math.max(math.sqrt(x * x + z * z), 1e-3)
  return vec.new(z / far, 0, -x / far)
end

-- Metres from the pivot the camera gets before a wall, at the place it wants to be.
function M:free() return self.sent and self.reach * vec.distance(self.sent.wanted, self.sent.pivot) end

-- Pulls the pose in towards its pivot when a wall is in the way: at once, and gently back out.
-- `blocked` is where the wall stopped the pose sent last.
function M:clearWalls(pose, blocked, strength, dt)
  self.eye = pose.position
  self.aside, self.asideSpeed = spring(self.aside, self.asideSpeed, strength > 0 and self.corner * ASIDE or 0, dt, ASIDE_SECONDS)
  if math.abs(self.aside) > 1e-3 then pose.position = vec.add(pose.position, vec.scale(M.rightOf(pose.position, pose.pivot), self.aside)) end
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
  local view = keepInPicture(pose.position, vec.sub(pose.lookAt, pose.position), pose.pivot, pose.fov)
  pose.lookAt = vec.add(pose.position, view)
  local near = strength > 0 and self.reach < WALL and vec.distance(pose.position, pose.pivot) or COMFORT
  self.widen, self.widenSpeed = spring(self.widen, self.widenSpeed, vec.clamp(COMFORT / math.max(near, 0.1), 1, WIDEN), dt, WIDEN_SECONDS)
  pose.widen = self.widen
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
      self.course = vec.lerp(self.course, vec.new(d.x / dt, 0, d.z / dt), approach(dt, 0.15))
    elseif moved < FAR_JUMP then
      self:glide()
    else
      self.move, self.shown = nil, nil
    end
  end
  self.lastLook = native.lookAt
  self.heading = { yaw = follow.yaw, tilt = follow.tilt }
  self.sinceRun = self.speed > RUN_SPEED and 0 or self.sinceRun + dt
  self.runTime = self.sinceRun == 0 and self.runTime + dt or 0
end

local function comeRoundSpeed(degrees)
  local last = COME_ROUND[1]
  for _, point in ipairs(COME_ROUND) do
    if degrees <= point[1] then
      return math.rad(vec.mix(last[2], point[2], (degrees - last[1]) / math.max(point[1] - last[1], 1)))
    end
    last = point
  end
  return math.rad(last[2])
end

-- How fast to turn, in radians per second, to get behind a leader who runs across the picture or towards the camera.
-- Running is relative to the camera, so their way bends along with it. It is a speed and not a goal for that reason:
-- with the stick held still the angle between the two never closes.
function M:comeRound(yaw, dt)
  if self.runTime < COME_ROUND_WAIT or self.sinceInput < HANDS_OFF_SECONDS then
    self.turned, self.turnSide = 0, nil
    return 0
  end
  local off = wrap(math.atan(self.course.x, self.course.z) + math.pi - yaw)
  if math.abs(off) < AT_CAMERA then
    self.turned, self.turnSide = 0, nil
  else
    self.turnSide = self.turnSide or (off >= 0 and 1 or -1)  -- straight at the camera either way round is as good; stay with one
    self.turned = self.turned + math.abs(self.swing) * dt
    if self.turned >= HALF_TURN then return 0 end
  end
  return (self.turnSide or (off >= 0 and 1 or -1)) * comeRoundSpeed(math.deg(math.abs(off)))
end

-- Returns the yaw and tilt to steer to, or nil to leave the follow camera alone. `comeRound`: whether to get behind a
-- running leader outside battle.
function M:steer(follow, engaged, dt, comeRound)
  local free = self:isFree()
  if self.sinceInput == 0 then self.nativeTilt = nil end
  local yaw, tilt = follow.yaw, follow.tilt

  -- When a glide starts, the game's camera is off screen, so it goes straight to its place behind the new leader.
  -- A shot that changes later on is swung to as usual, because the picture is already on its way there.
  if self:isSnapping() and engaged and self.goal and self.goal.yaw and not follow.input then
    self.nativeTilt, self.swing = self.nativeTilt or tilt, 0
    return self.goal.yaw % TAU, vec.clamp(self.goal.tilt, 0, 1)
  end

  if self.straight and engaged and self.goal and self.goal.yaw and self:isFree() then
    self.nativeTilt, self.swing, self.tiltSpeed = self.nativeTilt or tilt, 0, 0
    self.heading = { yaw = self.goal.yaw % TAU, tilt = vec.clamp(self.goal.tilt, 0, 1) }
    return self.heading.yaw, self.heading.tilt
  end

  local home = self.home
  if home then
    home.left = home.left - dt
    local stopped = follow.input or (home.moving and self.sinceRun == 0)
    if engaged or stopped or home.left <= 0 then self.home, home = nil, nil end
  end
  if home and free then home.moving = true end

  local wanted = engaged and self.goal and self.goal.yaw or home and home.yaw
  local round = comeRound and not engaged and not home and self:comeRound(yaw, dt) or 0
  local gentle = engaged and self.goal and self.goal.gentle or not engaged
  if free and wanted then
    local error = wrap(wanted - yaw)
    local whip = engaged and self.goal.whip
    local w = 2 / (SWING_SECONDS * (whip and WHIP or gentle and GENTLE or 1))
    local fastest = whip and MAX_WHIP or gentle and GENTLE_SWING or MAX_SWING
    local pull = w * w * error - 2 * w * self.swing
    local most = (pull * self.swing < 0 and BRAKE or gentle and GENTLE_START or START) / (whip and WHIP or 1)
    self.swing = self.swing + vec.clamp(pull, -most, most) * math.min(dt, 1 / 30)
    self.swing = vec.clamp(self.swing, -fastest, fastest)
    yaw = (yaw + self.swing * dt) % TAU
  elseif round ~= 0 then
    self.swing = self.swing + vec.clamp(round - self.swing, -COME_ROUND_START * dt, COME_ROUND_START * dt)
    yaw = (yaw + self.swing * dt) % TAU
  elseif self.sinceInput > 0 and math.abs(self.swing) > 0.01 then
    self.swing = self.swing * math.exp(-dt / COAST_SECONDS)
    yaw = (yaw + self.swing * dt) % TAU
  else
    self.swing = 0
  end

  if engaged and free and self.goal then
    self.nativeTilt = self.nativeTilt or tilt
    tilt, self.tiltSpeed = spring(tilt, self.tiltSpeed, self.goal.tilt, dt,
                                  TILT_SECONDS * (self.goal.pace or self.goal.quick and QUICK or gentle and GENTLE or 1))
  elseif not engaged and self.nativeTilt then
    tilt, self.tiltSpeed = spring(tilt, self.tiltSpeed, self.nativeTilt, dt, TILT_SECONDS * GENTLE)
    if math.abs(tilt - self.nativeTilt) < 0.005 then self.nativeTilt = nil end
  elseif self.sinceInput > 0 and math.abs(self.tiltSpeed) > 0.005 then
    self.tiltSpeed = self.tiltSpeed * math.exp(-dt / COAST_SECONDS)
    tilt = tilt + self.tiltSpeed * dt
  else
    self.tiltSpeed = 0
  end

  if yaw == follow.yaw and tilt == follow.tilt then return nil end
  return yaw, vec.clamp(tilt, 0, 1)
end

-- From the game's own place, which near a wall is lifted, to where the direction and height put the camera.
-- `lift` metres further up.
function M:base(native, share, lift)
  local up = vec.new(0, lift or 0, 0)
  if not self.heading then return vec.add(native.position, up) end
  return vec.add(vec.lerp(native.position, vec.add(native.lookAt, followShape.offset(self.heading.yaw, self.heading.tilt)), share), up)
end

-- The game's view, moved over the leader's shoulder.
function M:explorePose(native, shoulder, dt, blocked)
  local shift = shoulder.shift
  local pose = { position = vec.add(self:base(native, shoulder.weight, shoulder.lift), shift), lookAt = vec.add(native.lookAt, shift), fov = native.fov }
  return self:clearWalls(self:applyGlide(pose, native.lookAt, dt), blocked, 0, dt)
end

-- The close shot of a talk, from talk.lua. The way there and back is a glide.
function M:talkPose(shot, dt, blocked)
  local pose = { position = shot.position, lookAt = shot.lookAt, fov = shot.fov }
  return self:clearWalls(self:applyGlide(pose, shot.focus, dt), blocked, 0, dt)
end

function M:startTalk(native)
  self.move = { from = self.shown or toOrbit(native, native.lookAt), t = 0, age = 0, turn = 0 }
end

function M:endTalk() self:glide(); self.leaving = self.move ~= nil end

-- Metres to step back from `base` to stay out of the enemy's body. Unlike the rest of a shot this holds while the
-- leader runs, which is when they get close to it.
function M:stepOut(base, behind)
  local body, length = self.goal.body, vec.length(behind)
  if not body or length < 1e-3 then return 0 end
  local from = vec.add(base, self.lens.shift)
  return math.min(followShape.wayOut(from, behind.x / length, behind.z / length, body.centre, body.radius), body.most)
end

-- Returns the pose to display, or nil once the native camera is fully restored. `shoulder` is the camera outside
-- battle from explore.lua, or nil for the game's own; the battle camera grows out of it and goes back to it.
function M:pose(native, engaged, dt, blocked, shoulder)
  local on = engaged and self.goal ~= nil
  self.weight = vec.clamp(self.weight + (on and dt / ENGAGE_SECONDS or -dt / LEAVE_SECONDS), 0, 1)
  if self.weight == 0 and not shoulder and self.leaving and self.move then
    return self:clearWalls(self:applyGlide({ position = native.position, lookAt = native.lookAt, fov = native.fov }, native.lookAt, dt), blocked, 0, dt)
  end
  self.leaving = false
  if self.weight == 0 and shoulder then
    self.lens = nil
    return self:explorePose(native, shoulder, dt, blocked)
  end
  if self.weight == 0 then
    self.lens, self.move, self.shown, self.reach, self.sent = nil, nil, nil, 1, nil
    self.reaim = { yaw = 0, pitch = 0 }
    return nil
  end

  local goal, ease = self.goal, self:isFree() and 1 or 0.25
  local own = goal.own or 0
  local w = self.weight * self.weight * (3 - 2 * self.weight)
  local base = self:base(native, math.max(w, shoulder and shoulder.weight or 0), shoulder and shoulder.lift * (1 - w))
  local forward = vec.sub(native.lookAt, base)
  local behind = vec.new(-forward.x, 0, -forward.z)
  local straight = on and self.straight
  self.straight = false
  if straight then
    local still, ground = vec.new(0, 0, 0), goal.ground or { x = 0, z = 0 }
    self.lens = { pan = still, push = 0, fov = goal.fov, back = 0, shift = vec.scale(goal.shift, ease), ground = vec.new(ground.x, 0, ground.z),
                  speed = { pan = still, push = 0, fov = 0, back = 0, shift = still, ground = still } }
    self.lens.back = math.max(own + (goal.back - own) * ease, self:stepOut(base, behind))
  end
  local stepped = self.lens and self.lens.back * w / math.max(vec.length(behind), 1e-3) or 0
  local eye = vec.add(base, vec.scale(behind, stepped))
  if self.lens then
    eye = vec.add(eye, vec.scale(self.lens.shift, w))
    local up = vec.new(0, slope.lift(self.lens.ground, eye, native.lookAt) * w, 0)
    base, eye = vec.add(base, up), vec.add(eye, up)
    forward = vec.sub(native.lookAt, base)
  end
  local look = goal.track and goal.aim(eye) or goal.look  -- on the way back, only turn as far as keeps the leader in view
  local direction = limitTurn(forward, vec.sub(look, eye), goal.pan * ease)
  local distance = math.max(vec.length(vec.sub(look, eye)), MIN_EYE_DISTANCE)
  local pan = vec.sub(direction, vec.scale(forward, 1 / math.max(vec.length(forward), 1e-3)))

  local lens = self.lens
  if not lens then
    local still = vec.new(0, 0, 0)
    lens = { pan = pan, push = 0, fov = 1, back = 0, shift = still, ground = still,
             speed = { pan = still, push = 0, fov = 0, back = 0, shift = still, ground = still } }
    self.lens = lens
  end
  local pace, speed = goal.pace or goal.quick and QUICK or goal.gentle and GENTLE or 1, lens.speed
  local turning, moving = LENS_SECONDS * pace, BACK_SECONDS * pace
  if straight or self:isSnapping() then lens.pan, speed.pan = pan, vec.new(0, 0, 0)
  else lens.pan, speed.pan = springVec(lens.pan, speed.pan, pan, dt, turning) end
  lens.push, speed.push = spring(lens.push, speed.push, math.min(goal.push * ease * distance, distance - MIN_EYE_DISTANCE), dt, turning)
  lens.fov, speed.fov = spring(lens.fov, speed.fov, goal.fov, dt, turning)
  lens.back, speed.back = spring(lens.back, speed.back, math.max(own + (goal.back - own) * ease, self:stepOut(base, behind)), dt, moving)
  local ground = goal.ground or { x = 0, z = 0 }
  lens.ground, speed.ground = springVec(lens.ground, speed.ground, { x = ground.x, y = 0, z = ground.z }, dt, moving)
  lens.shift, speed.shift = springVec(lens.shift, speed.shift, vec.scale(goal.shift, ease), dt, moving)

  local view = vec.add(vec.scale(forward, 1 / math.max(vec.length(forward), 1e-3)), vec.scale(lens.pan, w))
  view = vec.scale(view, 1 / vec.length(view))
  local punch = self:punchNow(dt) * ease * w
  local push = math.max(lens.push, 0) * w + math.min(PUNCH_PUSH * distance, math.max(distance - MIN_EYE_DISTANCE, 0)) * punch
  local position = vec.add(eye, vec.scale(view, push))
  if shoulder then position = vec.add(position, vec.scale(shoulder.shift, 1 - w)) end
  local fov = native.fov * vec.mix(1, lens.fov, w) * (1 - PUNCH_FOV * punch)
  local pose = self:applyGlide({
    position = position,
    lookAt = vec.add(position, vec.scale(view, math.max(vec.length(forward), 1))),
    fov = fov,
  }, native.lookAt, dt)
  return self:clearWalls(pose, blocked, w * ease, dt)
end

return M
