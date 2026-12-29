-- Turns a shot into camera goals. "duel" and "party" stand behind the leader, "side" films the leader and the
-- enemy from the side, with one on each half of the picture:
--   yaw    direction from the leader to the camera, for the game's follow camera
--   tilt   0 (low and close) to 1 (high and far), the game's own zoom curve
--   look   point the lens turns towards, push: share of the way the camera moves to it
--   fov    multiplier on the native field of view, pan: widest turn away from the native view
--   back   metres to step back from the native camera, to fit a large or distant enemy
--   shift  how far to move the whole view from the leader towards the enemy
--   angle  where the camera stands, in degrees from straight behind the leader; `shot.turn` overrides it
local vec = require("dynamic_battle_camera.vec")
local follow = require("dynamic_battle_camera.follow")

local M = {}

local CHEST = vec.new(0, 1.1, 0)
local MIN_AXIS = 0.8                   -- closer than this, two actors give no useful direction
local ALLY_RANGE = 15
local MAX_ALLY_TURN = math.rad(30)     -- how far a party shot turns from the enemy towards the allies
local BEHIND = math.rad(110)           -- allies past this are behind the leader, already near the camera
local SIDE_DEADBAND = math.rad(12)
local SWAY_DELAY = 3                   -- seconds the camera rests before it starts to pan
local SWAY_RAMP = 2                    -- and to reach full speed
local SWAY_PERIOD = 18                 -- seconds for one slow pan to one side, the other and back

local DOLLY_DELAY, DOLLY_PERIOD = 1, 14  -- seconds before the slow move in and out starts, and for one of each

local SHOTS = {
  -- `offset`: how far from the middle of the picture the leader stands at least, in degrees.
  duel  = { height = "floor", angle = 30, toTarget = 0.50, push = 0.08, fov = 0.84, pan = 26, offset = 13 },
  side  = { height = "floor", toTarget = 0.50, push = 0.00, fov = 0.92, pan = 30, offset = 0, centre = 0.5 },
  party = { height = "ceiling", angle = 14, toTarget = 0.45, push = 0.00, fov = 1.00, pan = 16 },
}

local LARGE, HUGE = 2.5, 4             -- metres: from LARGE on, the shot opens up to show the enemy's full height
local MAX_BACK, BACK_STEP = 6, 0.25
local SHOWN_HEIGHT = 6                 -- metres; the rest of a giant may leave the picture
local BODY_SHARE = 0.6                 -- how much of the enemy's width has to fit
local MAX_SHIFT = 4                    -- metres
local SIDE_RANGE = 8                   -- farther apart than this, the side shot turns back behind the leader
local ASPECT, SPREAD = 16 / 9, 0.7     -- share of the picture's width the pair may fill
local TALL_PAN = 40
local LEADER_RADIUS, ENEMY_RADIUS = 0.4, 0.5
local GAP = math.rad(2)                -- between the leader and the enemy, seen from behind the leader
local MAX_APART = 65                   -- degrees the camera may go round the leader to get that gap
local PLACES = { 15, 35, 60, 85, 110 } -- degrees to either side, where the camera may stand
local BEHIND_ONLY = 45                 -- and how far round when every shot stays behind the leader
local FILL = 0.9                       -- share of the picture's height the pair may fill
local WAIST = 0.8

local function wrap(a) return (a + math.pi) % (2 * math.pi) - math.pi end

-- Compass direction from a to b, or nil when they are too close together.
local function bearing(a, b)
  local d = vec.sub(b, a)
  if d.x * d.x + d.z * d.z < MIN_AXIS * MIN_AXIS then return nil end
  return math.atan(d.x, d.z)
end

local function find(list, id)
  for _, a in ipairs(list) do if a.id == id then return a end end
end

function M.nearest(from, list)
  local best, distance
  for _, a in ipairs(list) do
    local d = vec.distance(from.position, a.position)
    if not best or d < distance then best, distance = a, d end
  end
  return best
end

local function alliesCentre(snapshot)
  local leader, sum, count = snapshot.leader, vec.new(0, 0, 0), 0
  for _, a in ipairs(snapshot.party) do
    if a.id ~= leader.id and vec.distance(a.position, leader.position) <= ALLY_RANGE then
      sum, count = vec.add(sum, a.position), count + 1
    end
  end
  return count > 0 and vec.scale(sum, 1 / count) or nil
