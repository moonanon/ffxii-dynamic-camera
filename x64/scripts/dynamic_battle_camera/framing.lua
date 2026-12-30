-- Turns a shot into camera goals. "duel" and "party" stand behind the leader, "side" films the leader and the
-- enemy from the side, with one on each half of the picture, "reverse" does so from behind the enemy:
--   yaw    direction from the leader to the camera, for the game's follow camera
--   tilt   0 (low and close) to 1 (high and far), the game's own zoom curve
--   look   point the lens turns towards, push: share of the way the camera moves to it
--   fov    multiplier on the native field of view, pan: widest turn away from the native view
--   back   metres to step back from the native camera, to fit a large or distant enemy
--   shift  how far to move the whole view from the leader towards the enemy
--   angle  where the camera stands, in degrees from straight behind the leader; `shot.turn` overrides it
--   ground how steep the ground is, from slope.lua: uphill of the leader the camera goes up as much
--   aim    the look point for a camera that a wall moved somewhere else: aim(eye)
local vec = require("dynamic_battle_camera.vec")
local follow = require("dynamic_battle_camera.follow")
local slope = require("dynamic_battle_camera.slope")
local stature = require("dynamic_battle_camera.stature")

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
  reverse = { height = "floor", angle = 130, toTarget = 0.50, push = 0.00, fov = 0.92, pan = 30, offset = 0, centre = 0.5 },
  party = { height = "ceiling", angle = 14, toTarget = 0.45, push = 0.00, fov = 1.00, pan = 16 },
}

local WIDE_BODY, BODY_GAP = 2, 1       -- metres: around an enemy with this radius the camera stays this far outside it
local MAX_OUT = 9                      -- and steps back at most this far for it
local GIANT, GIANT_FULL = 1.8, 2.5     -- radius from which a leader close to the enemy is filmed more from behind, and fully so
local REACH, REACH_RAMP = 5, 3         -- metres outside the body where that starts, and over which it grows
local GIANT_ANGLE = 40                 -- degrees from behind the leader then: further round, the head and neck cover them
local LARGE, HUGE = 2.5, 4             -- metres: from LARGE on, the shot opens up to show the enemy's full height
local MAX_BACK, BACK_STEP = 6, 0.25
local SHOWN_HEIGHT = 6                 -- metres; the rest of a giant may leave the picture
local BODY_SHARE = 0.6                 -- how much of the enemy's width has to fit
local MAX_SHIFT = 4                    -- metres
local SIDE_RANGE = 8                   -- farther apart than this, the side shot turns back behind the leader
local RANGED_REVERSE = 11               -- the same for a ranged leader's shot from behind the enemy
local RANGED_FROM, RANGED_FULL, RANGED_FOV = 6, 10, 0.88  -- metres from which the lens tightens on a ranged leader's enemy, and by how much
local NEAR_PUSH = 0.15                 -- share of the way to move in on a melee leader who is at their enemy
local OPEN_BACK = 0.8                  -- metres further back while a fight is young; the slow move in and out then only goes out
local YOUNG = 0.45                     -- `build` up to which it counts as young
local ASPECT, SPREAD = 16 / 9, 0.7     -- share of the picture's width the pair may fill
local TALL_PAN = 40
local LEADER_RADIUS, ENEMY_RADIUS = 0.4, 0.5
local GAP = math.rad(2)                -- between the leader and the enemy, seen from behind the leader
local MAX_APART = 65                   -- degrees the camera may go round the leader to get that gap
local PLACES = { 15, 35, 60, 85, 110 } -- degrees to either side, where the camera may stand
local WIDE_PLACE, WIDE_COST = 85, 1.2  -- beside a giant these stay as they are, but only for that many metres more room
local BLOCKED_COST, BLOCKED_GAP = 2.5, 0.5  -- metres it is worth that no other large enemy stands in the way, and the distance to keep
local BEHIND_ONLY = 45                 -- and how far round when every shot stays behind the leader
local FILL = 0.9                       -- share of the picture's height the pair may fill
local WAIST = 0.8
local SPREAD_TILT, SPREAD_BACK = 0.65, 9  -- height of the camera and furthest step back to show a whole spell
local SPREAD_PAN, SPREAD_EDGE = 60, 0.85
local SPREAD_PACE = 0.7                -- share of the usual time for the way back; it starts before the action goes off
local FRONT_ANGLE, FRONT_LEAST = 135, 95  -- degrees from behind the leader for the view of their face, less near a big enemy
local NO_FRONT = 3.5                    -- radius of an enemy too big for it when the leader is close
local FRONT_TILT, FRONT_PUSH, FRONT_FOV = 0.24, 0.45, 0.65
local CLOSE_LOOK, CLOSE_PUSH, CLOSE_FOV, CLOSE_LOW = 0.6, 0.3, 0.9, 0.3  -- moving in on a casting leader: turn to them, way there, lens, how much lower
local CLOSE_PACE, CLOSE_STEP, CLOSE_LEAST = 1.3, 0.1, 2.3  -- metres from the leader at the closest
local CLOSE_ROUND = 0.5                 -- how much of the way back behind the leader the side shot goes for it
local FACE, USUAL_HEIGHT = 0.83, 1.7    -- where to look, as a share of the leader's height
local FINALE_FLOOR, FINALE_CEILING, FINALE_FOV = 0.6, 0.8, 0.9  -- lower and tighter when a tough enemy is almost beaten
local CROWD_NEAR, CROWD_FAR = 20, 100  -- among many enemies, any angle from behind the leader between these will do
local RAISED = 0.75                    -- height over a large crowd or in a tight spot
local CROWD_SEEN, CROWD_BACK = 8, 4    -- metres: enemies this near the leader should fit, stepping back at most this far for it
local CALM_SWAY = 0.35                 -- share of the usual pan with a large enemy; the slow move in and out stops
local LARGE_LEADER_RAISE = 0.3         -- how much of the way up the camera goes for a leader twice as tall as a person
local BESIDE_RAISE, BESIDE_EDGE = 0.4, 0.55  -- beside a giant: how much of the way up the camera goes, and LEADER_EDGE then
local LEADER_EDGE = 0.8                -- share of half the picture's width the leader may stand from the middle

