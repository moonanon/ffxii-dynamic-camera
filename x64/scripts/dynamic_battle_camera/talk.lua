-- Films the character the player talks to: over the leader's shoulder, or where that has no room a close shot from beside
-- the leader, who is then faded. Nobody else stands in the foreground. Never touches game memory.
--   speaker = { id, position, height, eyes, face, radius, facing = radians or nil, others = { { position, model } } }
--             from the observer; everything but id and position may be nil
local vec = require("dynamic_battle_camera.vec")
local spring = require("dynamic_battle_camera.spring")

local M = {}
M.__index = M

local WAIT_SECONDS = 0.3         -- they turn to the leader first; a talk that is over at once does not move the camera
local USUAL_EYES, LOW, HIGH = 1.55, 0.35, 2.6  -- metres above the feet; other faces are not filmed
local MOST_APART = 6             -- metres between the leader and somebody they talk to
local FACE = 0.83                -- height of the eyes as a share of the body's, where the model does not say
local FACE_SECONDS = 0.5         -- how slowly the camera follows a head that moves
local EYES, LEVEL = 1.5, 0.3     -- the leader's eye level, and how far the camera goes from the speaker's towards it
local SHOWN, LEAST, MOST = 0.62, 0.75, 1.3  -- metres of picture from top to bottom, as a share of the eyes' height, and its limits
local ZOOM, LENS = 0.75, math.rad(34)  -- of the usual field of view, and the widest that may leave
local CLEARANCE = 0.9            -- metres between the camera and the speaker's body at least
local ABOVE_TEXT = 0.18          -- the face stands this share of the picture above its middle, clear of the text
local ASIDE = 0.15               -- and this much to the side, looking into the picture
local TURN_TO_FACE = math.rad(40)  -- how far the camera goes round from the leader's side for a speaker who looks elsewhere
local ANGLES = { 25, -25, 50, -50, 80, -80 }  -- degrees round the speaker, from the leader's side, for the close shot
local BEHIND, SHOULDER_UP, SHOULDER_LEVEL = 0.6, 1.55, 0.85  -- over the shoulder: metres behind the leader, height, and how far from the face's to it
local SHOULDER_SHOWN, SHOULDER_LEAST, SHOULDER_MOST = 0.85, 1.0, 1.4  -- SHOWN, LEAST and MOST there
local OUT_LEAST, OUT_MOST, OUT_STEP = 0.4, 1.0, 0.05  -- metres to the side of the leader
local BIG, BIG_SHOWN, BIG_LENS = 1.95, 1.35, math.rad(48)  -- bangaa and seeq, whose heads are much larger: metres high, of picture, and the widest lens
local BIG_BEHIND = 0.9           -- BEHIND for them
local HUGE, HUGE_EYES = 2.4, 1.8 -- chocobos and the like: metres high, and their eyes. Their head is far in front of where they stand
local HUGE_MIDDLE, HUGE_SHOWN, HUGE_LEVEL = 0.6, 1.07, 1.5  -- they are shown whole: what to look at and how much to show, as shares of their height, and the camera's height
local HUGE_ANGLES = { 40, -40, 65, -65, 90, -90 }  -- degrees round them, from the leader's side
local FRONT_COST = 0.02          -- per degree away from where they look
local APART = 0.9                -- the leader stands this share of half the picture's width from the face at least
local SHOULDERS, HEAD, FREE = 0.24, 0.14, math.rad(3)  -- half widths in metres, and the gap that stays between them
local SHOULDER_ASIDE = 0.2       -- ASIDE there
local CLOSE_COST = 1.5           -- the close shot only when the other has no room
local NO_ROOM, NO_ROOM_COST = 0.9, 4  -- share of the way below which the shoulder has none: any nearer, the camera is in the leader
local SAME = 0.3                 -- metres: somebody this near the leader's place is the leader
local IN_LEADER = 0.45           -- metres from the camera within which the leader fades even so
local TURN_SECONDS = 0.35
local PUSH, PUSH_SECONDS = 0.06, 10 -- moves in by this share while they talk
local COVERED, CRAMPED = 3, 4    -- cost of somebody in the way who cannot fade, and of a wall that leaves no room
local FADED = 0.3                -- cost of somebody who has to fade
local TURN_COST, SWING_COST = 0.02, 0.006  -- per degree: round the speaker, and away from where the camera was
local GAIN, SETTLE_SECONDS = 2, 2  -- how much better another angle has to be, and the time between two changes
local BODY = 0.35                -- metres, half the width of somebody in the way
local ASPECT, EDGE = 16 / 9, 0.2 -- of the picture, and metres outside it where people fade already
local FADE_SECONDS = 0.12
local F_NUMBER = 2               -- how far the lens opens; smaller blurs the background more
local OPEN_SECONDS, CLOSE_SECONDS = 0.4, 0.2

