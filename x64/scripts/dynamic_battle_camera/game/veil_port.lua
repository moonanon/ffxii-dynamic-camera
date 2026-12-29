-- Draws chosen models see-through. Every model has fade channels that multiply into its transparency; the game does
-- not use channel 3. The hook sits where the game has decided, once per frame and model, that the camera is not
-- inside a character, and sets that channel for our models. What a character carries follows them.
-- Channel 4, which the game uses right there, does not blend: it switches to a shader that drops the character.
local M = {}
M.__index = M

local SLOTS = 16  -- a model keeps its slot after it is solid again, until another one needs it

-- rbx holds the model. 0x3E5D60(model, channel, value, frames) moves a fade channel towards a value.
local STUB = [[
dbc_veil_hook:
  lea rax,[dbc_veiled]
  xor edx,edx
dbc_veil_next:
  cmp rbx,[rax]
  je dbc_veil_found
  add rax,0x10
  inc edx
  cmp edx,0x10
  jb dbc_veil_next
  jmp dbc_veil_done

dbc_veil_found:
  movss xmm2,[rax+0x08]
  mov r9d,0x01
  mov edx,0x03
  mov rcx,rbx
  call 0x003E5D60
dbc_veil_done:
  mov r9d,0x03
  jmp 0x0042EC96

  .align 0x10
dbc_veiled:
  .dq ]] .. string.rep("0x00, ", 2 * SLOTS - 1) .. [[0x00
]]

M.stub = STUB

function M.new(memory, addresses)
  return setmetatable({ memory = memory, at = addresses.veil, list = nil, models = {}, last = 0 }, M)
end

-- Call after the camera port has recognised the game version.
function M:install()
  local m, at = self.memory, self.at
  local actual = m.readArray(at.hook, #at.original)
  for i, byte in ipairs(at.original) do
    if actual[i] ~= byte then return false, "already used by another mod" end
  end
  if m.assemble(STUB, { "dbc_veil_hook", "dbc_veiled" }) == 0 then return false, "could not assemble the code" end
  local hook, list = m.getSymbol("dbc_veil_hook"), m.getSymbol("dbc_veiled")
  if hook == 0 or list == 0 then return false, "missing symbol" end
  if m.assemble("jmp %dbc_veil_hook%\nnop", at.hook) == 0 then return false, "could not patch the game" end
  self.list = list
  return true
end

-- `models` is a list of { model, opacity }. Everyone else turns solid: the game does not reset the channel, so their
-- slot stays with the value for solid.
function M:show(models)
  if not self.list then return end
  local wanted, held = {}, {}
  for _, entry in ipairs(models) do wanted[entry.model] = entry.opacity end
  for slot = 1, SLOTS do
    local model = self.models[slot]
    if model then
      held[model] = true
      self.memory.writeFloat(self.list + (slot - 1) * 0x10 + 8, wanted[model] or 1)
    end
  end
  for _, entry in ipairs(models) do
    if not held[entry.model] then self:take(entry, wanted) end
  end
end

-- Gives a model the slot that has been out of use the longest.
function M:take(entry, wanted)
  for _ = 1, SLOTS do
    self.last = self.last % SLOTS + 1
    if not wanted[self.models[self.last] or 0] then
      local at = self.list + (self.last - 1) * 0x10
      self.models[self.last] = entry.model
      self.memory.writeFloat(at + 8, entry.opacity)
      self.memory.writeU64(at, entry.model)
      return
    end
  end
end

function M:release() self:show({}) end

return M
