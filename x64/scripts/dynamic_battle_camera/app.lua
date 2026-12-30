local vec = require("dynamic_battle_camera.vec")
local director = require("dynamic_battle_camera.director")
local explore = require("dynamic_battle_camera.explore")
local focus = require("dynamic_battle_camera.focus")
local facing = require("dynamic_battle_camera.facing")
local follow = require("dynamic_battle_camera.follow")
local framing = require("dynamic_battle_camera.framing")
local rig = require("dynamic_battle_camera.rig")
local scout = require("dynamic_battle_camera.scout")
local spells = require("dynamic_battle_camera.spells")
local talk = require("dynamic_battle_camera.talk")
local trouble = require("dynamic_battle_camera.trouble")
local veil = require("dynamic_battle_camera.veil")

local TALK_OVER = 0.5            -- seconds without anybody speaking after which a talk has ended
local OTHER_LENS = 0.05          -- radians between our field of view and the one drawn that mean another mod sets it
local LED_AWAY, ZOOMED = 1, 0.1  -- metres and share by which the game's camera changes when a script moves it

local M = {}
M.__index = M

local SAMPLE_SECONDS = 0.1
local MAX_STEP = 0.1
local INTRO_WAIT_SECONDS = 2   -- a fight often starts on the run; sweep in once the leader stops, or not at all
local ATTACK = 150             -- the plain attack's action number
local SQUEEZED = 2.2           -- metres from the leader at which the camera looks for another place even while it shows something
local TIGHT_LOG_SECONDS = 2    -- in a tight spot this long is worth a line in the log
local MOST_FOV = math.rad(75)  -- widest the picture gets in a tight spot
local LEADER_DOWN_SECONDS = 6  -- hold the shot this long for the player to pick a new leader

-- `lens` and `veilPort` are optional; without them the picture is never blurred and everyone stays solid.
function M.new(observer, camera, settings, log, lens, veilPort)
  return setmetatable({
    observer = observer, camera = camera, lens = lens, veilPort = veilPort, veil = veil.new(), settings = settings, log = log,
    director = director.new(settings), rig = rig.new(), scout = scout.new(),
    explore = explore.new(), talk = talk.new(),
    spells = spells.new(), trouble = trouble.new(), facing = facing.new(), focus = focus.new(), actions = {},
    sinceSample = SAMPLE_SECONDS, snapshot = nil, shot = nil, status = nil,
    leader = nil, leaderDown = 0, introWait = 0, fov = nil,
  }, M)
end

-- Gives the camera back at once.
function M:standDown()
  local tilt = self.rig.nativeTilt
  local follow = tilt and self.camera:readFollow()
  if follow then self.camera:steer(follow.yaw, tilt) end
  self.pose = nil
  self.camera:release()
  self:releaseLens()
  self:releaseVeil()
  self:dropTalk()
  self.rig:reset()
  self.scout:reset()
  self.explore:reset()
end

function M:inBattle() return self.shot ~= nil end

-- The scout checks places for a shot or for the shoulders; what it learned about one says nothing about the other.
function M:scoutFor(purpose)
  if self.scouting ~= purpose then self.scouting = purpose; self.scout:reset() end
end

-- The camera outside battle. It is also there during a fight, for the battle camera to start from and return to.
function M:shoulder(native, follow, dt)
  local near = self.settings.exploreDistance
  self.explore:update(self.settings.explore and follow ~= nil, self.rig.speed, dt)
  if self.rig:isSnapping() then self.explore:changeLeader() end
  self.explore:measure(native.lookAt, self.snapshot, dt)
  self.explore:feel(native.lookAt, not self.shot and self.snapshot or nil, dt)
  local shoulder = self.explore:shoulder(self.rig.heading, native.fov, near)
  if shoulder and follow and not self.shot then
    self:scoutFor("shoulders")
    local places = self.explore:places(native.lookAt, self.rig.heading, native.fov, near)
    self.scout:aim(places)
    self.explore:choose(places, self.scout.room, native.lookAt, dt, self.snapshot)
    self.explore:seeOver(native.lookAt, self.rig.heading, native.fov, near, self.snapshot, dt)
    shoulder = self.explore:shoulder(self.rig.heading, native.fov, near)
  end
  return shoulder