local OPENING_ANGLE = 0.5              -- the first side shot of a fight starts this share of the way round
local OPENING_WAIT, OPENING_SECONDS = 1.5, 6  -- and after a moment slowly goes the rest
local GENTLE_SECONDS = 4               -- how long the camera moves gently at the start of a fight
local STAY_SIDE = 50                   -- degrees the camera may be on the other side and still keep the leader where they are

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

local function flat(a, b) return math.sqrt((a.x - b.x) ^ 2 + (a.z - b.z) ^ 2) end

-- 0 to 1: how much the leader is within reach of a giant, whose head and neck stick out past them.
-- A leader who is large themselves is not hidden by it.
local function besideGiant(leader, target, size)
  if stature.isLarge(size or 1) then return 0 end
  local radius = target.radius or 0
  return vec.clamp((radius - GIANT) / (GIANT_FULL - GIANT), 0, 1)
    * vec.clamp((radius + REACH - flat(leader, target.position)) / REACH_RAMP, 0, 1)
end

local function heights(shot, settings, beside)
  local raise = math.max(shot.raise or 0, BESIDE_RAISE * beside, LARGE_LEADER_RAISE * math.min((shot.size or 1) - 1, 1))
  if not shot.finale and raise == 0 then return settings end
  local function height(own, finale) return vec.mix(shot.finale and own * finale or own, math.max(own, RAISED), raise) end
  return setmetatable({ floor = height(settings.floor, FINALE_FLOOR), ceiling = height(settings.ceiling, FINALE_CEILING) }, { __index = settings })
end

local function heading(from, to) return math.atan(to.x - from.x, to.z - from.z) end

-- Half the angle a body takes up, seen from `eye`.
local function halfWidth(eye, p, radius) return math.asin(math.min(radius / math.max(flat(eye, p), 1e-3), 1)) end

local function halfPicture(fov) return math.atan(math.tan(fov / 2) * ASPECT) end

