-- Reads battle state from the game and returns a normalised snapshot, or nil and a reason.
--   snapshot = { inCombat, leader = Actor, party = { Actor }, enemies = { Actor } }
--   Actor    = { id = pool address, position = vec, target = id or nil, action = number, hp = number,
--                height, radius = metres or nil }
-- `enemies` holds only enemies engaged with the party.
local vec = require("dynamic_battle_camera.vec")

local M = {}
M.__index = M

local RESCAN_SECONDS = 1.0
local ENGAGE_RANGE = 30
local MIN_SIZE, MAX_SIZE = 0.05, 80  -- metres; anything else is not a real measurement

function M.new(memory, addresses)
  return setmetatable({
    memory = memory, at = addresses, known = nil, sinceScan = 0,
  }, M)
end

-- Drops everything tied to the current map.
function M:reset()
  self.known, self.sinceScan = nil, 0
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

function M:resolveHandle(handle)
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
  local actor = m.readU64(wrapper + u.actor)
  return actor ~= 0 and actor or nil
end

function M:targetOf(entry)
  return self:resolveHandle(self.memory.readU32(entry.actor + self.at.actors.targetHandle))
end

function M:positionOf(actor)
  local m, u = self.memory, self.at.unit
  local unit = m.readU64(actor + self.at.actors.unit)
  if unit == 0 then return nil end
  local kind = m.readU8(unit + u.kind) >> 5
  if kind ~= 1 and kind ~= 3 then return nil end
  local at = m.readU64(unit + u.position)
  if at == 0 then return nil end
  local p = vec.new(m.readFloat(at), m.readFloat(at + 4), m.readFloat(at + 8))
  return vec.isFiniteVec(p) and p or nil
end

-- Height and mean radius of the body the actor's model declares, or nil.
function M:sizeOf(actor)
  local m, o = self.memory, self.at.models
  local link = m.readU64(m.readU64(actor + self.at.actors.unit) + self.at.unit.modelIndex)
  local list = m.readU64(o.listPointer)
  if link == 0 or list == 0 then return nil end
  local index = m.readS32(link)
  if index < 0 or index >= o.maxCount then return nil end
  local model = list + index * o.stride
  local data = m.readU64(model + o.data)
  if m.readU32(model + o.flags) == 0 or data == 0 then return nil end
  local shape, scale, size = data + m.readU16(data + o.shape), m.readFloat(model + o.scale), {}
  for axis = 0, 2 do
    local metres = m.readFloat(shape + o.size + 4 * axis) * m.readFloat(model + o.baseScale + 4 * axis)
                   * m.readFloat(model + o.axisScale + 4 * axis) * scale
    if not (metres >= MIN_SIZE and metres <= MAX_SIZE) then return nil end
    size[axis] = metres
  end
  return size[1], (size[0] + size[2]) / 4
end

-- Entries still valid now, with positions. An actor slot whose record changed has been reused.
function M:liveActors(entries)
  local m, a, live = self.memory, self.at.actors, {}
  for _, entry in ipairs(entries) do
    if m.readU64(entry.actor + a.record) == entry.record and (m.readU8(entry.actor + a.flags) & 0x10) ~= 0
       and m.readS32(entry.record + a.recordHp) > 0 then
      local position = self:positionOf(entry.actor)
      if position then
        local height, radius = self:sizeOf(entry.actor)
        live[#live + 1] = { id = entry.actor, position = position, target = self:targetOf(entry),
                            action = m.readU16(entry.actor + a.action),
                            hp = m.readS32(entry.record + a.recordHp), record = entry.record,
                            height = height, radius = radius }
      end
    end
  end
  return live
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

  local weaponsNeeded = (m.readU8(s.weaponFlags) & 0x04) ~= 0
  local enemies = {}
  for _, enemy in ipairs(self:liveActors(self.known.enemies)) do
    local engaged = (enemy.target and isParty[enemy.target]) or (weaponsNeeded and targeted[enemy.id])
    if engaged and vec.distance(enemy.position, leader.position) <= ENGAGE_RANGE then
      enemies[#enemies + 1] = enemy
    end
  end
  return { inCombat = #enemies > 0, leader = leader, party = party, enemies = enemies }
end

return M
