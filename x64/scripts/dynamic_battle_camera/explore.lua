-- The camera outside battle: over the leader's shoulder, close while they stand and further back while they run.
-- It only moves the view sideways and closer, and up to see over followers. The direction stays the player's, so running relative to the camera
-- works as always. Never touches game memory.
local vec = require("dynamic_battle_camera.vec")
local follow = require("dynamic_battle_camera.follow")
local spring = require("dynamic_battle_camera.spring")
local veil = require("dynamic_battle_camera.veil")
local slope = require("dynamic_battle_camera.slope")
local stature = require("dynamic_battle_camera.stature")

local M = {}
M.__index = M

local USUAL = 5.7                -- metres between the leader and the game's camera at its usual height
local NEAREST = 2.2
local FULL_SPEED = 3.5           -- metres per second at which the camera is all the way back
local OUT_SECONDS, IN_SECONDS = 0.27, 0.67  -- time constants: back in about 0.8 s, in again in about 2 s
local PAUSE_SECONDS = 1.5        -- a stop shorter than this does not bring the camera in
local ARRIVAL_PAUSE = 5          -- after a cut the leader has to stand still this long instead
local CALM_SECONDS, CALM = 5, 4  -- after a cut or a change of leader, for this long, going back and up take this much longer
local ASIDE = 0.28               -- how far left of the middle the leader stands, as a share of half the picture's width
local ASPECT = 16 / 9
local SWITCH_SECONDS = 0.8       -- toggling the camera, and giving it back when the player loses control
local SIDE_SECONDS = 0.5
local CRAMPED, BETTER = 0.7, 0.2 -- share of the way to the camera that is free, and how much more the other side must have
local PATIENCE_SECONDS, RETURN_SECONDS = 0.5, 4  -- before changing shoulder, and before going back to the usual one

local SIZE_SECONDS = 0.6         -- time constant of stepping back for a large leader
local MIDDLE = 0.8               -- how high to look at them, against the usual height times their size

local MOST_LIFT = 1.4            -- metres up at most to see over followers
local SEE = 0.6                  -- metres above the leader's feet: what a follower's head should stay below in the picture
local LIFT_SECONDS, LOWER_SECONDS, LOWER_WAIT = 0.5, 1.2, 1.5  -- time constants, and how long the way is clear before going down
local GROUND_SECONDS = 0.6       -- time constant for following the slope of the ground
local WIDE = 0.75                -- edge of the picture, as the tangent to the side
local HEAD, NEXT_TO = 1.7, 0.8   -- a follower's usual height, and metres in front of the leader where they stop counting

function M.new() return setmetatable({}, M):reset() end

-- The next update starts at its place at once, because the picture was cut anyway: all the way back, as the leader
-- nearly always runs on, and moving back right after a cut looks like a zoom.
function M:reset()
  self.weight, self.out, self.outSpeed, self.wanted, self.waited = nil, 1, 0, 1, 0
  self.arrived, self.calm, self.lift, self.liftSpeed, self.lifted, self.clear = true, 0, nil, 0, 0, 0
  self.size, self.higher = nil, 0
  self.path, self.ground, self.groundSpeed = nil, { x = 0, z = 0 }, { x = 0, z = 0 }
  self.side, self.at, self.sideSpeed, self.cramped, self.free = 1, 1, 0, 0, 0  -- 1 looks over the right shoulder
  return self
end

-- The picture is on its way to another leader: the height for the followers around them is taken at once behind that.
function M:changeLeader() self.calm, self.lift, self.size = 0, nil, nil end

-- Steps back and looks higher for a leader larger than a person. The snapshot may be nil.
function M:measure(pivot, snapshot, dt)
  if not snapshot then return end
  local size = stature.of(snapshot.leader)
  local higher = size > 1 and math.max(MIDDLE * follow.FOCUS * size - (pivot.y - snapshot.leader.position.y), 0) or 0
  local a = self.size and 1 - math.exp(-dt / SIZE_SECONDS) or 1
  self.size, self.higher = vec.mix(self.size or size, size, a), vec.mix(self.higher, higher, a)
end

function M:update(on, speed, dt)
  -- A move that started gently also ends that way.
  if self.calm + dt < CALM_SECONDS or self.out > self.wanted - 0.02 then self.calm = self.calm + dt end
  local step = dt / SWITCH_SECONDS
  self.weight = self.weight and vec.clamp(self.weight + (on and step or -step), 0, 1) or (on and 1 or 0)
  local wanted = vec.clamp(speed / FULL_SPEED, 0, 1)
  self.waited = wanted < self.wanted and self.waited + dt or 0
  if wanted >= self.wanted or self.waited >= (self.arrived and ARRIVAL_PAUSE or PAUSE_SECONDS) then
    self.arrived = self.arrived and wanted == 1 and self.calm < CALM_SECONDS
    self.wanted = wanted
  end
  self.out, self.outSpeed = spring(self.out, self.outSpeed, self.wanted, dt, self.wanted > self.out and OUT_SECONDS * self:slowness() or IN_SECONDS)
  self.at, self.sideSpeed = spring(self.at, self.sideSpeed, self.side, dt, SIDE_SECONDS)
end

function M:slowness() return self.calm < CALM_SECONDS and CALM or 1 end

-- Follows how steep the ground is, from the leader's own path and the party around them. The snapshot may be nil.
function M:feel(pivot, snapshot, dt)
  local feet = vec.sub(pivot, vec.new(0, follow.FOCUS, 0))
  self.path = slope.walk(self.path, feet)
  local wanted = slope.of(snapshot, self.path, feet)
  for _, axis in ipairs({ "x", "z" }) do
    self.ground[axis], self.groundSpeed[axis] = spring(self.ground[axis], self.groundSpeed[axis], wanted[axis], dt, GROUND_SECONDS)
  end