function M.isLarge(enemy) return (enemy.height or 0) >= LARGE end

local function nearGiant(angle, beside)
  return vec.mix(angle, vec.clamp(angle, -GIANT_ANGLE, GIANT_ANGLE), beside)
end

-- What the camera has to stay out of: { centre, radius, most = metres to step back at most }, or nil.
local function bodyOf(target)
  if (target.radius or 0) < WIDE_BODY then return nil end
  return { centre = target.position, radius = target.radius + BODY_GAP, most = MAX_OUT }
end

local function stepOut(body, eye, yaw)
  return body and math.min(follow.wayOut(eye, math.sin(yaw), math.cos(yaw), body.centre, body.radius), body.most) or 0
end

-- Steps back until the pair fits: from side to side, and for a tall enemy from head to foot. `stand` tells
-- where the camera is, `share` runs from 0 (not tall) to 1. Returns the steps for each, and a
-- function that gives the height to look at from an eye to see a tall enemy.
local function fit(stand, leader, target, share, fov, leaderHeight)
  local half = fov / 2 * FILL
  local wide = 2 * halfPicture(fov) * SPREAD
  local radius, there = target.radius or ENEMY_RADIUS, target.position
  local extra = radius > ENEMY_RADIUS and BODY_SHARE or 0
  local function step(fits)
    local back = 0
    while back < MAX_BACK and not fits(stand(back)) do back = back + BACK_STEP end
    return back
  end
  local function edges(eye)
    local top = math.atan(there.y + math.min(target.height or 0, SHOWN_HEIGHT) - eye.y, flat(eye, there))
    if leaderHeight then top = math.max(top, math.atan(leader.y + math.min(leaderHeight, SHOWN_HEIGHT) - eye.y, flat(eye, leader))) end
    return math.atan(leader.y + WAIST - eye.y, flat(eye, leader)), top
  end

  local spread = step(function(eye)
    return math.abs(wrap(heading(eye, there) - heading(eye, leader))) + extra * halfWidth(eye, there, radius) <= wide
  end)
  local function lookHeight(eye, look)
    local low, top = edges(eye)
    return eye.y + math.tan(math.min((low + top) / 2, low + half)) * flat(eye, look)
  end
  if share == 0 then return spread, 0, lookHeight end
  local tall = step(function(eye)
    local low, top = edges(eye)
    return top - low <= 2 * half
  end)
  return spread, tall, lookHeight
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

-- Turns `look` until the leader is at most `limit` radians off the middle.
local function keepLeader(eye, leader, look, limit)
  local toLeader, distance = heading(eye, leader), flat(eye, look)
  local off = wrap(heading(eye, look) - toLeader)
  if math.abs(off) <= limit then return look end
  local to = toLeader + vec.clamp(off, -limit, limit)
  return vec.new(eye.x + distance * math.sin(to), look.y, eye.z + distance * math.cos(to))
end

-- Up from a place meant for flat ground to the same height above the slope.
local function lifted(eye, shot, leader) return vec.add(eye, vec.new(0, slope.lift(shot.ground, eye, leader), 0)) end

-- Where a shot's camera stands at `angle` degrees from straight behind the leader.
local function layout(shot, leader, target, settings, turn, angle, sway)
  local s, apart = SHOTS[shot.kind], vec.sub(target.position, leader)
  local distance = math.sqrt(apart.x * apart.x + apart.z * apart.z)
  local toTarget, yaw = bearing(leader, target.position), nil
  if toTarget then yaw = toTarget + math.pi + turn + math.rad(angle + sway) end
  local shift = vec.new(0, 0, 0)
  if s.centre then
    shift = vec.scale(vec.new(apart.x, 0, apart.z), math.min(s.centre, MAX_SHIFT / math.max(distance, 1e-3)) * (1 - besideGiant(leader, target, shot.size)))
  end
  local tilt, direction = settings[s.height], yaw or shot.yaw or 0
  local centre = vec.add(vec.add(leader, shift), vec.new(0, follow.FOCUS, 0))
  local own = follow.further(tilt, shot.size or 1)
  local function stand(back) return lifted(vec.add(centre, follow.offset(direction, tilt, own + back)), shot, leader) end
  return { yaw = yaw, tilt = tilt, shift = shift, stand = stand, own = own }
