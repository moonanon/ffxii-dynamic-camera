-- Reads battle state from the game and returns a normalised snapshot, or nil and a reason.
--   snapshot = { inCombat, leader = Actor, party = { Actor }, enemies = { Actor }, fallen = { { id, position } } }
--              The app adds cameraYaw, the direction from the leader to the game's camera.
--   Actor    = { id = pool address, position = vec, target = id or nil, action = number, hp, maxHp, mp = number,
--                height, radius = metres or nil, model = address or nil }
-- The leader also has `spell` = { area = metres, 0 for a single target, cost = MP } while their action is one,
-- `facing` = the way they face in radians, `source`, where the game says the action came from, and `castState`,
-- raw values as text while `spell` is there.
-- It has `ranged` = whether their weapon shoots and `reach` = metres it reaches, both nil when not known.
-- `enemies` holds only enemies engaged with the party.
local vec = require("dynamic_battle_camera.vec")
local areaActions = require("dynamic_battle_camera.game.area_actions")

local M = {}
M.__index = M

local RESCAN_SECONDS = 1.0
local ENGAGE_RANGE = 30
local MAX_AREA = 30                  -- metres; a larger one means the action list was not found
local SEARCH_SECONDS, NEARBY = 0.3, 4  -- between two looks at who is around a speaker, and metres from them
local LOWEST_EYES, USUAL_EYES = 0.2, 1.7  -- metres above the feet
local STRETCH, FACE_ASIDE = 1.35, 1.2     -- a face higher than this share of the usual, or further from the feet in metres, was read wrong
local PERSON = 3                     -- kind of unit that walks about
local MIN_SIZE, MAX_SIZE = 0.05, 80  -- metres; anything else is not a real measurement

function M.new(memory, addresses)
  return setmetatable({
    memory = memory, at = addresses, known = nil, sinceScan = 0,
  }, M)
end

-- Drops everything tied to the current map.
function M:reset()
  self.known, self.sinceScan = nil, 0
  self.speaker, self.others = nil, nil
end

function M:isPaused()
  local m, s = self.memory, self.at.state
  return m.readU64(s.autoPause) ~= 0 or m.readU64(s.manualPause) ~= 0
end

-- Cheap enough to read every frame.
function M:leaderMember()
  return self.memory.readU8(self.at.save.party + self.at.save.leader)
end

function M:partyRecords()
  local m, s = self.memory, self.at.save
  if m.readU64(s.pointer) ~= s.party or m.readU32(s.party) ~= s.marker then return nil end
  local records, leader = {}, nil
  local leaderId = m.readU8(s.party + s.leader)
  for slot = 0, s.slotCount - 1 do
    local id = m.readU16(s.party + s.slots + 2 * slot) & 0xFF
    if id <= s.maxMember then
      local record = s.party + s.records + id * s.recordSize
      records[record] = true
      if id == leaderId then leader = record end
    end
  end
  return records, leader
end

