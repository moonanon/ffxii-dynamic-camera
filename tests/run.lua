-- usage (from the repo root): lua tests/run.lua
package.path = "x64/scripts/?.lua;tests/?.lua;" .. package.path
local vec = require("dynamic_battle_camera.vec")
local settings = require("dynamic_battle_camera.settings")
local director = require("dynamic_battle_camera.director")
local framing = require("dynamic_battle_camera.framing")
local rig = require("dynamic_battle_camera.rig")
local at = require("dynamic_battle_camera.game.addresses")
local observer = require("dynamic_battle_camera.game.observer")
local cameraPort = require("dynamic_battle_camera.game.camera_port")
local app = require("dynamic_battle_camera.app")
local presets = require("dynamic_battle_camera.presets")
local scout = require("dynamic_battle_camera.scout")
local fake = require("fake_memory")

local failed, passed = 0, 0
local function test(name, fn)
  local ok, err = xpcall(fn, debug.traceback)
  if ok then passed = passed + 1 else failed = failed + 1; print("FAIL " .. name .. "\n" .. err) end
end
local function near(a, b, e) assert(math.abs(a - b) <= (e or 1e-3), a .. " is not near " .. b) end
local function eq(a, b) assert(a == b, tostring(a) .. " ~= " .. tostring(b)) end

local defaults = settings.resolve({})
local behind = settings.resolve({ side = 0, shotSeconds = 8 })
local function actor(id, x, z, target)
  return { id = id, position = vec.new(x, 0, z), target = target, action = 0, hp = 100 }
end
-- Leader 1 fights enemy 9, ally 2 fights enemy 10.
local function battle(changes)
  local s = { party = { actor(1, 0, 0, 9), actor(2, -2, 1, 10) },
              enemies = { actor(9, 0, -5, 1), actor(10, 4, -5, 2) }, inCombat = true }
  s.leader = s.party[1]
  if changes then changes(s) end
  return s
end
local function peace(s) s.enemies, s.inCombat = {}, false end

-- A stand-in for the game's follow camera around a leader at `at`.
local function native(yaw, tilt, at)
  at = at or vec.new(0, 0, 0)
  local distance = 2.8 + 6 * tilt  -- the game's own curve
  local height = 1.3 + 0.205 * distance * distance - 0.995 * distance + 0.4788
  local look = vec.add(at, vec.new(0, 1.3, 0))
  return { position = vec.add(look, vec.new(distance * math.sin(yaw), height - 1.3, distance * math.cos(yaw))),
           lookAt = look, fov = 0.8, roll = 0 }
end

local function onScreen(pose, p)
  local f = vec.sub(pose.lookAt, pose.position); f = vec.scale(f, 1 / vec.length(f))
  local d = vec.sub(p, pose.position)
  local depth = d.x * f.x + d.y * f.y + d.z * f.z
  local n = math.sqrt(f.x * f.x + f.z * f.z)
  local side = math.abs(d.x * f.z / n - d.z * f.x / n)
  return depth > 0 and side / depth <= math.tan(pose.fov / 2) * 16 / 9
end