end

-- Metres to step back until the enemies around the leader fit from side to side.
local function crowdBack(stand, snapshot, look, fov)
  local half, back = halfPicture(fov) * SPREAD_EDGE, 0
  local function fits(eye)
    local ahead = heading(eye, look)
    for _, enemy in ipairs(snapshot.enemies) do
      if flat(enemy.position, snapshot.leader.position) <= CROWD_SEEN and math.abs(wrap(heading(eye, enemy.position) - ahead)) > half then
        return false
      end
    end
    return true
  end
  while back < CROWD_BACK and not fits(stand(back)) do back = back + BACK_STEP end
  return back
end

-- Among many enemies: the angle that needs the least turning from where the camera already is, so that it does
-- not swing round every time the leader picks another target or runs past one.
local function nearestAngle(base, leader, target, settings)
  local toTarget = bearing(leader, target.position)
  if not toTarget then return nil end
  local angle = math.deg(wrap(base - toTarget - math.pi))
  local far = settings.side > 0 and CROWD_FAR or BEHIND_ONLY
  return (angle >= 0 and 1 or -1) * vec.clamp(math.abs(angle), math.min(CROWD_NEAR, far), far)
end

-- From behind, goes round until the leader no longer stands in front of the enemy.
local function clearOfLeader(shot, leader, target, settings, turn, angle)
  local limit = math.min(settings.side > 0 and MAX_APART or BEHIND_ONLY, 90)
  while angle < limit do
    local eye = layout(shot, leader, target, settings, turn, shot.side * angle, 0).stand(0)
    local between = math.abs(wrap(heading(eye, target.position) - heading(eye, leader)))
    if between >= halfWidth(eye, leader, shot.leaderRadius or LEADER_RADIUS) + halfWidth(eye, target.position, target.radius or ENEMY_RADIUS) + GAP then
      return angle
    end
    angle = angle + 1
  end
  return angle
end

-- The side that is the shorter way round for a camera at `yaw`, or nil when there is no telling.
function M.nearSide(snapshot, targetId, yaw)
  local target = find(snapshot.enemies, targetId)
  local toTarget = target and yaw and bearing(snapshot.leader.position, target.position)
  if not toTarget then return nil end
  return wrap(yaw - toTarget - math.pi) >= 0 and 1 or -1
end

-- The side to open a fight from: the one that leaves the leader on the half of the picture they are already on, unless
-- the camera is well round on the other side. `snapshot.viewSide` is the shoulder it looks over, or nil.
function M.openingSide(snapshot, targetId)
  local near, view, target = M.nearSide(snapshot, targetId, snapshot.cameraYaw), snapshot.viewSide, find(snapshot.enemies, targetId)
  if not near or not view or near == view then return near end
  local toTarget = bearing(snapshot.leader.position, target.position)
  return math.abs(wrap(snapshot.cameraYaw - toTarget - math.pi)) <= math.rad(STAY_SIDE) and view or near
end

-- Whether a large enemy other than the leader's, or an Esper on their side, stands in the way of a camera at `eye`, or around it.
local function blocked(eye, snapshot, targetId)
  local leader = snapshot.leader.position
  local dx, dz = leader.x - eye.x, leader.z - eye.z
  local far = math.max(math.sqrt(dx * dx + dz * dz), 1e-3)
  local function inTheWay(actor)
    if actor.id == targetId or actor.id == snapshot.leader.id or not M.isLarge(actor) then return false end
    local x, z, radius = actor.position.x - eye.x, actor.position.z - eye.z, actor.radius or ENEMY_RADIUS
    local along = (x * dx + z * dz) / far
    return x * x + z * z < (radius + BLOCKED_GAP) ^ 2
      or along > 0 and along < far and math.abs(x * dz - z * dx) / far < radius
  end
  for _, enemy in ipairs(snapshot.enemies) do if inTheWay(enemy) then return true end end
  for _, ally in ipairs(snapshot.party) do if inTheWay(ally) then return true end end
  return false
