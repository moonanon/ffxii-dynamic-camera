local settings = require("dynamic_battle_camera.settings")
local addresses = require("dynamic_battle_camera.game.addresses")
local observer = require("dynamic_battle_camera.game.observer")
local cameraPort = require("dynamic_battle_camera.game.camera_port")
local lensPort = require("dynamic_battle_camera.game.lens_port")
local veilPort = require("dynamic_battle_camera.game.veil_port")
local app = require("dynamic_battle_camera.app")
local presets = require("dynamic_battle_camera.presets")
local guard = require("dynamic_battle_camera.guard")

local CONFIG_PATH = config.path .. "/DynamicBattleCamera.json"
local PRESET_FOLDER = config.path .. "/DynamicBattleCamera/"

local function log(text) print("Dynamic Battle Camera: " .. text) end

if not (checkMinVersion and checkMinVersion(1, 9, 8)) then
  log("LUA Loader 1.9.8 or higher is required.")
  return
end

local function loadPreset(name) return config.loadJson(PRESET_FOLDER .. name .. ".json") end
local function fileExists(path)
  local file = io.open(path)
  if file then file:close() end
  return file ~= nil
end

local user = config.loadJson(CONFIG_PATH)
-- A config with a typo in it reads as nothing; leave it for the player to fix.
local canSave = type(user) == "table" or not fileExists(CONFIG_PATH)
local options, problems = settings.resolve(user, loadPreset)
for _, problem in ipairs(problems) do log(problem) end

local camera = cameraPort.new(memory, addresses)
local installed, reason = camera:install()
if not installed then
  log("not started: " .. reason .. ".")
  return
end

local veil = veilPort.new(memory, addresses)
local canVeil, veilReason = veil:install()
if not canVeil then log("party members stay solid: " .. veilReason .. ".") end

local mod = app.new(observer.new(memory, addresses), camera, options, log, lensPort.new(memory, addresses), canVeil and veil or nil)
local guarded = guard.new(mod, log)

local switcher = presets.new(user, loadPreset, function(values)
  return canSave and config.saveJson(CONFIG_PATH, values)
end)
local presetKey = options.presetKey ~= "" and input.key["KEY_" .. options.presetKey:upper()] or nil
if options.presetKey ~= "" and not presetKey then log("unknown key for presetKey: " .. options.presetKey) end
local presetKeyDown = false

local function pollPresetKey()
  local down = input.getKeyPressed(presetKey)
  if down and not presetKeyDown and not camera:isFreeCameraOn() then  -- Free Camera has its own F8
    local name, values, saved = switcher:next()
    mod:applySettings(values)
    message.print(message.convert(presets.title(name)), 2000)
    log("preset " .. name .. (saved and "" or ", not saved"))
  end
  presetKeyDown = down
end

local previous
event.registerEventAsync("onFlip", function()
  local now = event.getClock()
  local dt = previous and (now - previous) / 1e6 or 0
  previous = now
  if presetKey then pollPresetKey() end
  guarded:frame(dt)
end)

event.registerEventAsync("onMapJump", function() mod:reset() end)

log("started" .. (options.probe and " in probe mode." or "."))