test("settings: override, clamp and rejection", function()
  local s, p = settings.resolve({ shotSeconds = 999, intensity = "x", nope = 1 })
  eq(s.intensity, 1.0); eq(s.shotSeconds, 60); eq(#p, 2)
end)

test("settings: floor and ceiling set the shot heights, and a floor above the ceiling wins", function()
  local function heights(user)
    local s, p = settings.resolve(user)
    local function tilt(kind) return framing.compose({ kind = kind, target = 9, side = 1, age = 0, rest = 0, pan = 1 }, battle(), s).tilt end
    return tilt("duel"), tilt("party"), #p
  end
  local low, high = heights({})
  eq(low, 0.24); eq(high, 0.46)
  low, high = heights({ floor = 0.35, ceiling = 0.6 })
  eq(low, 0.35); eq(high, 0.6)
  local problems
  low, high, problems = heights({ floor = 0.7 })
  eq(low, 0.7); eq(high, 0.7); eq(problems, 1)
end)

local function readPreset(name)
  local file = io.open("x64/scripts/config/DynamicBattleCamera/" .. name .. ".json")
  if not file then return nil end
  local values = {}
  for key, value in file:read("a"):gmatch('"(%w+)":%s*([%w.]+)') do
    if value == "true" or value == "false" then values[key] = value == "true" else values[key] = tonumber(value) end
  end
  file:close()
  return values
end

test("settings: presets load, own values win, and an unknown or unsafe name is reported", function()
  local s, p = settings.resolve({ preset = "tactical", floor = 0.7 }, readPreset)
  eq(s.floor, 0.7); eq(s.ceiling, 1.0); eq(#p, 0)
  for _, name in ipairs({ "nope", "../tactical" }) do
    s, p = settings.resolve({ preset = name }, readPreset)
    eq(#p, 1); eq(s.floor, settings.defaults.floor)
  end
  s = settings.resolve({ preset = "cinematic" }, readPreset)
  for key, value in pairs(settings.defaults) do eq(s[key], value) end
end)

test("director: combat must persist to enter and stay gone to leave", function()
  local d = director.new(defaults)
  eq(d:update(battle(), 0.1), nil)
  d:update(battle(peace), 0.1)
  eq(d:update(battle(), 0.1), nil)
  eq(d:update(battle(), 0.1).kind, "side")
  assert(d:update(battle(peace), 0.5))
  eq(d:update(battle(peace), 0.5), nil)
end)

test("director: unreadable state ends the shot at once", function()
  local d = director.new(defaults)
  d:update(battle(), 1); eq(d:update(nil, 0.01), nil)
end)

test("director: with the side shot off, a long fight alternates duel and party shots without cutting fast or changing side", function()
  local d, kinds, last, since = director.new(behind), {}, nil, 0
  for i = 1, 600 do
    local shot = d:update(battle(function(s)
      s.party[1].action = i // 7; s.party[2].action = i // 5; s.enemies[1].action = i // 9
    end), 0.1)
    since = since + 0.1
    if shot and shot ~= last then
      if last then assert(since >= 1.9, "cut after " .. since); eq(shot.side, last.side) end
      kinds[shot.kind] = (kinds[shot.kind] or 0) + 1
      last, since = shot, 0
    end
    if shot then eq(shot.target, 9) end
  end
  assert(kinds.duel >= 4 and kinds.party >= 4 and kinds.duel + kinds.party <= 14)
end)

test("director: retargeting re-aims the same shot; a dead target waits, then falls to the nearest", function()
  local d = director.new(behind)
  for _ = 1, 60 do d:update(battle(), 0.1) end
  local shot = d.shot
  eq(shot.kind, "duel")
  d:update(battle(function(s) s.party[1].target = 10 end), 0.1)
  eq(d.shot, shot); eq(shot.target, 10)
  local function dead(s) s.party[1].target = nil; table.remove(s.enemies, 2) end
  d:update(battle(dead), 0.1); eq(shot.target, 10)
  for _ = 1, 9 do d:update(battle(dead), 0.1) end
  eq(shot.target, 9)
end)

test("director: a leader fighting alone never gets a party shot", function()
  for _, options in ipairs({ defaults, behind }) do
    local d, seen = director.new(options), {}
    for _ = 1, 300 do
      local shot = d:update(battle(function(s) table.remove(s.party, 2) end), 0.1)
      if shot then seen[shot.kind] = true end
    end
    eq(seen.party, nil); eq(seen.duel, true); eq(seen.side or false, options.side > 0)
  end
end)

test("director: a long fight is mostly filmed from the side, on one side, without cutting fast", function()
  local d, time, last = director.new(defaults), {}, nil
  for _ = 1, 1200 do
    local shot = d:update(battle(), 0.1)
    if shot then
      time[shot.kind] = (time[shot.kind] or 0) + 0.1
      if last and shot ~= last then assert(last.age >= 1.9); eq(shot.side, last.side) end
      last = shot
    end
  end
  assert(time.side > 60 and time.duel > 10 and time.party > 10, time.side .. " " .. time.duel .. " " .. time.party)
end)

test("director: turning the side shot off in a fight goes back behind the leader", function()
  local options = settings.resolve({})
  local d = director.new(options)
  repeat d:update(battle(), 0.1) until d.shot and d.shot.kind == "side"
  options.side = 0
  eq(d:update(battle(), 0.1).kind, "duel")
end)

test("director: a much bigger hit than usual punches in, but not again right away", function()
  local d, hp, punches = director.new(defaults), 10000, 0
  local function hit(size)
    hp = hp - size
    for _ = 1, 10 do
      d:update(battle(function(s) s.enemies[1].hp = hp end), 0.1)
      if d:takePunch() then punches = punches + 1 end
    end
  end
  for _ = 1, 8 do hit(100) end
  eq(punches, 0); hit(400); eq(punches, 1); hit(500); eq(punches, 1)
  for _ = 1, 8 do hit(100) end
  hit(600); eq(punches, 2)
  d:update(battle(function(s) s.party[1].target = 10; s.enemies[2].hp = 1 end), 0.1); eq(d:takePunch(), false)
end)

test("framing: the camera stands behind the leader, and a lost target gives no goal", function()
  for _, kind in ipairs({ "duel", "party" }) do
    for _, side in ipairs({ 1, -1 }) do
      local goal = framing.compose({ kind = kind, target = 9, side = side, age = 60, rest = 60, pan = 1 }, battle(), defaults)
      assert(math.cos(goal.yaw) > 0.7, kind)
    end
    eq(framing.compose({ kind = kind, target = 77, side = 1, age = 0, rest = 0, pan = 1 }, battle(), defaults), nil)
  end
end)

-- Runs the rig against the stand-in follow camera and returns the last pose and yaw.
local function drive(r, state, seconds, engaged, check)
  local dt = 1 / 60
  for _ = 1, seconds * 60 do
    if state.velocity then state.at = vec.add(state.at, vec.scale(state.velocity, dt)) end
    local n = native(state.yaw, state.tilt, state.at)
    local follow = { yaw = state.yaw, tilt = state.tilt, input = state.input }
    r:trackPlayer(n, follow, dt)
    local yaw, tilt = r:steer(follow, engaged, dt)
    if yaw then state.yaw, state.tilt = yaw, tilt end
    state.shown = r:pose(n, engaged, dt) or n
    if check then check(state) end
  end
end
local function hero(rest) return framing.compose({ kind = "duel", target = 9, side = 1, age = 0, rest = rest or 0, pan = 1 }, battle(), defaults) end

test("rig: swings from any side to a shot showing the leader and the target", function()
  for i = 0, 15 do
    local r, state = rig.new(), { yaw = i * math.pi / 8, tilt = 0.6 }
    r:aim(hero())
    drive(r, state, 8, true)
    near(math.cos(state.yaw - hero().yaw), 1, 0.01)
    near(state.tilt, hero().tilt, 0.02)
    assert(onScreen(state.shown, vec.new(0, 1, 0)), "leader off screen from " .. i)
    assert(onScreen(state.shown, vec.new(0, 1, -5)), "target off screen from " .. i)
    assert(state.shown.fov < 0.75)
  end
end)

test("rig: a party shot shows leader, enemy and allies wherever the allies stand", function()
  for _, ally in ipairs({ { -3, -4 }, { 3, -4 }, { -3, 0 }, { 3, 0 }, { -4, -2 }, { 4, -2 }, { -1.5, 2 }, { 1.5, 2 } }) do
    local s = battle(function(b) b.party[2].position = vec.new(ally[1], 0, ally[2]) end)
    local r, state = rig.new(), { yaw = 1, tilt = 0.6 }
    r:aim(framing.compose({ kind = "party", target = 9, side = framing.side(s, 9, 1), age = 0, rest = 0, pan = 1 }, s, defaults))
    drive(r, state, 6, true)
    for _, a in ipairs({ s.party[1], s.party[2], s.enemies[1] }) do
      assert(onScreen(state.shown, vec.add(a.position, vec.new(0, 1, 0))),
             "actor " .. a.id .. " off screen, ally at " .. ally[1] .. "," .. ally[2])
    end
  end
end)

test("framing: the camera rests before it pans, and never pans past the limit", function()
  local function yaw(rest, pan)
    local shot = { kind = "duel", target = 9, side = 1, age = rest, rest = rest, pan = pan }
    return math.deg(framing.compose(shot, battle(), defaults).yaw)
  end
  for rest = 0, 3, 0.5 do eq(yaw(rest, 1), yaw(0, 1)) end
  assert(yaw(6, 1) > yaw(0, 1) + 3); assert(yaw(6, -1) < yaw(0, -1) - 3)
  for rest = 0, 200 do assert(math.abs(yaw(rest, 1) - yaw(0, 1)) <= 14.001) end
end)

test("director: a new target or shot restarts the rest", function()
  local d = director.new(defaults)
  for _ = 1, 60 do d:update(battle(), 0.1) end
  assert(d.shot.rest > 0)
  d:update(battle(function(s) s.party[1].target = 10 end), 0.1)
  eq(d.shot.rest, 0)
end)

test("rig: every preset keeps leader and enemy on screen in both shots through a full sway", function()
  for _, name in ipairs({ "cinematic", "tactical" }) do
    local options, problems = settings.resolve({ preset = name }, readPreset)
    eq(#problems, 0)
    for _, kind in ipairs({ "duel", "party" }) do
      for _, side in ipairs({ 1, -1 }) do
        local r, state, clock = rig.new(), { yaw = 1, tilt = 0.6 }, 0
        local lowest, highest = math.huge, -math.huge
        local function step()
          r:aim(framing.compose({ kind = kind, target = 9, side = side, age = clock, rest = clock, pan = side }, battle(), options))
          clock = clock + 0.1
          drive(r, state, 0.1, true)
        end
        for _ = 1, 60 do step() end
        for _ = 1, 200 do
          local before = state.yaw
          step()
          local turn = (state.yaw - before + math.pi) % (2 * math.pi) - math.pi
          assert(math.abs(turn) < math.rad(0.7), "sway too fast")
          local angle = math.deg((state.yaw + math.pi) % (2 * math.pi) - math.pi)
          lowest, highest = math.min(lowest, angle), math.max(highest, angle)
          assert(onScreen(state.shown, vec.new(0, 1, 0)), name .. " " .. kind .. ": leader off screen")
          assert(onScreen(state.shown, vec.new(0, 1, -5)), name .. " " .. kind .. ": enemy off screen")
        end
        near(highest - lowest, 2 * options.sway, 2)
      end
    end
  end
end)

test("rig: enters and leaves without a jump and restores the native tilt", function()
  local r, state, last = rig.new(), { yaw = 2, tilt = 0.6 }, nil
  local function smooth(s)
    if last then assert(vec.distance(s.shown.position, last) < 0.35, "jump") end
    last = s.shown.position
  end
  r:aim(hero())
  drive(r, state, 5, true, smooth)
  drive(r, state, 5, false, smooth)
  near(state.tilt, 0.6, 0.01)
  eq(r:pose(native(0, 0.5), false, 0.1), nil)
end)

test("rig: never turns the camera while the player turns it or runs", function()
  for _, state in ipairs({ { yaw = 2, tilt = 0.6, input = true },
                           { yaw = 2, tilt = 0.6, at = vec.new(0, 0, 0), velocity = vec.new(5, 0, 0) } }) do
    local r = rig.new()
    drive(r, state, 0.5, false)
    r:aim(hero())
    drive(r, state, 3, true)
    eq(state.yaw, 2); eq(state.tilt, 0.6)
  end
end)

test("rig: a new leader is reached in one glide, already from behind, with no jump and no spin after", function()
  for i = 0, 15 do
    local a = i * math.pi / 8
    local place = vec.new(7 * math.sin(a), 0, -5 + 7 * math.cos(a))  -- anywhere around the enemy
    local swapped = battle(function(s) s.leader = s.party[2]; s.leader.position = place; s.leader.target = 9 end)
    local r, state = rig.new(), { yaw = 1, tilt = 0.6 }
    r:aim(hero())
    drive(r, state, 5, true)
    local last, heading, travelled
    local function smooth(s)
      local p, view = s.shown.position, vec.sub(s.shown.lookAt, s.shown.position)
      local h = math.atan(view.x, view.z)
      if last then
        assert(vec.distance(p, last) < 0.8, "jump of " .. vec.distance(p, last) .. " at " .. i)
        local turn = (h - heading + math.pi) % (2 * math.pi) - math.pi
        assert(math.abs(turn) < math.rad(5.5), "spin of " .. math.deg(turn) .. " at " .. i)
        travelled = (travelled or 0) + turn
      end
      last, heading = p, h
    end
    drive(r, state, 0.1, true, smooth)
    travelled = 0
    r:aim(framing.compose({ kind = "duel", target = 9, side = 1, age = 0, rest = 0, pan = 1 }, swapped, defaults))
    r:glide()
    state.at = place
    drive(r, state, 1.6, true, smooth)
    assert(math.abs(travelled) < math.rad(230), "turned the long way at " .. i)
    assert(onScreen(state.shown, vec.add(place, vec.new(0, 1, 0))), "new leader off screen at " .. i)
    assert(onScreen(state.shown, vec.new(0, 1, -5)), "enemy off screen at " .. i)
    local arrived = heading
    drive(r, state, 2, true, smooth)
    near(math.cos(heading - arrived), 1, 0.002)
  end
end)

test("rig: a jump of the game's camera glides even before the leader change is known", function()
  local r, state = rig.new(), { yaw = 1, tilt = 0.6 }
  r:aim(hero())
  drive(r, state, 5, true)
  local before = state.shown.position
  state.at = vec.new(6, 0, 3)
  drive(r, state, 1 / 60, true)
  assert(vec.distance(before, state.shown.position) < 0.5)
end)

-- A field scene in fake memory: Vaan leads, Fran follows, one enemy targets Vaan.
local POOL, UNITS, POSES, ENEMY_RECORD = 0x30000000, 0x31000000, 0x32000000, 0x33000000
local function scene()
  local m = fake.new()
  local s, a, u, h = at.save, at.actors, at.unit, at.handles
  m:putU16(at.imageBase, 0x5A4D)
  m:putBytes(at.signature.address, at.signature.bytes)
  m:putBytes(at.camera.applyHook, at.camera.applyOriginal)
  m:putBytes(at.camera.selectSite, at.camera.selectOriginal)
  m:putU8(at.state.gameState, 2); m:putU32(at.state.mapLoadState, 1)
  m:putU64(s.pointer, s.party); m:putU32(s.party, s.marker)
  for i, id in ipairs({ 0, 2, 0xFF, 0xFF }) do m:putU16(s.party + s.slots + 2 * (i - 1), id) end
  m:putU8(s.party + s.leader, 0)
  m:putU64(a.poolPointer, POOL); m:putS32(a.count, 3)
  local list = 0x34000000
  m:putU8(h.gate, 0x10); m:putU64(h.manager, 1); m:putU64(h.manager + 8, list)
  m:putU8(h.manager + 0x10, 1); m:putS32(h.manager + 0x20, 3); m:putS32(list, 3)
  local records = { s.party + s.records, s.party + s.records + 2 * s.recordSize, ENEMY_RECORD }
  local xs = { 0, 2, 5 }
  for i = 0, 2 do
    local act, unit, pos = POOL + i * a.stride, UNITS + i * 0x200, POSES + i * 0x100
    m:putU8(act, 0x10); m:putU64(act + a.unit, unit); m:putU64(act + a.record, records[i + 1])
    m:putS32(records[i + 1] + a.recordHp, 100)
    m:putU8(unit + u.kind, 3 << 5); m:putU16(unit + u.generation, 7)
    m:putU64(unit + u.actor, act); m:putU64(unit + u.position, pos); m:putU64(list + 8 + 8 * i, unit)
    m:putFloat(pos, xs[i + 1])
  end
  m:putU8(ENEMY_RECORD + a.recordSide, 1)
  m:putU32(POOL + 2 * a.stride + a.targetHandle, 7 << 20)
  local c = at.camera.gameplay
  m:putFloat(c + 0x08, 0.8); m:putFloat(c + 0x94, 5); m:putFloat(c + 0x98, 8); m:putFloat(c + 0xA4, 1)
  local f = at.follow
  m:putU32(f.workId, 1)
  local work = f.works + f.workSize + f.camera
  m:putU32(work + f.playerControl, 1); m:putFloat(work + f.yaw, 3); m:putFloat(work + f.tilt, 0.6)
  return m, work
end

test("observer: reads leader, party and the engaged enemy", function()
  local m = scene()
  local snap = assert(observer.new(m:api(), at):sample(0.1))
  eq(#snap.party, 2); eq(#snap.enemies, 1); eq(snap.inCombat, true)
  eq(snap.leader.id, POOL); near(snap.enemies[1].position.x, 5)
end)

test("observer: dead, stale-handle and idle enemies are not engaged", function()
  for _, change in ipairs({
    function(m) m:putS32(ENEMY_RECORD + at.actors.recordHp, 0) end,
    function(m) m:putU32(POOL + 2 * at.actors.stride + at.actors.targetHandle, 8 << 20) end,
    function(m) m:putU32(POOL + 2 * at.actors.stride + at.actors.targetHandle, 0) end,
    function(m) m:putU8(POOL + 2 * at.actors.stride, 0) end,
  }) do
    local m = scene(); change(m)
    eq(assert(observer.new(m:api(), at):sample(0.1)).inCombat, false)
  end
end)

test("observer: no snapshot while loading or before a save is loaded", function()
  local m = scene(); m:putU32(at.state.mapLoadState, 0)
  eq(observer.new(m:api(), at):sample(0.1), nil)
  m = scene(); m:putU32(at.save.party, 0)
  eq(observer.new(m:api(), at):sample(0.1), nil)
end)

test("camera port: refuses an unknown build or an already hooked site", function()
  local m = scene(); m:putU8(at.signature.address, 0)
  eq(cameraPort.new(m:api(), at):install(), false)
  m = scene(); m:putU8(at.camera.applyHook, 0xE9)
  eq(cameraPort.new(m:api(), at):install(), false)
end)

local function running(options)
  local m, work = scene()
  local api, symbols = m:api()
  local port = cameraPort.new(api, at)
  assert(port:install())
  m:putU32(symbols.dbc_gameplay, 1)
  local mod = app.new(observer.new(api, at), port, settings.resolve(options), function() end)
  local function run(seconds) for _ = 1, seconds * 60 do mod:frame(1 / 60) end end
  local function active() return m:getU32(symbols.dbc_active) ~= 0 end
  return m, mod, run, active, symbols, work
end

test("app: combat engages the camera, and its end restores the native one", function()
  local m, _, run, active, _, work = running({})
  local f = at.follow
  run(4); eq(active(), true)
  assert(m:getFloat(work + f.yaw) ~= 3); assert(m:getFloat(work + f.tilt) < 0.59)
  m:putS32(ENEMY_RECORD + at.actors.recordHp, 0)
  run(0.5); eq(active(), true)
  run(5); eq(active(), false); near(m:getFloat(work + f.tilt), 0.6, 0.01)
end)

test("app: swapping leaders keeps the battle camera and goes straight behind the new one", function()
  local m, mod, run, active, _, work = running({}); run(4)
  m:putU8(at.save.party + at.save.leader, 2)
  m:putU32(POOL + at.actors.stride + at.actors.targetHandle, 7 << 20 | 2)
  mod:frame(1 / 60)
  eq(active(), true); eq(mod.snapshot.leader.id, POOL + at.actors.stride)
  assert(mod.rig.move); near(m:getFloat(work + at.follow.yaw), mod.rig.goal.yaw % (2 * math.pi))
  run(2); eq(active(), true); eq(mod.rig.move, nil)
end)

test("app: a fallen leader holds the shot until the swap, but not forever", function()
  local m, mod, run, active = running({}); run(4)
  local hp = at.save.party + at.save.records + at.actors.recordHp
  m:putS32(hp, 0); run(3); eq(active(), true)
  m:putU8(at.save.party + at.save.leader, 2); run(1); eq(active(), true)
  eq(mod.snapshot.leader.id, POOL + at.actors.stride)
  m, mod, run, active = running({}); run(4)
  m:putS32(hp, 0); run(9); eq(active(), false)
end)

test("app: cutscene, Free Camera, loading and map jump all release the camera", function()
  local m, mod, run, active = running({}); run(2)
  mod:reset(); eq(active(), false)

  local sym
  m, _, run, active, sym = running({}); run(2)
  m:putU32(sym.dbc_gameplay, 0); run(0.1); eq(active(), false)

  m, _, run, active = running({}); run(2)
  m:putU8(at.camera.selectSite, 0xE9); run(0.1); eq(active(), false)

  m, _, run, active = running({}); run(2)
  m:putU32(at.state.mapLoadState, 0); run(2); eq(active(), false)
end)

test("app: probe mode never moves the camera", function()
  local m, _, run, active, _, work = running({ probe = true }); run(3); eq(active(), false)
  eq(m:getFloat(work + at.follow.yaw), 3)
end)

-- Angle above the middle of the picture as a share of half its height: 1 is the top edge, -1 the bottom.
local function vertical(pose, p)
  local v, d = vec.sub(pose.lookAt, pose.position), vec.sub(p, pose.position)
  local function pitch(a) return math.atan(a.y, math.sqrt(a.x * a.x + a.z * a.z)) end
  return math.tan(pitch(d) - pitch(v)) / math.tan(pose.fov / 2)
end

test("rig: a tall enemy is shown head to foot with the leader in frame, or as much of it as fits", function()
  for _, name in ipairs({ "cinematic" }) do
    local options = settings.resolve({ preset = name }, readPreset)
    for _, kind in ipairs({ "duel", "party" }) do
      for _, case in ipairs({ { 4, 5 }, { 5, 5 }, { 6, 8 }, { 9, 6 }, { 14, 8 } }) do
        local height, away = case[1], case[2]
        local s = battle(function(b) b.enemies[1].height, b.enemies[1].position = height, vec.new(0, 0, -away) end)
        local r, state = rig.new(), { yaw = 1, tilt = 0.6 }
        r:aim(framing.compose({ kind = kind, target = 9, side = 1, age = 0, rest = 0, pan = 1 }, s, options))
        drive(r, state, 8, true)
        local label = name .. " " .. kind .. " " .. height .. " m at " .. away
        assert(vertical(state.shown, vec.new(0, 0.9, 0)) > -1, "leader below the picture: " .. label)
        assert(vertical(state.shown, vec.new(0, 1.7, 0)) < 1, "leader above the picture: " .. label)
        assert(onScreen(state.shown, vec.new(0, 1, 0)) and onScreen(state.shown, vec.new(0, 1, -away)), label)
        if name == "cinematic" and height <= 6 then
          local top = vertical(state.shown, vec.new(0, height, -away))
          assert(top < 1.02, "head cut off at " .. top .. ": " .. label)
        end
      end
    end
  end
end)

-- Angle to the right of the middle of the picture as a share of half its width.
local function horizontal(pose, p)
  local function heading(a) return math.atan(a.x, a.z) end
  local turn = heading(vec.sub(p, pose.position)) - heading(vec.sub(pose.lookAt, pose.position))
  return math.tan((turn + math.pi) % (2 * math.pi) - math.pi) / (math.tan(pose.fov / 2) * 16 / 9)
end

local function settle(kind, side, away, height, options)
  local s = battle(function(b) b.enemies[1].height, b.enemies[1].position = height, vec.new(0, 0, -away) end)
  local r, state = rig.new(), { yaw = 1, tilt = 0.6 }
  r:aim(framing.compose({ kind = kind, target = 9, side = side, age = 0, rest = 0, pan = 1 }, s, options or defaults))
  drive(r, state, 8, true)
  return state.shown, r, state
end

test("rig: the side shot has the leader on one half and the enemy on the other, both in full", function()
  for _, away in ipairs({ 1.5, 3, 5, 8, 12 }) do
    for _, side in ipairs({ 1, -1 }) do
      for _, height in ipairs({ 1.8, 5 }) do
        local pose = settle("side", side, away, height)
        local label = side .. " side, " .. height .. " m at " .. away
        local a, b = horizontal(pose, vec.new(0, 1, 0)), horizontal(pose, vec.new(0, 1, -away))
        assert(a * b < 0, "not on two halves, " .. label .. ": " .. a .. " " .. b)
        assert(math.abs(a) < 0.85 and math.abs(b) < 0.85, "at the edge, " .. label .. ": " .. a .. " " .. b)
        assert(vertical(pose, vec.new(0, 0.9, 0)) > -1, "leader below the picture, " .. label)
        assert(vertical(pose, vec.new(0, 1.8, 0)) < 1, "leader above the picture, " .. label)
        assert(vertical(pose, vec.new(0, height, -away)) < 1.02, "enemy cut off, " .. label)
        assert(vec.distance(pose.position, vec.new(0, 1, -away)) > 2.5, "inside the enemy, " .. label)
      end
    end
  end
end)

test("rig: the side shot turns around the point between the two, not around the leader", function()
  for _, side in ipairs({ 1, -1 }) do
    for _, away in ipairs({ 3, 5 }) do
      local pose = settle("side", side, away, 1.8)
      local middle, yaw = vec.new(0, 0, -away / 2), math.rad(60) * side
      local dx, dz = pose.position.x - middle.x, pose.position.z - middle.z
      near(math.atan(dx, dz), yaw, 0.03)
      near(horizontal(pose, vec.new(0, 1, -away / 2)), 0, 0.25)
    end
  end
end)

test("rig: behind the leader, the leader stands off the middle and the enemy next to it", function()
  for _, side in ipairs({ 1, -1 }) do
    for _, away in ipairs({ 2, 4, 8 }) do
      local pose = settle("duel", side, away, 1.8)
      local a, b = horizontal(pose, vec.new(0, 1, 0)), horizontal(pose, vec.new(0, 1, -away))
      assert(math.abs(a) > 0.28 and math.abs(a) < 0.7, "leader at " .. a)
      assert(math.abs(b) < 0.4 and math.abs(a - b) > 0.15, "enemy at " .. b .. ", leader at " .. a)
    end
  end
end)

test("rig: moving between the shots is one smooth swing", function()
  for _, side in ipairs({ 1, -1 }) do
    local _, r, state = settle("duel", side, 4, 1.8)
    local last
    for _, kind in ipairs({ "side", "party", "side", "duel" }) do
      r:aim(framing.compose({ kind = kind, target = 9, side = side, age = 0, rest = 0, pan = 1 },
                            battle(function(b) b.enemies[1].position = vec.new(0, 0, -4) end), defaults))
      drive(r, state, 3, true, function(s)
        if last then assert(vec.distance(s.shown.position, last) < 0.2, "jump of " .. vec.distance(s.shown.position, last)) end
        last = s.shown.position
        assert(onScreen(s.shown, vec.new(0, 1, 0)), "leader off screen")
      end)
    end
  end
end)

test("rig: a held shot moves slowly in and out, without losing anyone or cutting off a tall enemy", function()
  for _, kind in ipairs({ "side", "duel" }) do
    for _, pan in ipairs({ 1, -1 }) do
      for _, case in ipairs({ { 1.8, 3 }, { 1.8, 9 }, { 6, 5 } }) do
        local height, away = case[1], case[2]
        local s = battle(function(b) b.enemies[1].height, b.enemies[1].position = height, vec.new(0, 0, -away) end)
        local r, state, last, nearest, furthest = rig.new(), { yaw = 1, tilt = 0.6 }, nil, math.huge, 0
        local label = kind .. " " .. height .. " m at " .. away
        for i = 0, 230 do
          r:aim(framing.compose({ kind = kind, target = 9, side = 1, age = i / 10, rest = 0, pan = pan }, s, defaults))
          drive(r, state, 0.1, true)
          if i > 50 then
            local d = vec.distance(state.shown.position, vec.new(0, 1, 0))
            if last then assert(math.abs(d - last) < 0.06, "too fast: " .. label) end
            last, nearest, furthest = d, math.min(nearest, d), math.max(furthest, d)
            local a, b = horizontal(state.shown, vec.new(0, 1, 0)), horizontal(state.shown, vec.new(0, 1, -away))
            assert(math.abs(a) < 0.9 and math.abs(b) < 0.9, "at the edge, " .. label .. ": " .. a .. " " .. b)
            assert(vertical(state.shown, vec.new(0, height, -away)) < 1.03, "enemy cut off, " .. label)
            assert(vertical(state.shown, vec.new(0, 0.9, 0)) > -1, "leader below the picture, " .. label)
          end
        end
        assert(furthest - nearest > 0.35, "barely moves, " .. label .. ": " .. furthest - nearest)
      end
    end
  end
end)

test("framing: the battle lens narrows a wide view and leaves a narrow one alone", function()
  local function fov(native, options)
    return native * framing.compose({ kind = "party", target = 9, side = 1, age = 0, rest = 0, pan = 1 }, battle(),
                                    settings.resolve(options), native).fov
  end
  near(math.deg(fov(math.rad(60), {})), 46); near(math.deg(fov(math.rad(35), {})), 35)
  near(math.deg(fov(math.rad(60), { lens = 120 })), 60)
end)

test("rig: a punch pushes in quickly, stays clear of the target, and comes back", function()
  local pose, r, state = settle("side", 1, 3, 1.8)
  local target = vec.new(0, 1.1, -1.5)
  local before, closest, last = vec.distance(pose.position, target), math.huge, pose.position
  r:punch(1)
  drive(r, state, 1.5, true, function(s)
    closest = math.min(closest, vec.distance(s.shown.position, target))
    assert(vec.distance(s.shown.position, last) < 0.35, "jump"); last = s.shown.position
    assert(onScreen(s.shown, vec.new(0, 1, 0)) and onScreen(s.shown, vec.new(0, 1, -3)), "pair off screen")
  end)
  assert(closest < before - 0.4 and closest > 2, "closest " .. closest .. " from " .. before)
  near(vec.distance(state.shown.position, pose.position), 0, 0.05)
end)

test("framing: ordinary enemies keep the ordinary shot", function()
  local function goal(height)
    return framing.compose({ kind = "duel", target = 9, side = 1, age = 0, rest = 0, pan = 1 },
                           battle(function(b) b.enemies[1].height = height end), defaults)
  end
  for _, height in ipairs({ 0.5, 1.8, 2.5 }) do
    local a, b = goal(height), goal(nil)
    eq(a.back, b.back); eq(a.fov, b.fov); eq(a.look.y, b.look.y)
  end
end)

test("rig: the intro rises, then sweeps down behind the leader without a jump", function()
  for i = 0, 7 do
    local r, state, last, highest = rig.new(), { yaw = i * math.pi / 4, tilt = 0.483 }, nil, 0
    drive(r, state, 0.5, false)
    local start = native(state.yaw, state.tilt).position.y
    r:aim(hero())
    r:sweepIn(native(state.yaw, state.tilt), 1)
    drive(r, state, 2.5, true, function(s)
      if last then assert(vec.distance(s.shown.position, last) < 0.35, "jump of " .. vec.distance(s.shown.position, last)) end
      last = s.shown.position; highest = math.max(highest, last.y)
      assert(onScreen(s.shown, vec.new(0, 1, 0)), "leader off screen")
      local v = vertical(s.shown, vec.new(0, 1, 0)); assert(math.abs(v) < 1, "leader out of the picture: " .. v)
    end)
    assert(highest > start + 1.2, "no rise"); assert(last.y < start - 0.15, "not low at the end")
    eq(r.move, nil); near(math.cos(state.yaw - hero().yaw), 1, 0.01)
  end
end)

test("rig: a wall pulls the camera in at once and lets it back out gently", function()
  local r, state = rig.new(), { yaw = hero().yaw % (2 * math.pi), tilt = 0.24 }
  r:aim(hero())
  drive(r, state, 5, true)
  local n = native(state.yaw, state.tilt)
  local free = r:pose(n, true, 1 / 60)
  local wall = vec.lerp(free.pivot, free.wanted, 0.5)
  local held = r:pose(n, true, 1 / 60, wall)
  near(vec.distance(held.position, held.pivot) / vec.distance(held.wanted, held.pivot), 0.5, 0.01)
  near(vec.distance(held.wanted, free.wanted), 0, 0.05)
  local view = vec.sub(held.lookAt, held.position)
  near(vec.distance(view, vec.sub(free.lookAt, free.position)), 0, 0.05)
  local step = r:pose(n, true, 1 / 60)
  assert(vec.distance(step.position, held.position) < 0.15, "popped back out")
  for _ = 1, 240 do step = r:pose(n, true, 1 / 60) end
  near(vec.distance(step.position, step.wanted), 0, 0.02)
end)

test("presets: the key walks through them all, keeps own values and saves the choice", function()
  local saved
  local p = presets.new({ floor = 0.3 }, readPreset, function(v) saved = v.preset; return true end)
  local seen = {}
  for i = 1, 2 do
    local name, values, ok = p:next()
    seen[i] = name; eq(saved, name); eq(ok, true); eq(values.floor, 0.3)
  end
  eq(table.concat(seen, " "), "tactical cinematic")
  p = presets.new(nil, readPreset, function() return false end)
  local name, values, ok = p:next()
  eq(name, "tactical"); eq(values.floor, 0.8); eq(ok, false)
  p = presets.new({ preset = "mine" }, function(n) return n == "mine" and { floor = 0.1 } or readPreset(n) end, function() return true end)
  eq(p:next(), "cinematic"); p:next()
  eq(p:next(), "mine")
end)

test("presets: the message on screen is the preset's name as a view", function()
  eq(presets.title("tactical"), "Tactical View"); eq(presets.title("cinematic"), "Cinematic View")
  eq(presets.title("my_low-preset2"), "My Low Preset2 View")
end)

-- Gives the enemy in the scene a model that measures width, height and depth, drawn at twice that size.
local function addModel(m, width, height, depth)
  local o, unit, data = at.models, UNITS + 2 * 0x200, 0x37000000
  m:putU64(unit + at.unit.modelIndex, 0x35000000); m:putS32(0x35000000, 3)
  m:putU64(o.listPointer, 0x36000000)
  local model = 0x36000000 + 3 * o.stride
  m:putU32(model + o.flags, 1); m:putU64(model + o.data, data); m:putU16(data + o.shape, 0x40)
  m:putFloat(model + o.scale, 2)
  for axis, metres in ipairs({ width, height, depth }) do
    local at4 = 4 * (axis - 1)
    m:putFloat(data + 0x40 + o.size + at4, metres)
    m:putFloat(model + o.baseScale + at4, 1); m:putFloat(model + o.axisScale + at4, 1)
  end
end

test("observer: measures an enemy, and an impossible or missing model has no size", function()
  local m = scene()
  local function enemy() return observer.new(m:api(), at):sample(0.1).enemies[1] end
  eq(enemy().height, nil)
  addModel(m, 2.5, 5, 4.25); near(enemy().height, 10); near(enemy().radius, 3.375)
  addModel(m, 2.5, 500, 4.25); eq(enemy().height, nil); eq(enemy().radius, nil)
  addModel(m, 1, 0, 1); eq(enemy().height, nil)
end)

-- Files say the biggest dragons are 5 m wide, 10 m high and 8.5 m long.
local function giant(away, kind, side)
  local s = battle(function(b)
    b.enemies[1].height, b.enemies[1].radius, b.enemies[1].position = 10, 3.4, vec.new(0, 0, -away)
  end)
  local r, state = rig.new(), { yaw = 1, tilt = 0.6 }
  r:aim(framing.compose({ kind = kind, target = 9, side = side, age = 0, rest = 0, pan = 1 }, s, defaults))
  drive(r, state, 10, true)
  return state.shown
end

test("rig: a giant is filmed from outside its body, with the leader in the picture", function()
  for _, away in ipairs({ 3.5, 5, 8, 12 }) do
    for _, kind in ipairs({ "duel", "side", "party" }) do
      for _, side in ipairs({ 1, -1 }) do
        local pose, label = giant(away, kind, side), kind .. " " .. side .. " at " .. away
        assert(vec.distance(pose.position, vec.new(0, pose.position.y, -away)) > 3.4 + 1.5, "inside the giant: " .. label)
        assert(math.abs(horizontal(pose, vec.new(0, 1, 0))) < 0.9, "leader at the edge: " .. label)
        assert(math.abs(horizontal(pose, vec.new(0, 1, -away))) < 0.9, "giant at the edge: " .. label)
        assert(vertical(pose, vec.new(0, 0.9, 0)) > -1, "leader below the picture: " .. label)
        assert(vertical(pose, vec.new(0, 1.7, 0)) < 1, "leader above the picture: " .. label)
      end
    end
  end
end)

test("rig: the side shot keeps its distance from a wide, low body", function()
  for _, side in ipairs({ 1, -1 }) do
    local s = battle(function(b)
      b.enemies[1].height, b.enemies[1].radius, b.enemies[1].position = 2, 2.5, vec.new(0, 0, -2.6)
    end)
    local r, state = rig.new(), { yaw = 1, tilt = 0.6 }
    r:aim(framing.compose({ kind = "side", target = 9, side = side, age = 0, rest = 0, pan = 1 }, s, defaults))
    drive(r, state, 10, true)
    local away = vec.distance(state.shown.position, vec.new(0, state.shown.position.y, -2.6))
    assert(away > 4.8, "only " .. away .. " m from its middle")
  end
end)

test("rig: from behind, the leader never stands in front of the enemy", function()
  for _, kind in ipairs({ "duel", "party" }) do
    for _, body in ipairs({ { 0.5, 3 }, { 1, 3 }, { 1, 6 }, { 2, 5 }, { 3, 8 } }) do
      for _, side in ipairs({ 1, -1 }) do
        local radius, away = body[1], body[2]
        local s = battle(function(b)
          table.remove(b.party, 2); b.enemies[1].height, b.enemies[1].radius, b.enemies[1].position = 2, radius, vec.new(0, 0, -away)
        end)
        local r, state = rig.new(), { yaw = 1, tilt = 0.6 }
        r:aim(framing.compose({ kind = kind, target = 9, side = side, age = 0, rest = 0, pan = 1 }, s, defaults))
        drive(r, state, 8, true)
        local eye = state.shown.position
        local function heading(z) return math.atan(-eye.x, z - eye.z) end
        local between = math.abs((heading(-away) - heading(0) + math.pi) % (2 * math.pi) - math.pi)
        local bodies = math.asin(0.4 / math.sqrt(eye.x ^ 2 + eye.z ^ 2)) + math.asin(radius / math.sqrt(eye.x ^ 2 + (eye.z + away) ^ 2))
        assert(between > bodies * 0.93, kind .. " " .. radius .. " m at " .. away .. ": " .. math.deg(between) .. " of " .. math.deg(bodies))
      end
    end
  end
end)

test("rig: when a wall squeezes the game's own camera, the picture does not change", function()
  local function film(squeezed)
    local r, yaw, tilt, shown = rig.new(), 1, 0.6, nil
    r:aim(hero())
    for i = 1, 480 do
      local n = native(yaw, tilt)
      if squeezed and i > 240 then n.position = vec.add(vec.lerp(n.lookAt, n.position, 0.15), vec.new(0, 1.8, 0)) end
      local follow = { yaw = yaw, tilt = tilt }
      r:trackPlayer(n, follow, 1 / 60)
      local y, t = r:steer(follow, true, 1 / 60)
      if y then yaw, tilt = y, t end
      shown = r:pose(n, true, 1 / 60)
    end
    return shown
  end
  local free, squeezed = film(false), film(true)
  near(vec.distance(free.position, squeezed.position), 0, 0.02); near(vec.distance(free.lookAt, squeezed.lookAt), 0, 0.02)
end)

test("scout: moves a cramped shot to the nearest open place, once, and not for a passing pillar", function()
  local function places()
    local list = {}
    for _, angle in ipairs({ -110, -85, -60, -35, -15, 15, 35, 60, 85, 110 }) do
      list[#list + 1] = { angle = angle, eye = vec.new(4 * math.sin(math.rad(angle)), 0, 4 * math.cos(math.rad(angle))) }
    end
    return list
  end
  local pivot = vec.new(0, 0, 0)
  local function run(room)
    local s, asked = scout.new(), nil
    s:aim(places())
    local function look()
      for _ = 1, 45 do
        local answer = false
        if asked then
          local angle = math.deg(math.atan(asked.x, asked.z))
          local free = room(angle)
          answer = free >= 4 or vec.scale(asked, free / 4)
        end
        asked = s:step(pivot, answer)
      end
    end
    look()
    return s, look
  end
  local shot = { age = 5, rest = 5, side = 1 }
  local s = run(function(angle) return angle > 20 and 1 or 4 end)
  near(s:roomAt(60), 1, 0.01); near(s:roomAt(-60), 4, 0.01)
  s:place(shot, 60, 0.1); eq(shot.turn, nil)
  for _ = 1, 6 do s:place(shot, 60, 0.1) end
  eq(shot.turn, 15); eq(shot.rest, 0); eq(shot.side, 1)

  shot = { age = 0.1, rest = 0, side = 1 }; s.sinceMove = 0
  s:place(shot, 85, 0.1); eq(shot.turn, 15)                        -- a new shot starts in an open place at once
  shot = { age = 5, rest = 5, side = 1 }
  s = run(function() return 1.5 end)
  for _ = 1, 50 do s:place(shot, 60, 0.1) end
  eq(shot.turn, nil)                                               -- nowhere is better: stay
  s = run(function() return 4 end)
  for _ = 1, 50 do s:place(shot, 60, 0.1) end
  eq(shot.turn, nil)
end)

test("scout: with every shot behind the leader, only looks behind the leader", function()
  local shot = { kind = "duel", target = 9, side = 1, age = 0, rest = 0, pan = 1 }
  eq(#framing.places(shot, battle(), defaults), 10)
  for _, place in ipairs(framing.places(shot, battle(), behind)) do assert(math.abs(place.angle) <= 45) end
  eq(#framing.places({ kind = "duel", target = 77, side = 1 }, battle(), defaults), 0)
end)

-- Plays the hook's part: answers both wall checks against walls the leader (at 0, 0) has at `behind` metres
-- behind and `beside` metres to one side. The enemy stands at x = 5.
local function walled(backWall, sideWall, options)
  local m, mod, _, _, symbols = running(options or {})
  local function sweep(from, to)
    local t = 1
    if to.x < -backWall then t = math.min(t, (from.x + backWall) / (from.x - to.x)) end
    if to.z > sideWall then t = math.min(t, (sideWall - from.z) / (to.z - from.z)) end
    return t < 1 and vec.lerp(from, to, t) or nil
  end
  local function read(a) return vec.new(m:getFloat(a), m:getFloat(a + 4), m:getFloat(a + 8)) end
  local function frame()
    mod:frame(1 / 60)
    local active = m:getU32(symbols.dbc_active)
    if active == 0 then return nil end
    local pose = symbols.dbc_poses + (active - 1) * 0x80
    for _, check in ipairs({ { 0x30, "dbc_reached", "dbc_swept_state" }, { 0x40, "dbc_probed", "dbc_probed_state" } }) do
      local hit = sweep(read(pose + 0x20), read(pose + check[1]))
      if hit then for i, v in ipairs({ hit.x, hit.y, hit.z }) do m:putFloat(symbols[check[2]] + 4 * (i - 1), v) end end
      m:putU32(symbols[check[3]], hit and 2 or 1)
    end
    return read(pose)
  end
  return frame, mod
end

test("app: with walls at the leader's back and side, the camera finds an open place and stays there", function()
  for _, sideWall in ipairs({ 1, 100 }) do
    local frame, mod = walled(0.8, sideWall)
    local moves, last, tight = 0, nil, 0
    for i = 1, 60 * 45 do
      local eye = frame()
      if eye then
        if i > 180 and vec.length(eye) < 2.7 then tight = tight + 1 end
        assert(i < 180 or (eye.x > -1 and eye.z < sideWall + 0.2), "through the wall")
      end
      if mod.shot and mod.shot.turn ~= last then last = mod.shot.turn; moves = moves + 1 end
    end
    assert(tight < 60 * 45 * 0.12, "cramped for " .. tight / 60 .. " s")
    assert(moves <= 12, moves .. " moves")
  end
end)

test("app: a fight with a large enemy opens with the sweep, waits for a running leader", function()
  local function facing(height, options)
    local m, mod, run, active = running(options or {})
    addModel(m, 1, height / 2, 1)
    return m, mod, run, active
  end
  local m, mod, run, active = facing(5)
  run(0.5); assert(mod.rig.move and mod.rig.move.lift)
  run(4); eq(mod.rig.move, nil)

  local x = 0
  local function runAhead(seconds)
    for _ = 1, seconds * 60 do
      x = x + 5 / 60; m:putFloat(at.camera.gameplay + at.camera.lookAt, x); mod:frame(1 / 60)
    end
  end
  m, mod, run, active = facing(5)
  runAhead(1.2); assert(mod.shot); eq(mod.rig.move, nil)
  run(1); assert(mod.rig.move and mod.rig.move.lift)

  _, mod, run = facing(5, { intro = false }); run(0.5); eq(mod.rig.move, nil)
  _, mod, run = facing(1.8); run(0.5); assert(mod.shot); eq(mod.rig.move, nil)
end)

test("app: new settings apply in the middle of a fight", function()
  local _, mod, run = running({}); run(4)
  near(mod.rig.goal.tilt, 0.24)
  mod:applySettings(settings.resolve({ preset = "tactical" }, readPreset)); run(0.2)
  near(mod.rig.goal.tilt, 0.8)
end)

test("app: a wall reported by the hook pulls the camera in, and releasing clears the report", function()
  local m, mod, run, _, symbols = running({}); run(4)
  local sent = mod.rig.sent
  local stop = vec.lerp(sent.pivot, sent.wanted, 0.5)
  for i, v in ipairs({ stop.x, stop.y, stop.z }) do m:putFloat(symbols.dbc_reached + 4 * (i - 1), v) end
  m:putU32(symbols.dbc_swept_state, 2); mod:frame(1 / 60)
  near(mod.rig.reach, 0.5, 0.01)
  mod:reset(); eq(m:getU32(symbols.dbc_swept_state), 0)
end)

test("director: a short fight is one side shot from the nearer side, a longer one goes on to the others", function()
  for _, side in ipairs({ 1, -1 }) do
    local d, first = director.new(defaults), nil
    for i = 1, 300 do
      local shot = d:update(battle(function(s) s.cameraYaw = 0.4 * side end), 0.1)
      first = first or shot
      if first then eq(first.kind, "side"); eq(first.side, side) end
      if i == 85 then eq(shot, first) elseif i == 100 then eq(shot.kind, "party") end
    end
  end
end)

test("rig: a giant is in the picture in Tactical View", function()
  local options = settings.resolve({ preset = "tactical" }, readPreset)
  for _, kind in ipairs({ "duel", "party" }) do
    for _, away in ipairs({ 5, 8, 14 }) do
      local s = battle(function(b)
        b.enemies[1].height, b.enemies[1].radius, b.enemies[1].position = 16, 8, vec.new(0, 0, -away)
      end)
      local r, state = rig.new(), { yaw = 1, tilt = 0.6 }
      r:aim(framing.compose({ kind = kind, target = 9, side = 1, age = 0, rest = 0, pan = 1 }, s, options))
      drive(r, state, 8, true)
      local label = kind .. " at " .. away
      assert(math.abs(vertical(state.shown, vec.new(0, 3, -away))) < 0.55, "giant at the edge: " .. label)
      assert(math.abs(horizontal(state.shown, vec.new(0, 3, -away))) < 0.6, "giant at the side: " .. label)
      assert(vertical(state.shown, vec.new(0, 0.9, 0)) > -1, "leader below the picture: " .. label)
    end
  end
end)

test("rig: with a wall in the way, the camera turns back to the pair and keeps the leader", function()
  for _, kind in ipairs({ "side", "duel" }) do
    for _, away in ipairs({ 5, 8, 14 }) do
      for _, room in ipairs({ 3, 2 }) do
        local s = battle(function(b)
          b.enemies[1].height, b.enemies[1].radius, b.enemies[1].position = 10, 3.4, vec.new(0, 0, -away)
        end)
        local r, yaw, tilt, shown, last = rig.new(), 1, 0.6, nil, nil
        r:aim(framing.compose({ kind = kind, target = 9, side = 1, age = 0, rest = 0, pan = 1 }, s, defaults))
        for i = 1, 600 do
          local n, blocked = native(yaw, tilt), nil
          local follow = { yaw = yaw, tilt = tilt }
          r:trackPlayer(n, follow, 1 / 60)
          local y, t = r:steer(follow, true, 1 / 60)
          if y then yaw, tilt = y, t end
          if r.sent and i > 300 then
            local far = vec.distance(r.sent.pivot, r.sent.wanted)
            if far > room then blocked = vec.lerp(r.sent.pivot, r.sent.wanted, room / far) end
          end
          shown = r:pose(n, true, 1 / 60, blocked)
          local h = math.atan(shown.lookAt.x - shown.position.x, shown.lookAt.z - shown.position.z)
          if i > 300 then assert(math.abs((h - last + math.pi) % (2 * math.pi) - math.pi) < math.rad(4), "view jumps") end
          last = h
        end
        local label = kind .. " at " .. away .. ", room " .. room
        local a, b = horizontal(shown, vec.new(0, 1, 0)), horizontal(shown, vec.new(0, 1, -away))
        assert(math.abs(a) < 0.9, "leader at " .. a .. ": " .. label)
        -- With too little room for both, the leader goes as far to the edge as allowed and part of the giant shows.
        assert(math.abs(b) < 1 or (math.abs(a) > 0.7 and math.abs(b) < 1.2), "giant at " .. b .. ": " .. label)
      end
    end
  end
end)

test("scout: leaves a roomy place where the enemy is out of the picture", function()
  local s, asked, list = scout.new(), nil, {}
  for i, angle in ipairs({ -60, -15, 15, 60 }) do
    list[i] = { angle = angle, eye = vec.new(4 * math.sin(math.rad(angle)), 0, 4 * math.cos(math.rad(angle))),
                shows = function() return angle == 60 and 0.5 or 1 end }
  end
  s:aim(list)
  for _ = 1, 40 do asked = s:step(vec.new(0, 0, 0), asked and vec.scale(asked, 3.2 / 4) or false) end
  local shot = { age = 5, rest = 5, side = 1 }
  for _ = 1, 8 do s:place(shot, 60, 0.1) end
  eq(shot.turn, 15)
end)

local spells = require("dynamic_battle_camera.spells")
local function casting(action, mp, target, area)
  return battle(function(s)
    s.leader.action, s.leader.mp, s.leader.target = action, mp, target
    s.leader.spell = area and { area = area, cost = 26 } or nil
  end)
end

test("spells: a multi-target spell counts when its MP is paid, once in a while for each kind", function()
  local w = spells.new()
  local function cast(target, area)
    w:update(casting(4, 200, target, area), 0.1)
    for _ = 1, 30 do eq(w:update(casting(4, 201, target, area), 0.1), nil) end   -- charging, MP grows back
    return w:update(casting(4, 180, target, area), 0.1)                          -- cheaper than listed
  end
  local spell, tooSoon = cast(2, 10); eq(spell.group, "party"); eq(spell.area, 10); eq(tooSoon, nil)
  eq(w:update(casting(4, 180, 2, 10), 0.1), nil)
  spell, tooSoon = cast(2, 10); eq(spell.group, "party"); eq(tooSoon, "shown lately")
  spell, tooSoon = cast(10, 8); eq(spell.group, "enemies"); eq(spell.target, 10); eq(tooSoon, nil)
  w = spells.new()
  w:update(casting(4, 200, 2, 10), 0.1, true)
  spell, tooSoon = w:update(casting(4, 180, 2, 10), 0.1, true); eq(tooSoon, "short fight")
  spell, tooSoon = cast(2, 10); eq(tooSoon, nil)                                 -- and that did not use up its turn
  eq(cast(2, 0), nil)                                                            -- a single target
  for _ = 1, 260 do w:update(casting(150, 200, 9), 0.1) end
  spell, tooSoon = cast(2, 10); eq(tooSoon, nil)
  w:update(casting(4, 200, 2, 10), 0.1)
  eq(w:update(casting(150, 200, 9), 0.1), nil)                                   -- given up
  for _ = 1, 10 do w:update(casting(150, 200, 9), 0.1) end
  eq(w:update(casting(150, 100, 9), 0.1), nil)                                   -- MP lost to something else
end)

test("rig: a multi-target spell pulls the camera back until everyone it reaches is in the picture, then lets go", function()
  local function scenes()
    return ipairs({ { { -2, 1 }, { 3, 2 } }, { { -5, 4 }, { 5, 3 } }, { { 0, 6 }, { -6, 0 } }, { { 2, -3 }, { -2, -4 } } })
  end
  for _, places in scenes() do
    for _, kind in ipairs({ "side", "duel", "party" }) do
      for _, group in ipairs({ "party", "enemies" }) do
        local s = battle(function(b)
          if group == "party" then
            b.party[2].position = vec.new(places[1][1], 0, places[1][2]); b.party[3] = actor(3, places[2][1], places[2][2], 9)
          else
            b.enemies[2].position = vec.new(places[1][1], 0, places[1][2] - 5); b.enemies[3] = actor(11, places[2][1], places[2][2] - 5, 1)
          end
        end)
        local shot = { kind = kind, target = 9, side = 1, age = 0, rest = 0, pan = 1 }
        local r, state = rig.new(), { yaw = 1, tilt = 0.6 }
        r:aim(framing.compose(shot, s, defaults)); drive(r, state, 5, true)
        local before, last = state.shown.position, state.shown.position
        local function smooth(p)
          assert(vec.distance(p.shown.position, last) < 0.4, "jump of " .. vec.distance(p.shown.position, last)); last = p.shown.position
        end
        shot.spread = { group = group, target = 9, area = 10, left = 3.5 }
        r:aim(framing.compose(shot, s, defaults)); drive(r, state, 3, true, smooth)
        assert(last.y > before.y + 0.5, "did not rise")
        for _, a in ipairs(group == "party" and s.party or { s.party[1], table.unpack(s.enemies) }) do
          local p, label = vec.add(a.position, vec.new(0, 1, 0)), kind .. " " .. group .. " actor " .. a.id .. " with " .. places[1][1] .. "," .. places[1][2]
          assert(math.abs(horizontal(state.shown, p)) < 1 and math.abs(vertical(state.shown, p)) < 1, "off screen: " .. label)
        end
        shot.spread = nil
        r:aim(framing.compose(shot, s, defaults)); drive(r, state, 6, true, smooth)
        near(vec.distance(last, before), 0, 0.1)
      end
    end
  end
end)

-- Fills the scene's action list, with Cura aimed at the leader's ally. The rows only come out right in 32 bits.
local function teachCura(m, area)
  local l, list, base, rows = at.actions, 0x38000000, 0x39000000, 0x37000000
  m:putU64(l.descriptor, list); m:putU64(l.packBase, base)
  m:putU16(list + l.count, 543); m:putU16(list + l.stride, l.rowSize); m:putU32(list + l.rows, (rows - base) & 0xFFFFFFFF)
  for action = 0, l.lastSpell do
    m:putU8(rows + action * l.rowSize + l.area, action == 4 and (area or 10) or 0)
    m:putU8(rows + action * l.rowSize + l.cost, 26)
  end
  m:putU16(POOL + at.actors.action, 4); m:putU32(POOL + at.actors.targetHandle, 7 << 20 | 1)
end

test("app: a short fight gets no special shot, one with a large enemy does", function()
  for _, height in ipairs({ 1.8, 5 }) do
    local m, mod, run = running({})
    addModel(m, 1, height / 2, 1); run(4)
    local mp = at.save.party + at.save.records + at.actors.recordMp
    m:putU16(mp, 244); teachCura(m); run(3); m:putU16(mp, 218); run(0.5)
    eq(mod.shot.spread ~= nil, height == 5)
  end
end)

test("observer: reads a spell's area and cost from the game's list, and falls back on its own", function()
  local m = scene()
  m:putU16(POOL + at.actors.action, 4)
  local function spell() return observer.new(m:api(), at):sample(0.1).leader.spell end
  eq(spell().from, "backup"); eq(spell().area, 10); eq(spell().cost, 26)
  teachCura(m, 12); eq(spell().from, "memory"); eq(spell().area, 12)
  m:putU8(0x37000000 + 7 * at.actions.rowSize + at.actions.cost, 0); eq(spell().from, "backup")
  m:putU16(POOL + at.actors.action, 150); eq(spell(), nil)
end)

test("app: Cura pulls the camera back when it is paid for and not while it charges, unless switched off", function()
  for _, on in ipairs({ true, false }) do
    local m, mod, run = running({ spells = on }); run(11)
    local mp = at.save.party + at.save.records + at.actors.recordMp
    m:putU16(mp, 244); teachCura(m); run(3)
    local shot, tilt = mod.shot, mod.rig.goal.tilt
    eq(shot.spread, nil); assert(tilt < 0.5)
    m:putU16(mp, 218); run(0.5)
    eq(shot.spread ~= nil, on); near(mod.rig.goal.tilt, on and 0.65 or tilt)
    run(4); eq(shot.spread, nil)
  end
end)

test("facing: is relied on only once it matches the way the leader runs", function()
  local facing = require("dynamic_battle_camera.facing")
  for _, off in ipairs({ 0, math.pi, 1.5 }) do
    local f = facing.new()
    local leader = { id = 1, position = vec.new(0, 0, 0), facing = 0.5 - off }
    eq(f:behind(leader), nil)
    for i = 1, 8 do
      leader.position = vec.new(0.4 * i * math.sin(0.5), 0, 0.4 * i * math.cos(0.5)); f:update(leader)
    end
    if off == 1.5 then eq(f:behind(leader), nil) else near(f:behind(leader), 0.5 + math.pi) end
  end
end)

test("rig: goes behind the leader after a fight, and leaves the camera to a player who turns it or runs", function()
  for _, case in ipairs({ "still", "input", "run" }) do
    local r, state = rig.new(), { yaw = 1, tilt = 0.6 }
    r:aim(framing.compose({ kind = "side", target = 9, side = 1, age = 0, rest = 0, pan = 1 }, battle(), defaults))
    drive(r, state, 5, true)
    local yaw = state.yaw
    r:goHome((yaw + 2.5) % (2 * math.pi))
    state.at = vec.new(0, 0, 0)
    state.input, state.velocity = case == "input", case == "run" and vec.new(4, 0, 0) or nil
    local last = state.shown.position
    drive(r, state, 3.5, false, function(p)
      if case == "still" then assert(vec.distance(p.shown.position, last) < 0.5) end
      last = p.shown.position
    end)
    near(math.cos(state.yaw - yaw - (case == "still" and 2.5 or 0)), 1, case == "run" and 0.03 or 0.01)  -- running shows after a moment
  end
end)

test("director: tells when a short fight is over, and not after a long one", function()
  for _, seconds in ipairs({ 8, 20 }) do
    local d = director.new(defaults)
    for _ = 1, seconds * 10 do d:update(battle(), 0.1) end
    local quiet = battle(function(s) s.enemies, s.inCombat = {}, false end)
    for _ = 1, 20 do d:update(quiet, 0.1) end
    eq(d.shot, nil); eq(d:takeShortFightOver() == true, seconds == 8); eq(d:takeShortFightOver(), false)
  end
end)

local trouble = require("dynamic_battle_camera.trouble")
test("trouble: huge hits, low HP and falls, each kind once in a while", function()
  local w = trouble.new()
  local function step(leaderHp, allyHp, fallen)
    return w:update(battle(function(s)
      s.leader.hp, s.leader.maxHp, s.party[2].hp, s.party[2].maxHp = leaderHp, 100, allyHp, 100
      if fallen then s.fallen = { { id = 2, position = s.party[2].position } }; s.party[2] = nil end
    end), 0.1)
  end
  local event, hurt = step(100, 100); eq(event, nil); eq(hurt, false)
  event, hurt = step(65, 100); eq(event, nil); eq(hurt, true)
  event, hurt = step(60, 20); eq(event.kind, "ally"); eq(hurt, false)
  eq(step(60, 20).kind, "ally")                    -- still waiting to be shown
  w:shown(event); eq(step(60, 20), nil)
  event = step(20, 20); eq(event.kind, "leader"); w:shown(event)
  event = step(20, 0, true); eq(event.kind, "fallen"); w:shown(event); eq(step(20, 0, true), nil)
  for _ = 1, 300 do eq(step(20, 100), nil) end     -- the leader stayed low, and that was shown
  step(90, 100); eq(step(20, 100).kind, "leader")
end)

test("director: more important things take over, and tough enemies get shorter shots at the end", function()
  local function fight(change)
    return battle(function(s) for _, e in ipairs(s.enemies) do e.maxHp = 100; change(e) end end)
  end
  local d = director.new(defaults)
  for _ = 1, 10 do d:update(battle(), 0.1) end
  local ally, leader = { kind = "ally", actor = actor(2, -2, 1) }, { kind = "leader", actor = actor(1, 0, 0) }
  eq(d:showSpell({ group = "party", target = 1, area = 10 }), true)
  eq(d:showTrouble(ally), true); eq(d:showSpell({ group = "party", target = 1, area = 10 }), false)
  eq(d:showTrouble(leader), true); eq(d:showTrouble(ally), false); eq(d.shot.spread.group, "front")
  for _ = 1, 40 do d:update(battle(), 0.1) end
  eq(d.shot.spread, nil)
  local function cuts(change)
    local e, count, last = director.new(defaults), 0, nil
    for _ = 1, 600 do
      local shot = e:update(fight(change), 0.1)
      if shot ~= last then count, last = count + 1, shot end
    end
    return count
  end
  local calm = cuts(function(e) e.height, e.hp = 5, 90 end)
  assert(cuts(function(e) e.height, e.hp = 5, 20 end) > calm)
  local e = director.new(defaults)
  for _ = 1, 100 do e:update(fight(function(x) x.height, x.hp = 1.8, 10 end), 0.1) end
  eq(e.shot.finale, false)                         -- an ordinary enemy, beaten quickly
end)

test("rig: a weak ally or a fallen one gets into the picture, and a weak leader is seen from the front", function()
  for _, kind in ipairs({ "side", "duel" }) do
    for _, side in ipairs({ -1, 1 }) do
      for _, size in ipairs({ { 1.8, 0.5 }, { 8, 3 } }) do
        for _, place in ipairs({ { -2, 1 }, { 6, 3 }, { -5, -3 }, { 1, 7 } }) do
          for _, group in ipairs({ "ally", "fallen", "front" }) do
            local s = battle(function(b)
              b.party[2].position = vec.new(place[1], 0, place[2])
              b.enemies[1].height, b.enemies[1].radius = size[1], size[2]
            end)
            local other = s.party[2]
            if group == "fallen" then s.party[2] = nil end
            local shot = { kind = kind, target = 9, side = side, age = 0, rest = 0, pan = 1 }
            local r, state = rig.new(), { yaw = 1, tilt = 0.6 }
            r:aim(framing.compose(shot, s, defaults)); drive(r, state, 5, true)
            shot.spread = { group = group, target = group == "front" and 1 or 2, actor = other, left = 3 }
            local last = state.shown.position
            r:aim(framing.compose(shot, s, defaults)); drive(r, state, 3, true, function(p)
              assert(vec.distance(p.shown.position, last) < 0.5, "jump"); last = p.shown.position
            end)
            local label = table.concat({ kind, side, size[1], place[1], place[2], group }, " ")
            local function shows(p) return math.abs(horizontal(state.shown, p)) < 1 and math.abs(vertical(state.shown, p)) < 1 end
            assert(shows(vec.new(0, 1.1, 0)), "leader off screen: " .. label)
            if group == "front" then
              assert(last.z < 0, "not in front: " .. label)          -- the enemy stands at z = -5
              assert(math.abs(vertical(state.shown, vec.new(0, 1.55, 0))) < 0.5, "face not in the middle: " .. label)
              assert(math.abs(vertical(state.shown, vec.new(0, 0.5, 0))) > 1, "not close: " .. label)
              local x, z = last.x, last.z + 5
              assert(math.sqrt(x * x + z * z) > size[2], "inside the enemy: " .. label)
            else
              assert(shows(vec.new(place[1], 0.5, place[2])), "ally off screen: " .. label)
            end
          end
        end
      end
    end
  end
end)

test("app: reacts to HP read from the game, unless switched off", function()
  for _, on in ipairs({ true, false }) do
    local m, mod, run = running({ reactions = on })
    local leader = at.save.party + at.save.records
    local ally = leader + 2 * at.save.recordSize
    for _, record in ipairs({ leader, ally }) do m:putS32(record + at.actors.recordMaxHp, 100) end
    run(11)
    m:putS32(leader + at.actors.recordHp, 15); run(0.3)
    eq(mod.shot.spread and mod.shot.spread.group, on and "front" or nil)
    run(4); eq(mod.shot.spread, nil)
    m:putS32(ally + at.actors.recordHp, 0); run(0.3)
    eq(mod.shot.spread and mod.shot.spread.group, on and "fallen" or nil)
  end
end)

test("director: an enemy that is gone for a moment and comes back does no harm", function()
  local d = director.new(defaults)
  local function without(s) table.remove(s.enemies, 1) end
  for _ = 1, 5 do d:update(battle(), 0.1) end
  d:update(battle(without), 0.1)
  d:update(battle(), 0.1)
  eq(d.shot.target, 9)
end)

test("spells: an attack counts as one even when its target dies before it lands", function()
  local w = spells.new()
  w:update(casting(23, 200, 10, 8), 0.1)
  local after = casting(23, 180, 10, 8)
  table.remove(after.enemies, 2)
  eq(w:update(after, 0.1).group, "enemies")
end)

test("guard: an error resets the mod instead of ending it, and too many stop it", function()
  local calls, resets, lines, broken = 0, 0, {}, true
  local mod = { frame = function() calls = calls + 1; if broken then error("oops", 0) end end,
                reset = function() resets = resets + 1 end, standDown = function() end }
  local guard = require("dynamic_battle_camera.guard").new(mod, function(text) lines[#lines + 1] = text end)
  guard:frame(0.1); eq(resets, 1); eq(#lines, 1); assert(lines[1]:find("oops"))
  broken = false
  for _ = 1, 10 do guard:frame(0.1) end
  eq(calls, 11)
  broken = true
  for _ = 1, 100 do guard:frame(0.1) end
  assert(calls < 40, "kept failing"); eq(#lines, 3)                 -- the second error once, and that it stopped
end)

-- Fights as messy as the game's: actors come, go, die, share places and lose their targets at any time.
test("app: random fights never raise an error or show a broken pose", function()
  for seed = 1, 60 do
    math.randomseed(seed)
    local function chance(p) return math.random() < p end
    local all, now = {}, 0
    local function make(id) return { id = id, position = vec.new(math.random(-12, 12), 0, math.random(-12, 12)), hp = 100, maxHp = 100,
                                     mp = 200, action = 150, facing = 0 } end
    for id = 1, 12 do all[id] = make(id) end
    local paused, shown = false, 0
    local fakeObserver = {
      isPaused = function() return paused end, reset = function() end,
      leaderMember = function() return now % 40 < 30 and 1 or 2 end,
      sample = function()
        if chance(0.01) then return nil, "not in the field" end
        if chance(0.01) then return nil, "leader unavailable" end
        local s = { party = {}, enemies = {}, fallen = {} }
        for id, a in ipairs(all) do
          if chance(0.05) then a.position = vec.add(a.position, vec.new(math.random() - 0.5, 0, math.random() - 0.5)) end
          if chance(0.02) then a.position = vec.new(all[1].position.x, 0, all[1].position.z) end
          if chance(0.05) then a.hp = math.random(0, 100) end
          if chance(0.1) then a.mp = math.random(0, 200) end
          if chance(0.1) then a.action = ({ 150, 4, 23, 0xFFFF, 16417 })[math.random(5)] end
          if chance(0.1) then a.target = chance(0.8) and math.random(14) or nil end
          local copy = {}
          for k, v in pairs(a) do copy[k] = v end
          if chance(0.05) then copy.maxHp = 0 end
          if chance(0.05) then copy.facing = nil end
          if id > 4 and id % 3 == 0 and chance(0.95) then copy.height, copy.radius = 8, 3 end
          if copy.action == 4 or copy.action == 23 then copy.spell, copy.castState = { area = 8, cost = 16 }, tostring(math.random(3)) end
          if id <= 4 then
            if a.hp > 0 then s.party[#s.party + 1] = copy else s.fallen[#s.fallen + 1] = copy end
          elseif a.hp > 0 and chance(0.85) and now % 100 < 85 then s.enemies[#s.enemies + 1] = copy end
        end
        s.leader = s.party[1]
        if not s.leader then return nil, "leader unavailable" end
        s.inCombat = #s.enemies > 0
        return s
      end,
    }
    local follow = { yaw = 1, tilt = 0.5, input = false }
    local port = {
      release = function() end, isFreeCameraOn = function() return false end, isGameplayCamera = function() return true end,
      readNative = function() return native(follow.yaw, follow.tilt, all[1].position) end,
      readFollow = function() return { yaw = follow.yaw, tilt = follow.tilt, input = chance(0.002) } end,
      steer = function(_, yaw, tilt) assert(yaw == yaw and tilt == tilt, "bad steering"); follow.yaw, follow.tilt = yaw, tilt end,
      blockedAt = function() return chance(0.05) and vec.add(all[1].position, vec.new(1, 1, 1)) or nil end,
      probed = function() end,
      show = function(_, pose)
        shown = shown + 1
        assert(vec.isFiniteVec(pose.position) and vec.isFiniteVec(pose.lookAt) and vec.isFinite(pose.fov), "broken pose, seed " .. seed)
        assert(vec.distance(pose.position, pose.lookAt) > 0.1, "no direction, seed " .. seed)
      end,
    }
    local options = settings.resolve({ preset = seed % 3 == 0 and "tactical" or "cinematic", reactions = true, spells = true }, readPreset)
    local mod = app.new(fakeObserver, port, options, function() end)
    for i = 1, 1200 do
      now = i / 12
      local ok, err = xpcall(mod.frame, debug.traceback, mod, 1 / 12)
      assert(ok, "seed " .. seed .. ": " .. tostring(err))
    end
    assert(shown > 100, "hardly ran, seed " .. seed)
  end
end)

print(passed .. " passed, " .. failed .. " failed")
os.exit(failed == 0)