function M.new() return setmetatable({ open = 0, faded = {} }, M) end

function M:reset()
  self.id, self.age, self.angle, self.turned, self.open, self.distance = nil, 0, nil, nil, 0, nil
  self.face, self.faded = nil, {}
end

local function wrap(a) return (a + math.pi) % (2 * math.pi) - math.pi end
local function flat(a, b) return math.sqrt((a.x - b.x) ^ 2 + (a.z - b.z) ^ 2) end
local function bearing(from, to) return math.atan(to.x - from.x, to.z - from.z) end

-- Height of the eyes above the feet of somebody who stands, or nil.
local function eyesOf(speaker) return speaker.eyes or speaker.height and FACE * speaker.height end

-- Why this speaker is not filmed, or nil.
function M.refuses(speaker, leader)
  local eyes = eyesOf(speaker)
  if not eyes then return "size not known" end
  if eyes < LOW or eyes > HIGH then return string.format("eyes %.1f m high", eyes) end
  if flat(speaker.position, leader) > MOST_APART then return "too far away" end
end

local function covers(eye, face, other)
  local dx, dz = face.x - eye.x, face.z - eye.z
  local far = math.sqrt(dx * dx + dz * dz)
  if far < 1e-3 then return false end
  local along = ((other.x - eye.x) * dx + (other.z - eye.z) * dz) / far
  local aside = math.abs((other.x - eye.x) * dz - (other.z - eye.z) * dx) / far
  return along > -BODY and along < far - BODY and aside < BODY
end

local function isHuge(speaker) return (speaker.height or 0) >= HUGE and eyesOf(speaker) >= HUGE_EYES end

-- What the camera looks at: the face, or the middle of somebody shown whole.
local function faceNow(speaker)
  if isHuge(speaker) then return vec.add(speaker.position, vec.new(0, HUGE_MIDDLE * speaker.height, 0)) end
  return speaker.face or vec.add(speaker.position, vec.new(0, eyesOf(speaker) or USUAL_EYES, 0))
end

local function lensOf(fov) return math.min(ZOOM * fov, LENS) end

-- `fov` is the one the picture is usually drawn with.
local function measure(speaker, leader, fov, face)
  local shown = vec.clamp(SHOWN * (eyesOf(speaker) or USUAL_EYES), LEAST, MOST)
  local distance = math.max(shown / (2 * math.tan(lensOf(fov) / 2)), (speaker.radius or 0) + CLEARANCE)
  local towards = bearing(speaker.position, leader)
  if speaker.facing then
    towards = towards + vec.clamp(wrap(speaker.facing - towards), -TURN_TO_FACE, TURN_TO_FACE)
  end
  return { face = face, shown = shown, distance = distance, towards = towards,
           level = vec.mix(face.y, leader.y + EYES, LEVEL) }
end

local function halfPicture(fov) return math.atan(math.tan(fov / 2) * ASPECT) end

-- The view past the leader, on `side` 1 or -1. Goes out to the side until the leader is clear of the face.
local function overShoulder(m, speaker, leader, fov, side)
  local shown = vec.clamp(SHOULDER_SHOWN * (eyesOf(speaker) or USUAL_EYES), SHOULDER_LEAST, SHOULDER_MOST)
  local apart = flat(m.face, leader)
  local big = (speaker.height or 0) >= BIG
  local behind = big and BIG_BEHIND or BEHIND
  local along = apart + behind
  local lens = math.min(lensOf(fov), 2 * math.atan(shown / 2, along))
  if big then lens = math.min(fov, BIG_LENS, 2 * math.atan(BIG_SHOWN / 2, along)) end
  local out = OUT_LEAST
  while out < OUT_MOST do
    local between = math.atan(out, behind) - math.atan(out, along)
    local clear = math.asin(SHOULDERS / math.sqrt(out * out + behind * behind)) + math.asin(HEAD / along) + FREE
    if between >= math.max(APART * halfPicture(lens), clear) then break end
    out = out + OUT_STEP
  end
  local distance = math.sqrt(along * along + out * out)
  return { over = true, side = side, angle = bearing(m.face, leader) + side * math.atan(out, along), distance = distance, fov = lens,
           level = vec.mix(m.face.y, leader.y + SHOULDER_UP, SHOULDER_LEVEL), aside = side * SHOULDER_ASIDE, turn = math.deg(math.atan(out, along)) }
