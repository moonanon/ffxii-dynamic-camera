-- Opening of the lens in the game's own depth of field. The game copies it for the renderer every frame, so
-- writing it is enough. It stays as written, so the game's own has to be put back. The distance goes through the
-- camera hook, because the game sets it anew every frame.
local vec = require("dynamic_battle_camera.vec")

local M = {}
M.__index = M

function M.new(memory, addresses)
  return setmetatable({ memory = memory, at = addresses.lens, own = nil, written = nil }, M)
end

function M:read(base)
  local m, a = self.memory, self.at
  return { on = m.readU8(base + a.on), fNumber = m.readFloat(base + a.fNumber) }
end

function M:write(base, values)
  local m, a = self.memory, self.at
  m.writeFloat(base + a.fNumber, values.fNumber)
  m.writeU8(base + a.on, values.on)
end

local function same(a, b) return a.on == b.on and a.fNumber == b.fNumber end

local function sane(v)
  return v.on <= 1 and vec.isFinite(v.fNumber) and v.fNumber > 0.01 and v.fNumber < 1e4
end

-- The lens as the game set it, or nil and why the mod has to keep off it.
function M:readOwn()
  local m, a = self.memory, self.at
  local options, base = m.readU64(a.options), m.readU64(a.pointer)
  if options == 0 or base == 0 then return nil, "not ready" end
  if m.readU32(options + a.enabled) == 0 then return nil, "Depth of Field is off in the game's settings" end
  if m.readU16(a.scriptedUnit) ~= 0xFFFF then return nil, "a script is using it" end
  local now = self:read(base)
  if not sane(now) then return nil, "unexpected values" end
  -- Anything the mod did not write is a new value of the game's, from a new map for example.
  if not self.written or self.base ~= base or not same(now, self.written) then
    self.own, self.written, self.base = now, nil, base
  end
  return self.own
end

function M:open(fNumber)
  if not self.own or not vec.isFinite(fNumber) then return end
  self:write(self.base, { on = 1, fNumber = fNumber })
  self.written = self:read(self.base)
end

function M:release()
  local written = self.written
  self.written = nil
  if not written or self.memory.readU64(self.at.pointer) ~= self.base then return end
  if same(self:read(self.base), written) then self:write(self.base, self.own) end
end

return M