end

local function measure(shot, leader)
  shot.size = stature.of(leader)
  shot.leaderRadius = stature.isLarge(shot.size) and leader.radius or LEADER_RADIUS
end

-- The places the camera could film this shot from, for the scout to check. `shows(eye)` tells how much of the
-- angle between the leader and the enemy fits in the picture from there, 0 to 1.
function M.places(shot, snapshot, settings, fov)
  local leader, target = snapshot.leader.position, find(snapshot.enemies, shot.target)
  local list = {}
  measure(shot, snapshot.leader)
  settings = heights(shot, settings, target and besideGiant(leader, target, shot.size) or 0)
  if not target or not bearing(leader, target.position) then return list end
  shot.ground = slope.of(snapshot)
  local wide = 2 * halfPicture(math.min(fov or 0.8, math.rad(settings.lens))) * FILL
  local function shows(eye)
    local between = math.abs(wrap(heading(eye, target.position) - heading(eye, leader)))
    return math.min(wide / math.max(between, 1e-3), 1)
  end
  local beside = besideGiant(leader, target, shot.size)
  for _, side in ipairs({ -1, 1 }) do
    for _, place in ipairs(PLACES) do
      if settings.side > 0 or place <= BEHIND_ONLY then
        local wide = beside > 0 and place >= WIDE_PLACE
        local angle = wide and side * place or nearGiant(side * place, beside)
        local eye = layout(shot, leader, target, settings, 0, angle, 0).stand(0)
        list[#list + 1] = { angle = angle, shows = shows, eye = eye, wide = wide,
                            cost = (wide and WIDE_COST * beside or 0) + (blocked(eye, snapshot, shot.target) and BLOCKED_COST or 0) }
      end
    end
  end
  return list
end