end

-- Angle at the leader from the enemy to the allies, or nil when they have no clear direction.
local function allyAngle(snapshot, target)
  local centre = alliesCentre(snapshot)
  local toAllies = centre and bearing(snapshot.leader.position, centre)
  local toTarget = bearing(snapshot.leader.position, target.position)
  return toAllies and toTarget and wrap(toAllies - toTarget) or nil
end

-- The side that puts the allies on the open part of the picture, or `current` when it makes no difference.
function M.side(snapshot, targetId, current)
  local target = find(snapshot.enemies, targetId)
  local angle = target and allyAngle(snapshot, target)
  if not angle or math.abs(angle) < SIDE_DEADBAND or math.abs(angle) > BEHIND then return current end
  return angle > 0 and 1 or -1
end

local function heading(from, to) return math.atan(to.x - from.x, to.z - from.z) end
local function flat(a, b) return math.sqrt((a.x - b.x) ^ 2 + (a.z - b.z) ^ 2) end

-- Half the angle a body takes up, seen from `eye`.
local function halfWidth(eye, p, radius) return math.asin(math.min(radius / math.max(flat(eye, p), 1e-3), 1)) end

-- Steps back until the pair fits: from side to side, and for a tall enemy from head to foot. `stand` tells
-- where the camera is, `share` runs from 0 (not tall) to 1. Returns the steps for each, and the height to
-- look at `look` with to see a tall enemy.
local function fit(stand, leader, target, look, share, fov)
  local half = fov / 2 * FILL
  local wide = 2 * math.atan(math.tan(fov / 2) * ASPECT) * SPREAD
  local radius, there = target.radius or ENEMY_RADIUS, target.position
  local extra = radius > ENEMY_RADIUS and BODY_SHARE or 0
  local function step(fits)
    local back = 0
    while back < MAX_BACK and not fits(stand(back)) do back = back + BACK_STEP end
    return back
  end
  local function edges(eye)
    return math.atan(leader.y + WAIST - eye.y, flat(eye, leader)),
           math.atan(there.y + math.min(target.height or 0, SHOWN_HEIGHT) - eye.y, flat(eye, there))
  end

  local spread = step(function(eye)
    return math.abs(wrap(heading(eye, there) - heading(eye, leader))) + extra * halfWidth(eye, there, radius) <= wide
  end)
  if share == 0 then return spread, 0 end
  local tall = step(function(eye)
    local low, top = edges(eye)
    return top - low <= 2 * half
  end)
  local eye = stand(math.max(spread, tall * share))
  local low, top = edges(eye)
  return spread, tall, eye.y + math.tan(math.min((low + top) / 2, low + half)) * flat(eye, look)
end

-- Where to look from `eye` so that the leader stands at least `offset` radians off the middle, on the side
-- away from the enemy.
local function offCentre(eye, leader, target, look, offset, side)
  local toLeader = math.atan(leader.x - eye.x, leader.z - eye.z)
  local between = wrap(math.atan(target.x - eye.x, target.z - eye.z) - toLeader)
  local turn = math.max(math.abs(between) / 2, offset) * (math.abs(between) < 0.02 and side or (between > 0 and 1 or -1))
  local distance = math.sqrt((look.x - eye.x) ^ 2 + (look.z - eye.z) ^ 2)
  return vec.new(eye.x + distance * math.sin(toLeader + turn), look.y, eye.z + distance * math.cos(toLeader + turn))
end

-- Where a shot's camera stands at `angle` degrees from straight behind the leader.
local function layout(shot, leader, target, settings, turn, angle, sway)
  local s, apart = SHOTS[shot.kind], vec.sub(target.position, leader)
  local distance = math.sqrt(apart.x * apart.x + apart.z * apart.z)
  local toTarget, yaw = bearing(leader, target.position), nil
  if toTarget then yaw = toTarget + math.pi + turn + math.rad(angle + sway) end
  local shift = vec.new(0, 0, 0)
  if s.centre then
    shift = vec.scale(vec.new(apart.x, 0, apart.z), math.min(s.centre, MAX_SHIFT / math.max(distance, 1e-3)))
  end
  local tilt, direction = settings[s.height], yaw or shot.yaw or 0
  local centre = vec.add(vec.add(leader, shift), vec.new(0, follow.FOCUS, 0))
  local function stand(back) return vec.add(centre, follow.offset(direction, tilt, back)) end
  return { yaw = yaw, tilt = tilt, shift = shift, stand = stand }