end

-- The whole of somebody huge, with the leader beside them.
local function wholeOf(m, speaker, leader, fov)
  local lens, list = math.min(fov, BIG_LENS), {}
  for i, degrees in ipairs(HUGE_ANGLES) do
    local angle = bearing(m.face, leader) + math.rad(degrees)
    local turned = speaker.facing and math.deg(math.abs(wrap(speaker.facing - angle))) or 0
    list[i] = { over = true, side = degrees > 0 and 1 or -1, angle = angle, distance = HUGE_SHOWN * speaker.height / (2 * math.tan(lens / 2)),
                fov = lens, level = leader.y + HUGE_LEVEL, aside = 0, turn = math.abs(degrees), cost = FRONT_COST * turned }
  end
  return list
end

-- All views to choose from, in an order that stays the same.
local function views(m, speaker, leader, fov)
  if isHuge(speaker) then return wholeOf(m, speaker, leader, fov) end
  local list = { overShoulder(m, speaker, leader, fov, 1), overShoulder(m, speaker, leader, fov, -1) }
  for _, degrees in ipairs(ANGLES) do
    list[#list + 1] = { side = degrees > 0 and 1 or -1, angle = m.towards + math.rad(degrees), distance = m.distance, fov = lensOf(fov),
                        level = m.level, aside = vec.clamp(degrees / 30, -1, 1) * ASIDE, turn = math.abs(degrees) }
  end
  return list
end

local function eyeOf(face, view, distance)
  return vec.new(face.x + distance * math.sin(view.angle), view.level, face.z + distance * math.cos(view.angle))
end

-- The places for the scout to check, in the order of `views`, and the face they look at.
function M:places(speaker, leader, fov)
  local m = measure(speaker, leader, fov, self.id == speaker.id and self.face or faceNow(speaker))
  local list = {}
  for i, view in ipairs(views(m, speaker, leader, fov)) do list[i] = { angle = i, eye = eyeOf(m.face, view, view.distance) } end
  return list, m.face
end

-- The number of the best view: near the leader's side, near where the camera was, with nobody and no wall in the way.
function M:choose(speaker, leader, face, list, room, from)
  local best, bestCost, current
  for i, view in ipairs(list) do
    local eye = eyeOf(face, view, view.distance)
    local cost = TURN_COST * view.turn + SWING_COST * math.deg(math.abs(wrap(bearing(face, from) - view.angle)))
    cost = cost + (view.cost or 0)
    if not view.over then
      cost = cost + CLOSE_COST
      if not speaker.fades and covers(eye, face, leader) then cost = cost + COVERED end
    end
    for _, other in ipairs(speaker.others or {}) do
      if flat(other.position, leader) > SAME and covers(eye, face, other.position) then
        cost = cost + (speaker.fades and other.model and FADED or COVERED)
      end
    end
    if room[i] then
      cost = cost + CRAMPED * vec.clamp(1 - room[i] / view.distance, 0, 1)
      if view.over and room[i] < NO_ROOM * view.distance then cost = cost + NO_ROOM_COST end
    end
    if i == self.wanted then current = cost end
    if not best or cost < bestCost then best, bestCost = i, cost end
  end
  if not current then return best end
  return bestCost + GAIN < current and best or self.wanted
end