end

function M:reset()
  self:standDown()
  self.observer:reset()
  self.director:reset()
  self.spells:reset()
  self.trouble:reset()
  self.facing:reset()
  self.trace = nil
  self.snapshot, self.shot, self.sinceSample = nil, nil, SAMPLE_SECONDS
  self.leader, self.leaderDown, self.introWait = nil, 0, 0
end

-- Takes new settings at once, in the middle of a fight too. The director shares the table.
function M:applySettings(settings)
  for key, value in pairs(settings) do self.settings[key] = value end
end

function M:report(reason)
  local snapshot, shot = self.snapshot, self.shot
  local status = reason or (snapshot.inCombat and "combat, " .. #snapshot.enemies .. " engaged" or "exploring")
  if status ~= self.status then self.status = status; self.log(status) end
  if shot and shot ~= self.loggedShot then
    local size = "unknown"
    for _, enemy in ipairs(snapshot.enemies) do
      if enemy.id == shot.target and enemy.height then
        size = string.format("%.1f high, %.1f wide", enemy.height, 2 * enemy.radius)
      end
    end
    self.log(string.format("shot %s, lens %.0f, enemy %s%s", shot.kind, math.deg(self.fov or 0), size, shot.whip and ", swinging to the next enemy" or ""))
  end
  self.loggedShot = shot
end

function M:watchSpells(snapshot, dt)
  local function inPicture(id)
    if not self.pose then return true end
    for _, list in ipairs({ snapshot.party, snapshot.enemies, snapshot.fallen or {} }) do
      for _, actor in ipairs(list) do if actor.id == id then return framing.inPicture(self.pose, actor.position) end end
    end
    return true
  end
  local spell, reason = self.spells:update(snapshot, dt, snapshot and self.director:isShortFight(snapshot), inPicture)
  if spell and (spell.early or spell.cancelled) then
    self.director:showSpell(spell)
    self.log(spell.cancelled and "action given up" or "action went off")
  elseif spell then
    if not self.settings.spells then reason = "switched off" end
    if not reason and not self.director:showSpell(spell) then reason = "something else is" end
    if snapshot.leader.action ~= ATTACK or not reason then
      self.log(string.format("action %d on %s, area %d, hits %d, %s, %s", snapshot.leader.action, spell.group, spell.area, spell.hits,
                             spell.off and "gone off" or "about to", reason and "not shown: " .. reason or "shown"))
    end
  end
  self:watchCharge(snapshot)
  if snapshot and snapshot.inCombat then
    self:logActions(snapshot)
    self:traceCast(snapshot.leader, spell ~= nil and spell.off, dt)
  end
end

-- Moves in while the leader charges a spell, now and then.
function M:watchCharge(snapshot)
  local charge = snapshot and self.settings.spells and self.spells:charging()
  if not charge then
    self.director:endCast()
  elseif charge == "new" and self.shot and not self.director:isShortFight(snapshot) and self.director:showCast() then
    self.spells:movedIn()
    self.log(string.format("moving in on action %d", snapshot.leader.action))
  end
end

-- A huge hit on the leader gets a push in at any time; the rest waits like every special shot in a short fight.
function M:watchTrouble(snapshot, dt)
  local event, hurt = self.trouble:update(snapshot, dt)
  if not self.settings.reactions or not self.shot then return end
  if hurt and self.settings.punch then self.director:punchNow() end
  if event and not self.director:isShortFight(snapshot) and self.director:showTrouble(event) then
    self.trouble:shown(event)
    self.log("in trouble: " .. event.kind)
  end
end

-- One log line per area spell with how the raw cast values changed until the MP was taken.
function M:traceCast(leader, paid, dt)
  local spell, trace = leader.spell, self.trace
  if trace then trace.age = trace.age + dt end
  if spell and spell.area > 0 and not (trace and trace.action == leader.action) then
    trace = { action = leader.action, age = 0, steps = {} }
    self.trace = trace
    self.log(string.format("area spell %d, area %d, cost %d, from %s", leader.action, spell.area, spell.cost, spell.from or "?"))
  end
  if not trace then return end
  if leader.castState and leader.castState ~= trace.last and #trace.steps < 20 then
    trace.last = leader.castState
    trace.steps[#trace.steps + 1] = string.format("%.1f %s", trace.age, leader.castState)
  end
  if paid or not spell then
    if not trace.done then
      self.log(string.format("%s after %.1f s: %s", paid and "paid" or "gone", trace.age, table.concat(trace.steps, ", ")))
    end
    trace.done = true
    if not spell then self.trace = nil end
  end
end

function M:logWeapon(leader)
  local text = leader.ranged == nil and "unknown" or string.format("%s, reaches %.1f m", leader.ranged and "ranged" or "melee", leader.reach)
  if leader.height then text = text .. string.format("; %.1f high", leader.height) end
  if text ~= self.weapon then self.weapon = text; self.log("leader's weapon: " .. text) end
end

-- After a short fight the player walks on at once, so the camera goes back behind the leader.
function M:watchFacing(snapshot)
  local over = self.director:takeShortFightOver()
  if not snapshot then return end
  local offset = self.facing:update(snapshot.leader)
  if offset then self.log(string.format("facing known, off by %.0f degrees", math.deg(offset))) end
  if over and self.settings.behind then
    local yaw = self.facing:behind(snapshot.leader)
    if yaw then self.rig:goHome(yaw) end
    self.log("short fight over, " .. (yaw and "going behind the leader" or "facing not known"))
  end
end

-- What the leader and their enemy do besides attacking, to learn which numbers are special moves, and how the
-- source of a chosen command differs from that of a gambit.
function M:logActions(snapshot)
  local target = self.shot and self.shot.target
  local function note(who, actor)
    if self.actions[who] == actor.action then return end
    self.actions[who] = actor.action
    if actor.action == 0xFFFF or actor.action == ATTACK then return end
    local source = actor.source and string.format(", source %X (actor %X)", actor.source, actor.id) or ""
    self.log(string.format("%s action %d, mp %d%s", who, actor.action, actor.mp or 0, source))
  end
  note("leader", snapshot.leader)
  for _, enemy in ipairs(snapshot.enemies) do if enemy.id == target then note("enemy", enemy) end end
end

-- Fights with ordinary enemies are often over in seconds, too short for the opening sweep.
function M:facesLarge()
  for _, enemy in ipairs(self.snapshot.enemies) do
    if enemy.id == self.shot.target then return framing.isLarge(enemy) end
  end
  return false
end

function M:sample()
  local elapsed = self.sinceSample
  self.sinceSample = 0
  local snapshot, reason = self.observer:sample(elapsed)
  if reason == "leader unavailable" and self.shot and self.leaderDown < LEADER_DOWN_SECONDS then
    self.leaderDown = self.leaderDown + elapsed
    return
  end
  self.leaderDown = 0
  self.snapshot = snapshot
  if snapshot then 
    snapshot.cameraYaw = self.rig.heading and self.rig.heading.yaw
    self:logWeapon(snapshot.leader)
    snapshot.viewSide = self.settings.explore and self.explore.side or nil
  end
  local before = self.shot
  self.shot = self.director:update(snapshot, elapsed)
  self:watchSpells(snapshot, elapsed)
  self:watchTrouble(snapshot, elapsed)
  self:watchFacing(snapshot)
  if self.director:takePunch() and self.settings.punch then self.rig:punch(math.min(self.settings.intensity, 1)) end
  if not before and self.shot and not self.director.resumed and self.settings.intro and self:facesLarge() then self.introWait = INTRO_WAIT_SECONDS end
  if self.shot then
    self.scout:watchReach(self.shot, self.rig.reach)
    local goal = framing.compose(self.shot, snapshot, self.settings, self.fov)
    if goal then
      self.rig:aim(goal)
      self:scoutFor("shot")
      self.scout:aim(framing.places(self.shot, snapshot, self.settings, self.fov))
      local before = self.shot.turn
      local free = self.rig:free()
      if not self.shot.spread or free and free < SQUEEZED then self.scout:place(self.shot, goal.angle, elapsed, free) end
      if self.shot.turn ~= before then
        self.log(string.format("no room, moving round to %.0f degrees; %.1f m free at %.0f degrees, %.1f m there", self.shot.turn, free or 0, goal.angle,
                               self.scout:roomAt(self.shot.turn) or 0))
      end
    end
  end
  self:report(reason)
end

-- Starts the opening sweep when the leader stands still.
function M:stage(native, dt)
  if not self.shot then self.introWait = 0; return end
  if self.introWait > 0 then
    self.introWait = self.introWait - dt
    if self.rig:isFree() then
      self.introWait = 0
      self.rig:sweepIn(native, math.min(self.settings.intensity, 1))
    end
  end
end

function M:closeLens()
  self.focusing = false
  if not self.lens then return end
  self.camera:focusAt(nil)
  self.lens:release()
end

function M:releaseLens()
  self.focus:reset()
  self:closeLens()
end

function M:releaseVeil()
  self.veil:reset()
  if self.veilPort then self.veilPort:release() end
end

-- Draws whoever covers the leader see-through. `pose` is nil while the camera is the game's.
function M:thinOut(pose, dt)
  if not self.veilPort then return end
  local spread = self.shot and self.shot.spread
  local eye = self.settings.seeThrough and not self.partner and pose and pose.position or nil
  local list = self.veil:update(eye, self.snapshot, spread and spread.target, dt, self.shot and self.shot.target)
  if self.settings.seeThrough then
    for _, entry in ipairs(self.talk:clearView(pose, self.partner, dt)) do list[#list + 1] = entry end
  end
  self.veilPort:show(list)
  if #list > 0 and not self.veiled then self.log("see-through: " .. #list .. " in the way") end
  self.veiled = #list > 0
end

-- Blurs the background more the longer the fight lasts.
function M:pullFocus(pose, dt)
  if not self.lens then return end
  local own, reason = self.lens:readOwn()
  if reason ~= self.lensReason then
    self.lensReason = reason
    self.log(reason and "focus left alone: " .. reason
             or string.format("focus ready, the game's own is f/%.1f", own.fNumber))
  end
  if not own then self:releaseLens(); return end
  local lens = self.focus:update(pose, self.shot, self.snapshot, self.director.combatTime, self.settings.focus, own.fNumber, dt)
  if not lens then self:closeLens(); return end
  self.camera:focusAt(lens.distance)
  self.lens:open(lens.fNumber)
  if self.focusing ~= self.shot then
    self.focusing = self.shot
    self.log(string.format("focus at %.1f m, f/%.1f", lens.distance, lens.fNumber))
  end
end

function M:dropTalk()
  self.talk:reset()
  self.talking, self.partner = false, nil
  self:dropZoom()
end

-- Other mods change the field of view after this one. The poses keep to the camera's own, and what the picture is
-- drawn with follows in proportion while a talk is filmed.
function M:watchLens(native)
  if not self.zooming then
    self.drawn = self.camera:drawnFov()
    self.replaced = self.drawn and self.pose and math.abs(self.drawn - self.pose.fov) > OTHER_LENS and self.drawn or nil
  end
  self.lensRatio = self.camera.canZoom and self.drawn and self.drawn / native.fov or 1
end

-- Opens the lens in a tight spot, also when another mod sets the field of view.
function M:openUp(pose)
  local widen = pose.widen or 1
  if not self.shot or widen < 1.005 then return end
  local function wider(fov) return math.max(math.min(2 * math.atan(math.tan(fov / 2) * widen), MOST_FOV), fov) end
  pose.fov = wider(pose.fov)
  if self.replaced and self.camera.canZoom then pose.opened = wider(self.replaced) end
end

-- For the scout to feel for a corner beside the camera; only in a fight, and not while the picture moves to another leader.
function M:cornerCheck(pose)
  if not self.shot or self.rig.move or not pose.wanted then self.rig.corner = 0; return nil end
  self.rig.corner = self.scout:corner()
  return { eye = self.rig.eye, right = self.rig.rightOf(self.rig.eye, pose.pivot), free = self.rig:free() }
end

-- One line for each time the camera stays close to the leader because of a wall, with what keeps it there.
function M:watchTight(pose, dt)
  local free = self.shot and self.rig.reach < 0.95 and self.rig:free() or nil
  self.tightFor = free and free < SQUEEZED and (self.tightFor or 0) + dt or 0
  if self.tightFor >= TIGHT_LOG_SECONDS and self.tightFor - dt < TIGHT_LOG_SECONDS then
    self.log(string.format("tight: %.1f m from the leader%s%s, shot %s", free, self.rig:isFree() and "" or ", the player turned the camera or runs",
                           self.shot.spread and ", showing " .. self.shot.spread.group or "", self.shot.kind))
  end
end

function M:zoomFor(pose)
  local opened = pose ~= nil and pose.opened ~= nil
  self.talkLens = pose ~= nil and (self.talking or self.talkLens and self.rig.move ~= nil)
  self.zooming = opened or self.talkLens
  if opened then pose.drawn = pose.opened
  elseif self.zooming then pose.drawn = pose.fov * self.lensRatio end
  self.camera:zoom(self.zooming and pose.drawn or nil)
end

function M:dropZoom()
  self.zooming, self.talkLens = false, false
  self.camera:zoom(nil)
end

-- Some talks come with camera work of the game's own: another camera, or its usual one led away from the leader or
-- zoomed. Those stay the game's until the talk is over, or the two would take turns. `native` is nil for another camera.
function M:watchDirected(speaker, native, dt)
  if speaker then self.sinceTalk = 0 else self.sinceTalk = (self.sinceTalk or math.huge) + dt end
  if self.sinceTalk > TALK_OVER then self.directed, self.talkFrom = false, nil; return end
  if self.directed then return end
  if native and speaker then self.talkFrom = self.talkFrom or { lookAt = native.lookAt, fov = native.fov } end
  local from = self.talkFrom
  if not native or from and (vec.distance(native.lookAt, from.lookAt) > LED_AWAY or math.abs(native.fov / from.fov - 1) > ZOOMED) then
    self.directed = true
    self.log("this talk is filmed by the game")
  end
end

-- The close shot of the character the leader talks to, or nil. Fights come first.
function M:conversation(native, dt)
  local speaker = self.settings.talk and not self.shot and self.observer:conversation(dt) or nil
  self:watchDirected(speaker, native, dt)
  if self.directed then speaker = nil end
  local leader = vec.sub(native.lookAt, vec.new(0, follow.FOCUS, 0))
  local refused = speaker and (speaker.kind ~= 3 and "not a person" or talk.refuses(speaker, leader))
  local id = speaker and speaker.id
  if id ~= self.spokenTo then
    self.spokenTo = id
    if speaker then
      self.log(string.format("talking to %X, kind %d, %.2f high, eyes %.2f, face %s, %.1f m away%s%s", id, speaker.kind, speaker.height or 0,
                             speaker.eyes or 0, speaker.face and string.format("%.2f up", speaker.face.y - speaker.position.y) or "not found",
                             vec.distance(speaker.position, leader), speaker.facing and "" or ", facing not known",
                             refused and ", not filmed: " .. refused or ""))
    end
  end
  local shot, starts
  if speaker and not refused then
    speaker.fades = self.veilPort ~= nil and self.settings.seeThrough
    self:scoutFor("talk")
    local fov = native.fov * self.lensRatio
    local places, face = self.talk:places(speaker, leader, fov)
    self.scout:aim(places)
    local from = self.pose and self.pose.position or native.position
    shot, starts = self.talk:update(speaker, leader, from, fov, self.scout.room, dt)
    if shot then shot.fov = shot.fov / self.lensRatio end
    if starts then self.rig:startTalk(native) end
    local over = shot and self.talk.over
    if shot and (starts or over ~= self.overShoulder) then self.log(over and "filmed over the leader's shoulder" or "filmed close") end
    if shot then self.overShoulder = over end
    self.face = shot and shot.focus or face
  end
  if self.talking and not shot then self.rig:endTalk(); self.talk.id, self.face = nil, nil end
  self.talking = shot ~= nil
  self.partner = shot and speaker or nil
  return shot
end

-- True while the lens belongs to a talk.
function M:focusTalk(pose, dt)
  if not self.lens or not (self.talking or self.talk.open > 0) then return false end
  local own = self.lens:readOwn()
  local lens = own and self.talk:lens(pose, self.talking and self.face, self.settings.focus, own.fNumber, dt)
  if not lens then
    self:closeLens()
    return self.talking
  end
  self.camera:focusAt(lens.distance)
  self.lens:open(lens.fNumber)
  return true
end

function M:frame(dt)
  if self.observer:isPaused() then return end
  dt = vec.clamp(dt, 0, MAX_STEP)

  if self.camera:isFreeCameraOn() then
    self.camera:release()
    self:releaseLens()
    self:releaseVeil()
    self:dropTalk()
    self.rig:reset()
    self.explore:reset()
    return
  end
  local native = self.camera:isGameplayCamera() and self.camera:readNative()
  if not native then
    self:watchDirected(self.settings.talk and self.observer:conversation(dt) or nil, nil, dt)
    self.camera:release()
    self:releaseLens()
    self:releaseVeil()
    self:dropTalk()
    self.rig:cut()
    self.explore:reset()
    self.sinceSample = SAMPLE_SECONDS  -- the first picture after it needs to know whether the fight goes on
    return
  end

  self.fov = native.fov
  self.sinceSample = self.sinceSample + dt
  local leader = self.observer:leaderMember()
  local swapped = self.leader ~= nil and leader ~= self.leader
  self.leader = leader
  if swapped or self.director:isHeld() or self.sinceSample >= SAMPLE_SECONDS then self:sample() end
  if self.settings.probe then return end
  if swapped and self.shot then self.rig:glide() end

  self:watchLens(native)
  local close = self:conversation(native, dt)
  local engaged = self.shot ~= nil
  if not self.director:isHeld() then self.rig:arrive(engaged) end
  local follow = self.camera:readFollow()
  if follow then
    self.rig:trackPlayer(native, follow, dt)
    self:stage(native, dt)
    local yaw, tilt = self.rig:steer(follow, engaged, dt, self.settings.explore and self.settings.playerFollow)
    if yaw and not close then self.camera:steer(yaw, tilt) end
  end
  local pose
  if close then
    self.explore:update(self.settings.explore and follow ~= nil, self.rig.speed, dt)
    pose = self.rig:talkPose(close, dt, self.camera:blockedAt())
  else
    pose = self.rig:pose(native, engaged, dt, self.camera:blockedAt(), self:shoulder(native, follow, dt))
  end
  if pose then
    -- The checks start from the picture's pivot, which is the face only once the glide has arrived there.
    pose.probe = (not close or not self.rig.move) and self.scout:step(close and close.focus or native.lookAt, self.camera:probed(), self:cornerCheck(pose)) or nil
    self:watchTight(pose, dt)
    self:openUp(pose)
    self.pose = pose
    self:zoomFor(pose)
    self.camera:show(pose)
    if not self:focusTalk(pose, dt) then self:pullFocus(pose, dt) end
  else
    self:zoomFor(nil)
    self.camera:release()
    self:releaseLens()
  end
  self:thinOut(pose, dt)
end

return M