end

-- From behind, goes round until the leader no longer stands in front of the enemy.
local function clearOfLeader(shot, leader, target, settings, turn, angle)
  local limit = math.min(settings.side > 0 and MAX_APART or BEHIND_ONLY, 90)
  while angle < limit do
    local eye = layout(shot, leader, target, settings, turn, shot.side * angle, 0).stand(0)
    local between = math.abs(wrap(heading(eye, target.position) - heading(eye, leader)))
    if between >= halfWidth(eye, leader, LEADER_RADIUS) + halfWidth(eye, target.position, target.radius or ENEMY_RADIUS) + GAP then
      return angle
    end
    angle = angle + 1
  end
  return angle
end

-- The places the camera could film this shot from, for the scout to check.
function M.places(shot, snapshot, settings)
  local leader, target = snapshot.leader.position, find(snapshot.enemies, shot.target)
  local list = {}
  if not target or not bearing(leader, target.position) then return list end
  for _, side in ipairs({ -1, 1 }) do
    for _, angle in ipairs(PLACES) do
      if settings.side > 0 or angle <= BEHIND_ONLY then
        list[#list + 1] = { angle = side * angle, eye = layout(shot, leader, target, settings, 0, side * angle, 0).stand(0) }
      end
    end
  end
  return list
end

-- Returns nil when the target is gone; the caller keeps the previous goals. `fov` is the native one.
function M.compose(shot, snapshot, settings, fov)
  local intensity = settings.intensity
  local s, leader, target = SHOTS[shot.kind], snapshot.leader.position, find(snapshot.enemies, shot.target)
  if not target then return nil end

  local look = vec.lerp(leader, target.position, s.toTarget)
  local turn = 0
  if shot.kind == "party" then
    local angle = allyAngle(snapshot, target)
    if angle and math.abs(angle) <= BEHIND then
      if not shot.turn then turn = vec.clamp(angle / 2, -MAX_ALLY_TURN, MAX_ALLY_TURN) end
      look = vec.lerp(look, alliesCentre(snapshot), 0.35)
    end
  end
  look = vec.add(look, CHEST)

  local angle = shot.turn
  if not angle and shot.kind == "side" then
    angle = shot.side * settings.side * math.min(SIDE_RANGE / math.max(flat(target.position, leader), 1e-3), 1)
  elseif not angle then
    angle = shot.side * clearOfLeader(shot, leader, target, settings, turn, s.angle)
  end
  local t = math.max(shot.rest - SWAY_DELAY, 0)
  local sway = shot.pan * settings.sway * math.min(t / SWAY_RAMP, 1) * math.sin(2 * math.pi * t / SWAY_PERIOD)
  local place = layout(shot, leader, target, settings, turn, angle, sway)
  if place.yaw then shot.yaw = place.yaw end

  local tight = 1 + (s.fov - 1) * intensity
  fov = fov or 0.8
  local lens = math.min(fov, math.rad(settings.lens)) / fov  -- never wider than the battle lens
  local share = vec.clamp(((target.height or 0) - LARGE) / (HUGE - LARGE), 0, 1)
  local spread, tall, lookHeight = fit(place.stand, leader, target, look, share, fov * lens)
  local back = math.max(shot.kind == "side" and spread or 0, tall * share * math.min(intensity, 1))
  local dolly = settings.dolly * shot.pan * -math.sin(2 * math.pi * math.max(shot.age - DOLLY_DELAY, 0) / DOLLY_PERIOD)
  if dolly < 0 and back > 0 then dolly = -dolly end  -- already as close as the pair allows
  back = back + dolly
  if share > 0 then look = vec.new(look.x, vec.mix(look.y, lookHeight, share), look.z) end
  if s.offset then
    look = offCentre(place.stand(back), leader, target.position, look, math.rad(s.offset) * math.min(intensity, 1), shot.side)
  end
  return {
    yaw = place.yaw,
    tilt = place.tilt,
    angle = angle,
    look = look,
    push = s.push * intensity * (1 - share),
    fov = lens * vec.mix(tight, 1, share),
    pan = math.rad(vec.mix(s.pan, TALL_PAN, share)) * intensity,
    back = back,
    shift = place.shift,
  }
end

return M