-- `speaker.fades` tells that people in the way can be faded. `leader` is where they stand, `from` where the camera was, `room` the free metres at each of `places`.
-- Returns { position, lookAt, fov, focus = the face } or nil, and whether the shot starts now.
function M:update(speaker, leader, from, fov, room, dt)
  if speaker.id ~= self.id then self.id, self.age, self.angle, self.wanted, self.face = speaker.id, 0, nil, nil, nil end
  self.age = self.age + dt
  if self.age < WAIT_SECONDS then return nil end
  local face, starts = faceNow(speaker), not self.angle
  self.face = starts and face or vec.lerp(self.face, face, 1 - math.exp(-dt / FACE_SECONDS))
  local m = measure(speaker, leader, fov, self.face)
  local list = views(m, speaker, leader, fov)
  if starts then
    self.wanted, self.settled = self:choose(speaker, leader, m.face, list, room, from), 0
  else
    self.settled = self.settled + dt
    local wanted = self.settled >= (self.age < SETTLE_SECONDS and 0 or SETTLE_SECONDS)
                   and self:choose(speaker, leader, m.face, list, room, from) or self.wanted
    if wanted ~= self.wanted then self.wanted, self.settled = wanted, 0 end
  end
  local goal = list[self.wanted]
  if starts then
    self.view, self.speed = { angle = goal.angle, distance = goal.distance, fov = goal.fov, level = goal.level, aside = goal.aside }, {}
  else
    local view = self.view
    for key, value in pairs(view) do
      local to = key == "angle" and value + wrap(goal.angle - value) or goal[key]
      view[key], self.speed[key] = spring(value, self.speed[key] or 0, to, dt, TURN_SECONDS)
    end
  end
  self.angle, self.over, self.leader = self.view.angle, goal.over or false, leader
  local view, t = self.view, vec.clamp((self.age - WAIT_SECONDS) / PUSH_SECONDS, 0, 1)
  local eye = eyeOf(m.face, view, view.distance * (1 - PUSH * t * t * (3 - 2 * t)))
  local shown, ahead = 2 * view.distance * math.tan(view.fov / 2), bearing(eye, m.face)
  local right = vec.new(math.cos(ahead), 0, -math.sin(ahead))
  -- The speaker looks into the picture, to the side where the leader stands.
  local look = vec.add(m.face, vec.add(vec.scale(right, view.aside * shown), vec.new(0, -ABOVE_TEXT * shown, 0)))
  return { position = eye, lookAt = look, fov = view.fov, focus = m.face }, starts
end

-- Whether somebody stands in the foreground of the picture. `pose.drawn` is the field of view it is drawn with.
function M.inFront(pose, face, position)
  local dx, dz = pose.lookAt.x - pose.position.x, pose.lookAt.z - pose.position.z
  local length = math.sqrt(dx * dx + dz * dz)
  if length < 1e-3 then return false end
  local function split(p)
    local x, z = p.x - pose.position.x, p.z - pose.position.z
    return (x * dx + z * dz) / length, math.abs(x * dz - z * dx) / length
  end
  local along, aside = split(position)
  return along > -BODY and along < split(face) - BODY
         and aside - BODY < math.max(along, 0) * math.tan((pose.drawn or pose.fov) / 2) * ASPECT + EDGE
end

-- Fades whoever stands in the foreground while there is a speaker, and brings them back afterwards.
-- Returns a list of { model, opacity }.
function M:clearView(pose, speaker, dt)
  local hidden, list = {}, {}
  for _, other in ipairs(pose and speaker and self.face and speaker.others or {}) do
    local belongs = self.over and flat(other.position, self.leader) <= SAME and flat(pose.position, other.position) > IN_LEADER
    if other.model and not belongs and M.inFront(pose, self.face, other.position) then
      hidden[other.model] = true
      self.faded[other.model] = self.faded[other.model] or 1
    end
  end
  for model, opacity in pairs(self.faded) do
    opacity = opacity + ((hidden[model] and 0 or 1) - opacity) * (1 - math.exp(-dt / FADE_SECONDS))
    if not hidden[model] and opacity > 0.99 then opacity = nil end
    self.faded[model] = opacity
    if opacity then list[#list + 1] = { model = model, opacity = opacity } end
  end
  return list
end

-- Sharp on the face, soft behind it; goes back to the game's own lens after the talk. `face` is nil then.
function M:lens(pose, face, setting, own, dt)
  if face and pose then self.distance = vec.distance(pose.position, face) end
  local wanted = face and setting / F_NUMBER or 0
  self.open = vec.mix(self.open, wanted, 1 - math.exp(-dt / (face and OPEN_SECONDS or CLOSE_SECONDS)))
  if self.open <= 1 / own or not self.distance then
    if not face then self.open = 0 end
    return nil
  end
  return { distance = self.distance, fNumber = 1 / self.open }
end

return M