-- Who has to be in the picture: everyone a spell reaches, which is the party or the enemies
-- around its target, or the one other it is aimed at, or the ally in trouble.
local function reached(spread, snapshot)
  local list = { snapshot.leader }
  if spread.actor or spread.group == "target" then
    list[2] = find(snapshot.party, spread.target) or find(snapshot.enemies, spread.target)
              or find(snapshot.fallen or {}, spread.target) or spread.actor
              or spread.at and { position = spread.at }
    return list
  end
  local side = spread.group == "enemies" and snapshot.enemies or snapshot.party
  local target = find(side, spread.target)
  local centre = target and target.position or spread.at or snapshot.leader.position
  local range = math.min(spread.area, ALLY_RANGE)
  for _, a in ipairs(side) do
    if a.id ~= snapshot.leader.id and vec.distance(a.position, centre) <= range then list[#list + 1] = a end
  end
  return list
end

-- Changes a shot's goals to one from further back and up that shows everyone a spell reaches. It keeps the
-- direction, so the camera only pulls away.
local function spreadOut(goal, shot, snapshot, target, settings, fov, lens)
  local list, leader = reached(shot.spread, snapshot), snapshot.leader.position
  local low, high = vec.new(math.huge, 0, math.huge), vec.new(-math.huge, 0, -math.huge)
  local floor = 0
  for _, a in ipairs(list) do
    local p = a.position
    low.x, low.z, high.x, high.z = math.min(low.x, p.x), math.min(low.z, p.z), math.max(high.x, p.x), math.max(high.z, p.z)
    floor = floor + p.y / #list
  end
  local look = vec.new((low.x + high.x) / 2, floor + WAIST, (low.z + high.z) / 2)
  local shift = vec.new(look.x - leader.x, 0, look.z - leader.z)
  shift = vec.scale(shift, math.min(1, MAX_SHIFT / math.max(vec.length(shift), 1e-3)) * (1 - besideGiant(leader, target, shot.size)))
  local tilt = math.max(settings.ceiling, shot.spread.group == "target" and 0 or SPREAD_TILT)
  local centre = vec.add(vec.add(leader, shift), vec.new(0, follow.FOCUS, 0))
  local wide, tall = halfPicture(fov * lens) * SPREAD_EDGE, fov * lens / 2 * SPREAD_EDGE
  local function fits(eye)
    local ahead, level = heading(eye, look), math.atan(look.y - eye.y, flat(eye, look))
    for _, a in ipairs(list) do
      local p, away = a.position, math.max(flat(eye, a.position), 1e-3)
      if math.abs(wrap(heading(eye, p) - ahead)) > wide then return false end
      if level - math.atan(p.y - eye.y, away) > tall then return false end
      if math.atan(p.y + math.min(a.height or 1.8, SHOWN_HEIGHT) - eye.y, away) - level > tall then return false end
    end
    return true
  end
  local own = follow.further(tilt, shot.size)
  local back = math.max(stepOut(goal.body, vec.add(centre, follow.offset(goal.yaw or 0, tilt)), goal.yaw or 0), own)
  local function stand() return lifted(vec.add(centre, follow.offset(goal.yaw or 0, tilt, back)), shot, leader) end
  while back < SPREAD_BACK + own and not fits(stand()) do back = back + BACK_STEP end
  local function aim(eye) return keepLeader(eye, leader, look, wide) end
  goal.tilt, goal.shift, goal.back, goal.push, goal.fov, goal.pan = tilt, shift, back, 0, lens, math.rad(SPREAD_PAN)
  goal.own = own
  goal.pace, goal.track = SPREAD_PACE, true
  goal.look, goal.aim = aim(stand()), aim
  return goal
end

-- Changes a shot's goals to a close view of the leader's face, from the side of the picture they are already on.
local function frontOf(goal, shot, snapshot, target, fov, lens)
  local leader = snapshot.leader.position
  local toTarget = bearing(leader, target.position)
  if not toTarget then return goal end
  local centre, angle, own = vec.add(leader, vec.new(0, follow.FOCUS, 0)), FRONT_ANGLE, follow.further(FRONT_TILT, shot.size)
  local side = goal.angle < 0 and -1 or 1
  local function yaw() return toTarget + math.pi + side * math.rad(angle) end
  while angle > FRONT_LEAST
    and flat(vec.add(centre, follow.offset(yaw(), FRONT_TILT, own)), target.position) < (target.radius or ENEMY_RADIUS) + 1 do
    angle = angle - 5
  end
  if (target.radius or 0) > NO_FRONT and besideGiant(leader, target, shot.size) > 0 then return goal end  -- no room for the camera between the two
  local height = stature.isLarge(shot.size) and snapshot.leader.height or vec.clamp(snapshot.leader.height or USUAL_HEIGHT, 1.2, 2.2)
  local look = vec.add(leader, vec.new(0, FACE * height, 0))
  goal.yaw, goal.tilt, goal.shift, goal.back, goal.push = yaw(), FRONT_TILT, vec.new(0, 0, 0), own, FRONT_PUSH
  goal.own = own
  goal.fov, goal.pan, goal.quick = lens * FRONT_FOV, math.rad(SPREAD_PAN), true
  goal.look, goal.aim = look, function() return look end
  return goal
end

-- Changes a shot's goals to a closer and lower one on the leader, only as far in as keeps the enemy in the picture.
-- `share` is how much the shot opens up for a tall enemy, which it keeps doing.
local function closeOn(goal, shot, snapshot, target, share, fov)
  local leader, usual = snapshot.leader.position, goal.aim
  local chest = vec.add(leader, vec.scale(CHEST, shot.size))
  local function at(s)
    local inwards = s * (1 - share)
    local tilt, lens, shift = goal.tilt * (1 - CLOSE_LOW * s), goal.fov * vec.mix(1, CLOSE_FOV, s), vec.scale(goal.shift, 1 - inwards / 2)
    local own = follow.further(tilt, shot.size)
    local back, push = own + math.max(goal.back - goal.own, 0) * (1 - inwards), math.max(goal.push, CLOSE_PUSH * inwards)
    local edge = halfPicture(fov * lens) * SPREAD_EDGE
    local function aim(eye)
      local look = keepLeader(eye, target.position, vec.lerp(usual(eye), chest, CLOSE_LOOK * s), edge)
      return keepLeader(eye, leader, look, edge)
    end
    local eye = lifted(vec.add(vec.add(leader, shift), vec.add(vec.new(0, follow.FOCUS, 0), follow.offset(goal.yaw or 0, tilt, back))), shot, leader)
    local look = aim(eye)
    local moved = vec.lerp(eye, look, push)
    local fits = math.abs(wrap(heading(moved, target.position) - heading(moved, leader))) <= 2 * edge
      and flat(moved, leader) >= CLOSE_LEAST * shot.size
    return fits, { tilt = tilt, fov = lens, shift = shift, back = back, push = push, look = look, aim = aim, own = own }
  end
  local s, fits, close = shot.spread.strength, nil, nil
  repeat
    fits, close = at(s)
    s = s - CLOSE_STEP
  until fits or s <= 0
  if not fits then return goal end
  for key, value in pairs(close) do goal[key] = value end
  goal.track, goal.pace = true, CLOSE_PACE
  return goal
end

-- Whether somebody can be seen in a pose, away from the edges.
function M.inPicture(pose, position)
  local eye, high = pose.position, vec.add(position, CHEST)
  if math.abs(wrap(heading(eye, high) - heading(eye, pose.lookAt))) > halfPicture(pose.fov) * SPREAD_EDGE then return false end
  local function level(p) return math.atan(p.y - eye.y, flat(eye, p)) end
  return math.abs(level(high) - level(pose.lookAt)) <= pose.fov / 2 * SPREAD_EDGE
end

-- Returns nil when the target is gone; the caller keeps the previous goals. `fov` is the native one.
function M.compose(shot, snapshot, settings, fov)
  local s, leader, target = SHOTS[shot.kind], snapshot.leader.position, find(snapshot.enemies, shot.target)
  if not target then return nil end
  shot.ground = slope.of(snapshot)
  measure(shot, snapshot.leader)
  local beside = besideGiant(leader, target, shot.size)
  settings = heights(shot, settings, beside)
  local intensity = settings.intensity

  local look = vec.lerp(leader, target.position, s.toTarget)
  local turn = 0
  if shot.kind == "party" then
    local angle = allyAngle(snapshot, target)
    if angle and math.abs(angle) <= BEHIND then
      if not shot.turn and not shot.crowd then turn = vec.clamp(angle / 2, -MAX_ALLY_TURN, MAX_ALLY_TURN) end
      look = vec.lerp(look, alliesCentre(snapshot), 0.35)
    end
  end
  look = vec.add(look, vec.scale(CHEST, vec.mix(shot.size, 1, s.toTarget)))

  local angle = shot.turn
  if shot.crowd then
    shot.turn = nil  -- a move the scout asked for is made once, then the camera stays
    if not angle and shot.base then angle = nearestAngle(shot.base, leader, target, settings) end
    if angle and angle ~= 0 then shot.side = angle > 0 and 1 or -1 end
  end
  if not angle and (shot.kind == "side" or shot.kind == "reverse") then
    local range = shot.ranged and shot.kind == "reverse" and RANGED_REVERSE or SIDE_RANGE
    angle = shot.side * (s.angle or settings.side) * math.min(range / math.max(flat(target.position, leader), 1e-3), 1)
    if shot.opening then
      local t = vec.clamp((shot.age - OPENING_WAIT) / OPENING_SECONDS, 0, 1)
      angle = angle * vec.mix(OPENING_ANGLE, 1, t * t * (3 - 2 * t))
    end
    if shot.spread and shot.spread.group == "cast" then angle = angle * (1 - CLOSE_ROUND * shot.spread.strength) end
  elseif not angle then
    angle = shot.side * clearOfLeader(shot, leader, target, settings, turn, s.angle)
  end
  if not shot.wide then angle = nearGiant(angle, beside) end
  local t = math.max(shot.rest - SWAY_DELAY, 0)
  local sway = shot.pan * settings.sway * (shot.calm and CALM_SWAY or 1) * math.min(t / SWAY_RAMP, 1) * math.sin(2 * math.pi * t / SWAY_PERIOD)
  local place = layout(shot, leader, target, settings, turn, angle, sway)
  if place.yaw then shot.yaw, shot.base = place.yaw, place.yaw - math.rad(sway) end

  local tight = 1 + (s.fov - 1) * intensity
  fov = fov or 0.8
  local lens = math.min(fov, math.rad(settings.lens)) / fov  -- never wider than the battle lens
  local share = vec.clamp(((target.height or 0) - LARGE) / (HUGE - LARGE), 0, 1)
  local spread, tall, lookHeight = fit(place.stand, leader, target, share, fov * lens, stature.isLarge(shot.size) and snapshot.leader.height)
  local back = math.max((s.centre or shot.crowd) and spread or 0, tall * share)
  if shot.crowd then back = math.max(back, crowdBack(place.stand, snapshot, look, fov * lens)) end
  local body = bodyOf(target)
  local out = stepOut(body, place.stand(0), place.yaw or shot.yaw or 0)
  back = math.max(back, out)
  local dolly = settings.dolly * shot.pan * -math.sin(2 * math.pi * math.max(shot.age - DOLLY_DELAY, 0) / DOLLY_PERIOD)
  if shot.calm or shot.crowd then dolly = 0 end
  local young = 0
  if (shot.kind == "side" or shot.kind == "duel") and not shot.calm and not shot.crowd then
    young = vec.clamp((1 - (shot.build or 0)) / (1 - YOUNG), 0, 1)
  end
  local open = young * (OPEN_BACK * math.min(intensity, 1) + settings.dolly) + dolly
  if shot.boxed then dolly = dolly * (1 - young); open = dolly end
  if dolly < 0 and back > 0 then dolly = -dolly end  -- already as close as the pair allows
  local tallEye = place.stand(math.max(spread, tall * share, out))
  back = math.max(back + dolly, open)
  local zoom, side = lens * vec.mix(tight, 1, share) * (shot.finale and FINALE_FOV or 1), shot.side
  if shot.ranged and shot.kind == "duel" then
    local far = vec.clamp((flat(leader, target.position) - RANGED_FROM) / (RANGED_FULL - RANGED_FROM), 0, 1)
    zoom = zoom * vec.mix(1, RANGED_FOV, far * (shot.build or 0) * math.min(intensity, 1))
  end
  local moveIn = (shot.kind == "side" or shot.kind == "duel") and not shot.crowd and NEAR_PUSH * (shot.near or 0) or 0
  local limit = halfPicture(fov * zoom) * vec.mix(LEADER_EDGE, BESIDE_EDGE, beside)
  local function aim(eye, heightEye)
    local to = look
    if share > 0 then to = vec.new(to.x, vec.mix(to.y, lookHeight(heightEye or eye, to), share), to.z) end
    if s.offset then
      to = offCentre(eye, leader, target.position, to, math.rad(s.offset) * math.min(intensity, 1), side)
    end
    return keepLeader(eye, leader, to, limit)
  end
  local goal = {
    yaw = place.yaw,
    tilt = place.tilt,
    angle = angle,
    look = aim(place.stand(back), tallEye),
    aim = aim,
    push = (s.push + moveIn) * intensity * (1 - share),
    fov = zoom,
    pan = math.rad(vec.mix(s.pan * intensity, TALL_PAN, share)),
    back = place.own + back,
    own = place.own,           -- the part of it a large leader needs
    shift = place.shift,
    body = body,
    ground = shot.ground,
    whip = shot.whip ~= nil,
    quick = shot.whip ~= nil,
    gentle = shot.opening and not shot.spread and shot.age < GENTLE_SECONDS,
  }
  if shot.spread and shot.spread.group == "front" then return frontOf(goal, shot, snapshot, target, fov, lens) end
  if shot.spread and shot.spread.group == "cast" then return closeOn(goal, shot, snapshot, target, share, fov) end
  return shot.spread and spreadOut(goal, shot, snapshot, target, settings, fov, lens) or goal
end

return M
