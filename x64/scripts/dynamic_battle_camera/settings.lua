local vec = require("dynamic_battle_camera.vec")

local M = {}

-- The cinematic preset. Files in config/DynamicBattleCamera/ hold the others.
M.defaults = {
  floor = 0.24,        -- height of the close shot, the lowest the battle camera goes: 0 low and close, 1 high and far
  ceiling = 0.46,      -- height of the wide shot, the highest it goes
  sway = 14,           -- degrees the camera slowly pans to each side while a shot holds
  intensity = 1.0,     -- how far shots turn, push in and tighten the lens
  shotSeconds = 18,   -- longest a shot is held before the next one
  side = 60,           -- how far round the side shot stands, in degrees; 0 keeps every shot behind the leader
  dolly = 0.9,         -- metres the camera slowly moves closer and further away while a shot holds
  lens = 46,           -- widest vertical field of view in battle, in degrees
  focus = 1.0,         -- how much the background blurs as a fight goes on; 0 leaves the picture to the game
  punch = true,        -- a quick push in when the target takes a big hit
  spells = true,       -- pull back when a spell of the leader's that hits several targets goes off
  reactions = true,    -- show party members in trouble, and tighten the shots when a tough enemy is almost beaten
  weaponShots = true,  -- film a leader with a ranged weapon from behind, and move in on one who fights up close
  behind = true,       -- go back behind the leader after a short fight
  intro = true,        -- open fights with large enemies with a sweep down
  explore = true,      -- the camera over the leader's shoulder outside battle
  exploreDistance = 4.6,  -- metres between it and a leader who stands still
  playerFollow = true, -- turn that camera behind a leader who runs across the picture or towards it
  talk = true,         -- whoever the leader talks to, over the leader's shoulder
  seeThrough = true,   -- draw party members and enemies who cover the leader see-through
  presetKey = "F8",    -- key that switches to the next preset, "" for none
  probe = false,       -- log what the director would do and never move the camera
}

local ranges = { floor = { 0, 1 }, ceiling = { 0, 1 }, sway = { 0, 30 }, intensity = { 0, 1.5 },
                 shotSeconds = { 3, 60 }, side = { 0, 85 }, dolly = { 0, 2 }, lens = { 20, 120 },
                 focus = { 0, 2 }, exploreDistance = { 2, 5.7 } }

-- `user` may name a preset; its own values win over the preset's. `loadPreset(name)` returns the preset's
-- table or nil. Invalid values are ignored and reported.
function M.resolve(user, loadPreset)
  local result, problems = {}, {}
  for key, value in pairs(M.defaults) do result[key] = value end

  local function apply(values)
    for key, value in pairs(type(values) == "table" and values or {}) do
      if key == "preset" then
        -- handled below
      elseif M.defaults[key] == nil then
        problems[#problems + 1] = "unknown setting: " .. tostring(key)
      elseif type(value) ~= type(M.defaults[key]) or value ~= value then
        problems[#problems + 1] = "wrong type for setting: " .. key
      else
        local range = ranges[key]
        result[key] = range and vec.clamp(value, range[1], range[2]) or value
      end
    end
  end

  local name = type(user) == "table" and user.preset or nil
  if name ~= nil then
    local preset = type(name) == "string" and name:match("^[%w_-]+$") and loadPreset and loadPreset(name)
    if preset then apply(preset) else problems[#problems + 1] = "preset not found: " .. tostring(name) end
  end
  apply(user)

  if result.floor > result.ceiling then
    problems[#problems + 1] = "floor is above ceiling; using the floor for both"
    result.ceiling = result.floor
  end
  return result, problems
end

return M
