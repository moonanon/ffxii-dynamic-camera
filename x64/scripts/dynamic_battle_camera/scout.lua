-- Finds room for the camera. Tries places around the leader with the game's wall check, one after the
-- other, and moves a shot to an open one when a wall leaves it no room.
--   place = { angle = degrees from straight behind the leader, eye = position,
--             shows = how much of the pair is in the picture from an eye, 0 to 1 (optional) }
local vec = require("dynamic_battle_camera.vec")

local M = {}
M.__index = M

local FRAMES_PER_PLACE = 2       -- the game's thread needs time to answer
local ENOUGH = 3.4               -- metres between the leader and the camera that make a good shot
local CRAMPED = 0.8              -- share of that below which the shot moves
local PATIENCE_SECONDS = 0.5     -- a pillar passing by is no reason to move
local SETTLE_SECONDS = 3         -- between two moves
local CALM_SECONDS = 10         -- the same among many enemies or with a large one
local TIGHT, ROOMY, TIGHT_SECONDS = 2.4, 3.2, 5  -- metres of room below which the shot goes up, above which it comes down, at least so long
local GAIN = 0.5                 -- metres a new place must add
local MISS_COST = 4              -- metres it is worth to have the whole pair in the picture
local CROSS_COST = 1.5           -- and staying on the same side in the opening of a fight, so that the leader does not cross the picture
local TURN_COST = 0.008          -- metres a degree of turning is worth

function M.new() return setmetatable({}, M):reset() end

function M:reset()
  self.places, self.room, self.index, self.frames, self.sinceMove = {}, {}, 1, 0, CALM_SECONDS
  self.missing = {}
  return self
end

-- Places must keep their order from call to call.
function M:aim(places)
  if #places ~= #self.places then self.room, self.missing, self.index, self.frames = {}, {}, 1, 0 end
  self.places = places
end

-- Call once per frame. `answer` is false when nothing was checked, true when the way was free, or where a
-- wall stopped it. Returns the next position to check from `pivot`, or nil.
function M:step(pivot, answer)
  local place = self.places[self.index]
  if not place then return nil end
  if self.frames >= FRAMES_PER_PLACE and self.asked then
    if answer then
      self.room[self.index] = vec.distance(self.asked.pivot, answer == true and self.asked.eye or answer)
      -- With the way free, the shot itself steps back until the pair fits.
      self.missing[self.index] = answer ~= true and place.shows and 1 - place.shows(answer) or 0
    end
    self.index, self.frames = self.index % #self.places + 1, 0
    place = self.places[self.index]
  end
  if self.frames == 0 then self.asked = { pivot = pivot, eye = place.eye } end
  self.frames = self.frames + 1
  return self.asked.eye
end

-- The value of `list` at `angle`, from the places on both sides of it; nil until those were checked.
function M:between(list, angle)
  local below, above
  for i, place in ipairs(self.places) do
    if place.angle <= angle and (not below or place.angle > self.places[below].angle) then below = i end
    if place.angle >= angle and (not above or place.angle < self.places[above].angle) then above = i end
  end
  below, above = below or above, above or below
  local a, b = list[below], list[above]
  if not a or not b then return nil end
  local span = self.places[above].angle - self.places[below].angle
  return span == 0 and a or vec.mix(a, b, (angle - self.places[below].angle) / span)
end

-- Metres of room at `angle`.
function M:roomAt(angle) return self:between(self.room, angle) end

local function worth(room, missing) return math.min(room, ENOUGH) - MISS_COST * missing end

-- Sets `shot.tight` while walls leave so little room that the camera had better look down.
function M:watchRoom(shot, room, dt)
  shot.tightFor = shot.tight and (shot.tightFor or 0) + dt or 0
  if not room then return end
  if room < TIGHT then shot.tight = true
  elseif room > ROOMY and shot.tightFor >= TIGHT_SECONDS then shot.tight = nil end
end

-- Sets `shot.turn`, the angle to film from, when the shot has no room at `angle` or loses the enemy there.
function M:place(shot, angle, dt)
  self.sinceMove = self.sinceMove + dt
  local room = self:roomAt(angle)
  self:watchRoom(shot, room, dt)
  local now = room and worth(room, self:between(self.missing, angle))
  if not now or now >= CRAMPED * ENOUGH then shot.cramped = 0; return end
  shot.cramped = (shot.cramped or 0) + dt
  local fresh = shot.age < 0.3
  if not fresh and (shot.cramped < PATIENCE_SECONDS or self.sinceMove < ((shot.crowd or shot.calm) and CALM_SECONDS or SETTLE_SECONDS)) then return end

  local best, bestScore
  for i, place in ipairs(self.places) do
    local free = worth(self.room[i] or 0, self.missing[i] or 0)
    local turn = math.abs((place.angle - angle + 180) % 360 - 180)
    local crosses = shot.opening and place.angle * angle < 0
    local score = free - TURN_COST * turn - (crosses and CROSS_COST or 0)
    if free >= now + GAIN and (not best or score > bestScore) then best, bestScore = place, score end
  end
  if not best then return end
  shot.turn, shot.side, shot.rest, shot.cramped = best.angle, best.angle >= 0 and 1 or -1, 0, 0
  self.sinceMove = 0
end

return M
