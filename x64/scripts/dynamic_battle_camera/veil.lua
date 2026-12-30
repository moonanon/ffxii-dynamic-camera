-- Who stands between the camera and the leader, and how solid each should be drawn.
-- Never touches game memory.
local vec = require("dynamic_battle_camera.vec")

local M = {}
M.__index = M

local FAINT, FAINT_WALKING, FAINT_ENEMY = 0.3, 0.15, 0.55  -- how solid someone in the way is drawn: in a fight, outside one, an enemy
local TOO_LARGE = 4              -- metres: the leader's own enemy stays solid if this tall
local FAINT_INSIDE = 0.12        -- somebody the camera is in
local FADE_SECONDS = 0.2         -- time constant
local WAIT_SECONDS = 0.25        -- someone passing by does not fade
local CLOSE = 1.6                -- metres from the camera within which anyone in the picture is too big
local SLACK = 0.15               -- metres someone already faint has to move further out before they come back
local HEIGHT, HALF_WIDTH = 1.7, 0.35
local WIDE, BELOW = 0.75, 0.35   -- edges of the picture: tangent to the side, radians below the leader's feet
local BESIDE = 0.4               -- metres in front of the leader from which someone counts as next to them

function M.new() return setmetatable({ shown = {} }, M) end

function M:reset() self.shown = {} end

-- Whether `actor` covers `leader`, or fills the picture, as seen from `eye`, and whether it is the latter.
function M.covers(eye, leader, actor, slack)
  slack = slack or 0
  local x, z = leader.position.x - eye.x, leader.position.z - eye.z
  local far = math.sqrt(x * x + z * z)
  if far < 1e-3 then return false end
  local ax, az = actor.position.x - eye.x, actor.position.z - eye.z
  local along, aside = (ax * x + az * z) / far, math.abs(ax * z - az * x) / far
  if along <= 0 or along > far - BESIDE + slack then return false end
  local share, half = along / far, math.max(actor.radius or HALF_WIDTH, 0.25)
  local top = actor.position.y + (actor.height or HEIGHT) + slack
  if aside <= half + HALF_WIDTH * share + slack and top > vec.mix(eye.y, leader.position.y, share) then return true end
  if math.sqrt(ax * ax + az * az) > CLOSE + slack or aside - half > WIDE * along + slack then return false end
  local fills = top > eye.y - along * math.tan(math.atan(eye.y - leader.position.y, far) + BELOW)
  return fills, fills
end

-- Whether the camera is in the body of `actor`.
function M.contains(eye, actor, slack)
  local x, z, half = actor.position.x - eye.x, actor.position.z - eye.z, (actor.radius or HALF_WIDTH) + (slack or 0)
  return x * x + z * z < half * half and actor.position.y + (actor.height or HEIGHT) > eye.y
end

-- `keep` is the id of someone the shot is about, `target` of the enemy the leader fights. Without an eye everyone turns solid again.
-- Returns a list of { model, opacity }.
function M:update(eye, snapshot, keep, dt, target)
  local list, seen = {}, {}
  local function add(actor, faint)
    local was = self.shown[actor.id] or { opacity = 1, waited = 0 }
    local covering, close, inside = false, false, false
    if eye and actor.id ~= snapshot.leader.id and actor.id ~= keep then
      covering, close = M.covers(eye, snapshot.leader, actor, was.fading and SLACK)
      inside = M.contains(eye, actor, was.fading and SLACK)
      if inside then covering, close, faint = true, true, FAINT_INSIDE end
    end
    local now = { waited = covering and was.waited + dt or 0 }
    now.fading = covering and (was.fading or close or now.waited >= WAIT_SECONDS) or false
    now.opacity = was.opacity + ((now.fading and faint or 1) - was.opacity) * (1 - math.exp(-dt / FADE_SECONDS))
    if not actor.model or not covering and now.opacity > 0.99 then return end
    seen[actor.id] = now
    if now.opacity < 0.999 then list[#list + 1] = { model = actor.model, opacity = now.opacity } end
  end
  for _, actor in ipairs(snapshot and snapshot.party or {}) do add(actor, snapshot.inCombat and FAINT or FAINT_WALKING) end
  for _, enemy in ipairs(snapshot and snapshot.enemies or {}) do
    if (enemy.height or 0) < TOO_LARGE or enemy.id ~= target then add(enemy, FAINT_ENEMY) end
  end
  self.shown = seen
  return list
end

return M