end

-- Up or down for the slope, for a camera `offset` away from the leader.
local function rise(self, offset) return slope.lift(self.ground, offset, vec.new(0, 0, 0)) end

-- From the game's camera to the one over the shoulder. `side` is 1 for the right shoulder, -1 for the left one.
local function shiftFor(self, heading, fov, near, side)
  local offset = follow.offset(heading.yaw, heading.tilt)
  local usual = vec.length(offset)
  local distance = math.max(usual * vec.mix(near / USUAL, 1, self.out), math.min(usual, NEAREST)) * (self.size or 1)
  local aside = side * ASIDE * math.tan(fov / 2) * ASPECT * distance
  local right = vec.new(math.cos(heading.yaw), 0, -math.sin(heading.yaw))
  return vec.add(vec.add(vec.scale(offset, distance / usual - 1), vec.scale(right, aside)), vec.new(0, self.higher, 0)), offset
end

-- How far up an eye has to go for followers in the picture to stay below the leader's knees. The eye is the one before
-- any lift, so that going up does not change the answer.
local function liftOver(eye, snapshot)
  local leader, most = snapshot.leader.position, 0
  local x, z = leader.x - eye.x, leader.z - eye.z
  local far = math.sqrt(x * x + z * z)
  if far < 1 then return 0 end
  for _, actor in ipairs(snapshot.party) do
    local p = actor.position
    local along = ((p.x - eye.x) * x + (p.z - eye.z) * z) / far
    local aside = math.abs((p.x - eye.x) * z - (p.z - eye.z) * x) / far
    if actor.id ~= snapshot.leader.id and along > 0.5 and along < far - NEXT_TO and aside < WIDE * along then
      local head, knees = p.y + (actor.height or HEAD), leader.y + SEE
      most = math.max(most, (head / along - knees / far) / (1 / along - 1 / far) - eye.y)
    end
  end
  return math.min(most, MOST_LIFT)
end

-- `snapshot` may be nil.
function M:seeOver(pivot, heading, fov, near, snapshot, dt)
  local wanted = 0
  if snapshot and heading then
    local shift, offset = shiftFor(self, heading, fov, near, self.at)
    local away = vec.add(offset, shift)
    wanted = liftOver(vec.add(pivot, vec.new(away.x, away.y + rise(self, away), away.z)), snapshot)
  end
  if not self.lift then
    if snapshot then self.lift, self.liftSpeed, self.lifted, self.clear = wanted, 0, wanted, 0 end
    return
  end
  self.clear = wanted < self.lifted and self.clear + dt or 0
  if wanted >= self.lifted or self.clear >= LOWER_WAIT then self.lifted = wanted end
  self.lift, self.liftSpeed = spring(self.lift, self.liftSpeed, self.lifted, dt, self.lifted > self.lift and LIFT_SECONDS * self:slowness() or LOWER_SECONDS)
end

-- Returns { shift = how far to move the whole view, lift = how far up its eye goes on top, weight = 0 to 1 } or nil while the camera is the game's.
-- `heading` is the follow camera's { yaw, tilt }, `near` the distance in metres while standing.
function M:shoulder(heading, fov, near)
  if not heading or not self.weight or self.weight == 0 then return nil end
  local weight = self.weight * self.weight * (3 - 2 * self.weight)
  local shift, offset = shiftFor(self, heading, fov, near, self.at)
  return { shift = vec.scale(shift, weight), lift = ((self.lift or 0) + rise(self, vec.add(offset, shift))) * weight, weight = weight }
end

-- Where the camera would stand over the right and over the left shoulder, for the scout to check.
function M:places(pivot, heading, fov, near)
  local list = {}
  for i, side in ipairs({ 1, -1 }) do
    local shift, offset = shiftFor(self, heading, fov, near, side)
    local away = vec.add(offset, shift)
    list[i] = { angle = side, eye = vec.add(pivot, vec.new(away.x, away.y + rise(self, away), away.z)) }
  end
  return list
end

-- Changes shoulder when a wall is in the way on this side only, and goes back when both have been free for a while.
-- On the way in, does the same for party members who would cover the leader.
-- `room` holds the free metres for each of `places`; the snapshot may be nil.
function M:choose(places, room, pivot, dt, snapshot)
  if not room[1] or not room[2] then return end
  local function share(i) return room[i] / math.max(vec.distance(places[i].eye, pivot), 1e-3) end
  local function crowd(i)
    local count = 0
    for _, actor in ipairs(snapshot and snapshot.party or {}) do
      if actor.id ~= snapshot.leader.id and veil.covers(places[i].eye, snapshot.leader, actor) then count = count + 1 end
    end
    return count
  end
  local mine, other = self.side == 1 and 1 or 2, self.side == 1 and 2 or 1
  local here, there = share(mine), share(other)
  local covered = crowd(mine) - crowd(other)
  local movingIn = self.out > 0.5 and (self.waited > 0 or self.wanted < 0.2)
  local change = here < CRAMPED and there > here + BETTER or movingIn and covered > 0 and there > 0.95
  self.cramped = change and self.cramped + dt or 0
  self.free = self.side == -1 and here > 0.95 and there > 0.95 and covered >= 0 and self.free + dt or 0
  if self.cramped >= PATIENCE_SECONDS or self.free >= RETURN_SECONDS then
    self.side, self.cramped, self.free = -self.side, 0, 0
  end
end

return M