function M:scanPool(records)
  local m, a = self.memory, self.at.actors
  local base, count = m.readU64(a.poolPointer), m.readS32(a.count)
  if base == 0 or count <= 0 or count > a.maxCount then return nil end
  local known = { base = base, party = {}, enemies = {} }
  for i = 0, count - 1 do
    local actor = base + i * a.stride
    local record = m.readU64(actor + a.record)
    if record ~= 0 then
      if records[record] then
        known.party[#known.party + 1] = { actor = actor, record = record }
      elseif m.readU8(record + a.recordSide) == 1 then
        known.enemies[#known.enemies + 1] = { actor = actor, record = record }
      end
    end
  end
  return known
end

-- Address of the unit a handle stands for, or nil.
function M:unitOf(handle)
  local m, h, u = self.memory, self.at.handles, self.at.unit
  if handle == 0 or (m.readU8(h.gate) & 0x10) == 0 then return nil end
  local class, index, generation = (handle >> 16) & 0xF, handle & 0xFFFF, (handle >> 20) & 0x7FF
  if class >= 5 then return nil end
  local manager = h.manager + class * h.stride
  local list = m.readU64(manager + 8)
  if list == 0 or m.readU64(manager) == 0 or (m.readU8(manager + 0x10) & 1) == 0 then return nil end
  if index >= m.readS32(manager + 0x20) or index >= m.readS32(list) then return nil end
  local wrapper = m.readU64(list + 8 + 8 * index)
  if wrapper == 0 or m.readU16(wrapper + u.generation) ~= generation then return nil end
  return wrapper
end

function M:resolveHandle(handle)
  local unit = self:unitOf(handle)
  local actor = unit and self.memory.readU64(unit + self.at.unit.actor) or 0
  return actor ~= 0 and actor or nil
end

function M:targetOf(entry)
  return self:resolveHandle(self.memory.readU32(entry.actor + self.at.actors.targetHandle))
end

function M:positionOf(actor)
  return self:unitPosition(self.memory.readU64(actor + self.at.actors.unit))
end

function M:unitPosition(unit)
  local m, u = self.memory, self.at.unit
  if unit == 0 then return nil end
  local kind = m.readU8(unit + u.kind) >> 5
  if kind ~= 1 and kind ~= 3 then return nil end
  local at = m.readU64(unit + u.position)
  if at == 0 then return nil end
  local p = vec.new(m.readFloat(at), m.readFloat(at + 4), m.readFloat(at + 8))
  return vec.isFiniteVec(p) and p or nil
end

-- Address of the model the actor is drawn with, or nil.
function M:modelOf(actor)
  return self:unitModel(self.memory.readU64(actor + self.at.actors.unit))
end

function M:unitModel(unit)
  local m, o = self.memory, self.at.models
  local link = m.readU64(unit + self.at.unit.modelIndex)
  local list = m.readU64(o.listPointer)
  if link == 0 or list == 0 then return nil end
  local index = m.readS32(link)
  if index < 0 or index >= o.maxCount then return nil end
  local model = list + index * o.stride
  return m.readU32(model + o.flags) ~= 0 and model or nil
end

-- Height and mean radius of the body the model declares, or nil.
function M:sizeOf(model)
  local m, o = self.memory, self.at.models
  local data = model and m.readU64(model + o.data) or 0
  if data == 0 then return nil end
  local shape, scale, size = data + m.readU16(data + o.shape), m.readFloat(model + o.scale), {}
  for axis = 0, 2 do
    local metres = m.readFloat(shape + o.size + 4 * axis) * m.readFloat(model + o.baseScale + 4 * axis)
                   * m.readFloat(model + o.axisScale + 4 * axis) * scale
    if not (metres >= MIN_SIZE and metres <= MAX_SIZE) then return nil end
    size[axis] = metres
  end
  return size[1], (size[0] + size[2]) / 4
end

-- How high above the feet the model file puts the eyes of somebody who stands, or nil.
function M:eyesOf(model)
  local m, o = self.memory, self.at.models
  local data = model and m.readU64(model + o.data) or 0
  local start = data ~= 0 and m.readU16(data + o.skeleton) or 0
  if start == 0 then return nil end
  local metres = m.readFloat(data + start + o.eyes + 4) * m.readFloat(model + o.baseScale + 4) * m.readFloat(model + o.axisScale + 4)
                 * m.readFloat(model + o.scale)
  return metres >= LOWEST_EYES and metres <= MAX_SIZE and metres or nil
end

-- Address of the model's skeleton as it stands now, or nil.
function M:skeletonOf(model)
  local m, o, base = self.memory, self.at.models, self.memory.readU64(self.at.actions.packBase)
  local group, number = m.readU32(model + o.group), m.readS32(model + o.number)
  local list = group ~= 0 and number >= 0 and m.readU64(base + group + o.groupList) or 0
  if list == 0 then return nil end
  local entries, blocks = m.readU64(list + o.entries), m.readU64(list + o.blocks)
  if entries == 0 or blocks == 0 or m.readS32(entries + 16 * number) == -1 then return nil end
  local block = m.readU32(blocks + 32 * (number >> (m.readU32(list + o.shift) & 31)) + o.blockAddress)
  if block == 0 then return nil end
  return base + block + (m.readU32(list + o.mask) & number) * m.readU32(list + o.stride2)
end

-- Where the face is now, or nil. `position` is where its owner stands and `eyes` how high it is when they stand upright.
function M:faceOf(model, position, eyes)
  local m, o = self.memory, self.at.models
  local data = model and m.readU64(model + o.data) or 0
  local start = data ~= 0 and m.readU16(data + o.points) or 0
  if start == 0 then return nil end
  local point = data + start
  local bone, skeleton = m.readU16(point), self:skeletonOf(model)
  if bone == o.noBone or not skeleton then return nil end
  local count, bones = m.readU16(skeleton + o.boneCount), m.readU32(skeleton + o.bones)
  if bones == 0 or count > o.mostBones or bone >= count then return nil end
  local matrix = m.readU64(self.at.actions.packBase) + bones + bone * o.boneSize + o.boneMatrix
  local x, y, z = m.readFloat(point + 4), m.readFloat(point + 8), m.readFloat(point + 12)
  local function along(axis)
    return x * m.readFloat(matrix + axis) + y * m.readFloat(matrix + 0x10 + axis) + z * m.readFloat(matrix + 0x20 + axis)
           + m.readFloat(matrix + 0x30 + axis)
  end
  local face = vec.new(along(0), along(4), along(8))
  if not vec.isFiniteVec(face) then return nil end
  local up, aside = face.y - position.y, math.sqrt((face.x - position.x) ^ 2 + (face.z - position.z) ^ 2)
  if up < LOWEST_EYES or up > (eyes or USUAL_EYES) * STRETCH or aside > FACE_ASIDE then return nil end
  return face
end

-- Address of the first row of the game's action list, or nil if what is there does not look like it.
function M:actionRows()
  local m, l = self.memory, self.at.actions
  local list, base = m.readU64(l.descriptor), m.readU64(l.packBase)
  if list == 0 or m.readU16(list + l.stride) ~= l.rowSize or m.readU16(list + l.count) <= l.lastSpell then
    return nil
  end
  local rows = (base + m.readU32(list + l.rows)) & 0xFFFFFFFF
  if rows ~= self.checkedRows then
    self.checkedRows, self.rowsFit = rows, rows >= 0x10000
    for action = 0, self.rowsFit and l.lastSpell or -1 do
      local row = rows + action * l.rowSize
      local area, cost = m.readU8(row + l.area), m.readU8(row + l.cost)
      if cost < 1 or cost > 99 or area > MAX_AREA then self.rowsFit = false; break end
    end
  end
  return self.rowsFit and rows or nil
end

-- Area and cost of a magick, item, technick or attack, or nil for anything else.
function M:spellOf(action)
  local m, l = self.memory, self.at.actions
  if action > l.last then return nil end
  local rows = self:actionRows()
  if rows then
    local row = rows + action * l.rowSize
    return { area = m.readU8(row + l.area), cost = action <= l.lastSpell and m.readU8(row + l.cost) or 0, from = "memory" }
  end
  local known = areaActions[action]
  return { area = known and known[1] or 0, cost = known and known[2] or 0, from = "backup" }
end

-- Whether a character's weapon is a ranged one, and how many metres it reaches; nil when not known.
function M:weaponOf(record)
  local m, l = self.memory, self.at.weapons
  local list, index = m.readU64(l.descriptor), m.readU16(record + self.at.actors.recordWeapon) - l.first
  if list == 0 or m.readU16(list + l.stride) ~= l.rowSize or index < 0 or index >= m.readU16(list + l.count) then return nil end
  local rows = (m.readU64(self.at.actions.packBase) + m.readU32(list + l.rows)) & 0xFFFFFFFF
  if rows < 0x10000 then return nil end
  local row = rows + index * l.rowSize
  local reach = m.readU8(row + l.reach)
  if m.readU8(row + l.category) > l.lastCategory or reach == 0 then return nil end
  return m.readU8(row + l.distance) == l.ranged, reach / 10
end

function M:facingOf(actor)
  return self:unitFacing(self.memory.readU64(actor + self.at.actors.unit))
end

function M:unitFacing(unit)
  local m, u = self.memory, self.at.unit
  local offset = u.facing[m.readU8(unit + u.kind) >> 5]
  local yaw = offset and m.readFloat(m.readU64(unit + u.position) + offset)
  return yaw and yaw == yaw and math.abs(yaw) < 100 and yaw or nil
end

-- Calls `visit(unit)` for every unit on the map until it returns true.
function M:eachUnit(visit)
  local m, h, t = self.memory, self.at.handles, self.at.talk
  for class = 0, t.classes - 1 do
    local manager = h.manager + class * h.stride
    local list = (m.readU8(manager + 0x10) & 1) ~= 0 and m.readU64(manager + 8) or 0
    local count = list ~= 0 and m.readS32(list) or 0
    for i = 0, count <= t.mostUnits and count - 1 or -1 do
      local unit = m.readU64(list + 8 + 8 * i)
      if unit ~= 0 and visit(unit) then return end
    end
  end
end

function M:isSpeaking(unit)
  local t = self.at.talk
  return (self.memory.readU8(unit + t.unitFlags) & t.speaking) ~= 0
end

-- Whom the player is talking to: { id, kind, position, height, eyes = metres above the feet or nil, face = where it is now
-- or nil, radius, facing, others = { { position, model } } for the people near them, the leader too }, or nil. Cheap while nobody talks.
function M:conversation(dt)
  local m, t = self.memory, self.at.talk
  if m.readU8(t.running) ~= 1 or m.readU8(self.at.state.gameState) ~= 2 or m.readU32(self.at.state.mapLoadState) ~= 1 then
    self.speaker, self.others, self.sinceSearch = nil, nil, nil
    return nil
  end
  self.sinceSearch = (self.sinceSearch or math.huge) + dt
  local search = self.sinceSearch >= SEARCH_SECONDS
  if self.speaker and not self:isSpeaking(self.speaker) then self.speaker = nil end
  if not self.speaker and search then
    local unit = self:unitOf(m.readU32(t.target))
    if unit and self:isSpeaking(unit) then self.speaker = unit
    else self:eachUnit(function(u) if self:isSpeaking(u) then self.speaker = u; return true end end) end
  end
  local position = self.speaker and self:unitPosition(self.speaker)
  if search then
    self.sinceSearch, self.others = 0, {}
    if position then
      self:eachUnit(function(u)
        local near = u ~= self.speaker and m.readU8(u + self.at.unit.kind) >> 5 == PERSON and self:unitPosition(u)
        local model = near and vec.distance(near, position) < NEARBY and self:unitModel(u)
        if model then self.others[#self.others + 1] = { position = near, model = model } end
      end)
    end
  end
  if not position then return nil end
  local model = self:unitModel(self.speaker)
  local height, radius = self:sizeOf(model)
  local eyes = self:eyesOf(model)
  return { id = self.speaker, kind = m.readU8(self.speaker + self.at.unit.kind) >> 5, position = position,
           height = height, eyes = eyes, face = self:faceOf(model, position, eyes), radius = radius,
           facing = self:unitFacing(self.speaker), others = self.others }
end

function M:castStateOf(actor)
  local values = {}
  for i, offset in ipairs(self.at.actors.castState) do
    values[i] = string.format("%X", self.memory.readU32(actor + offset))
  end
  return table.concat(values, "/")
end

-- Entries still valid now, with positions. An actor slot whose record changed has been reused.
function M:liveActors(entries)
  local m, a, live = self.memory, self.at.actors, {}
  for _, entry in ipairs(entries) do
    if m.readU64(entry.actor + a.record) == entry.record and (m.readU8(entry.actor + a.flags) & 0x10) ~= 0
       and m.readS32(entry.record + a.recordHp) > 0 then
      local position = self:positionOf(entry.actor)
      if position then
        local model = self:modelOf(entry.actor)
        local height, radius = self:sizeOf(model)
        live[#live + 1] = { id = entry.actor, position = position, target = self:targetOf(entry),
                            action = m.readU16(entry.actor + a.action),
                            hp = m.readS32(entry.record + a.recordHp),
                            maxHp = m.readS32(entry.record + a.recordMaxHp),
                            mp = m.readU16(entry.record + a.recordMp), record = entry.record,
                            height = height, radius = radius, model = model }
      end
    end
  end
  return live
end

-- Party members out of HP.
function M:fallenActors(entries)
  local m, a, fallen = self.memory, self.at.actors, {}
  for _, entry in ipairs(entries) do
    if m.readU64(entry.actor + a.record) == entry.record and m.readS32(entry.record + a.recordHp) <= 0 then
      local position = self:positionOf(entry.actor)
      if position then fallen[#fallen + 1] = { id = entry.actor, position = position } end
    end
  end
  return fallen
end

function M:sample(dt)
  local m, s = self.memory, self.at.state
  if m.readU8(s.gameState) ~= 2 or m.readU32(s.mapLoadState) ~= 1 then
    self:reset()
    return nil, "not in the field"
  end
  local records, leaderRecord = self:partyRecords()
  if not records or not leaderRecord then return nil, "no party" end

  self.sinceScan = self.sinceScan + dt
  if not self.known or self.known.base ~= m.readU64(self.at.actors.poolPointer)
     or self.sinceScan >= RESCAN_SECONDS then
    self.known, self.sinceScan = self:scanPool(records), 0
    if not self.known then return nil, "no actors" end
  end

  local party, leader = self:liveActors(self.known.party), nil
  local isParty, targeted = {}, {}
  for _, actor in ipairs(party) do
    isParty[actor.id] = true
    if actor.target then targeted[actor.target] = true end
    if actor.record == leaderRecord then leader = actor end
  end
  if not leader then return nil, "leader unavailable" end
  leader.spell, leader.facing = self:spellOf(leader.action), self:facingOf(leader.id)
  leader.ranged, leader.reach = self:weaponOf(leader.record)
  leader.done = (m.readU32(leader.id + self.at.actors.progress) & 0x02) ~= 0
  if leader.spell then leader.castState = self:castStateOf(leader.id) end
  leader.source = m.readU64(leader.id + self.at.actors.actionSource)

  local weaponsNeeded = (m.readU8(s.weaponFlags) & 0x04) ~= 0
  local enemies = {}
  for _, enemy in ipairs(self:liveActors(self.known.enemies)) do
    local engaged = (enemy.target and isParty[enemy.target]) or (weaponsNeeded and targeted[enemy.id])
    if engaged and vec.distance(enemy.position, leader.position) <= ENGAGE_RANGE then
      enemies[#enemies + 1] = enemy
    end
  end
  return { inCombat = #enemies > 0, leader = leader, party = party, enemies = enemies,
           fallen = self:fallenActors(self.known.party) }
end

return M
