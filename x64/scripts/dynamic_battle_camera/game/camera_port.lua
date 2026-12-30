-- Substitutes the camera the game renders from. The hook sits where the finished camera is handed to
-- the renderer. When active, the gameplay camera is copied to a private struct, our pose is written on
-- the copy, the game's own function rebuilds its view matrices, and the renderer gets the copy. The
-- native camera is never written, so clearing the active flag restores it. Cameras in other slots
-- (cutscenes, events) always pass through.
-- While active, the hook also runs the game's own wall sweep from the pose's pivot to where the camera
-- would like to be. It has to run on the game's thread; the result is read back for the
-- next frame. A second sweep does the same for a place the scout asks about.
-- The game has just focused on the leader as seen from its own camera; `focusAt` replaces that distance.
-- The Insurgent's Vision replaces the field of view later on, right before the picture is drawn. `zoom` sets it after
-- that, and `drawnFov` tells what was really used.
local vec = require("dynamic_battle_camera.vec")

local M = {}
M.__index = M

-- rbx holds the selected camera slot. Eye, look-at and field of view live at +0x90, +0xA0 and +0x08;
-- A pose is eye, look-at and field of view, then at +0x20 the sweeps' start, at +0x30 the first one's
-- end and at +0x40 the second one's.
-- +0xC0 selects how the up vector is derived (2: from the roll at +0xC4).
local STUB = [[
dbc_hook:
  mov rcx,[0x020972F0]
  mov dword ptr [dbc_gameplay],0x00
  lea rax,[0x02097520]
  cmp rbx,rax
  jne dbc_return
  cmp dword ptr [rbx+0xF0],0x01
  jne dbc_return
  mov dword ptr [dbc_gameplay],0x01

  mov eax,[dbc_active]
  test eax,eax
  je dbc_return

  dec eax
  shl eax,0x07
  lea rdx,[dbc_poses]
  add rdx,rax
  sub rsp,0x40
  mov [rsp+0x30],rdx
  xor ecx,ecx
  call 0x0026E500
  test rax,rax
  je dbc_swept
  mov [rsp+0x38],rax
  mov rcx,rax
  lea rdx,[dbc_reached]
  mov r9,[rsp+0x30]
  lea r8,[r9+0x20]
  add r9,0x30
  mov dword ptr [rsp+0x20],0x00
  mov dword ptr [rsp+0x28],0x3E8A3D71
  call 0x00230C00
  inc eax
  mov [dbc_swept_state],eax
  mov rcx,[rsp+0x38]
  lea rdx,[dbc_probed]
  mov r9,[rsp+0x30]
  lea r8,[r9+0x20]
  add r9,0x40
  mov dword ptr [rsp+0x20],0x00
  mov dword ptr [rsp+0x28],0x3E8A3D71
  call 0x00230C00
  inc eax
  mov [dbc_probed_state],eax
dbc_swept:
  mov r11,[rsp+0x30]
  add rsp,0x40
  mov rcx,[0x020972F0]

  lea r8,[dbc_camera]
  xor edx,edx
dbc_copy:
  movups xmm0,[rcx+rdx]
  movups [r8+rdx],xmm0
  add edx,0x10
  cmp edx,0xD0
  jb dbc_copy

  mov rdx,r11
  mov eax,[rdx]
  mov [r8+0x90],eax
  mov eax,[rdx+0x04]
  mov [r8+0x94],eax
  mov eax,[rdx+0x08]
  mov [r8+0x98],eax
  mov eax,[rdx+0x0C]
  mov [r8+0xA0],eax
  mov eax,[rdx+0x10]
  mov [r8+0xA4],eax
  mov eax,[rdx+0x14]
  mov [r8+0xA8],eax
  mov eax,[rdx+0x18]
  mov [r8+0x08],eax

  cmp dword ptr [r8+0xC0],0x02
  je dbc_apply
  mov dword ptr [r8+0xC0],0x02
  mov dword ptr [r8+0xC4],0x00

dbc_apply:
  mov rcx,r8
  call 0x003CBD60
  lea rcx,[dbc_camera]
  mov [0x020972F0],rcx

  mov eax,[dbc_focus]
  test eax,eax
  je dbc_return
  movss xmm1,[dbc_focus]
  xor r8d,r8d
  mov ecx,0x02
  call 0x001825C0
  mov rcx,[0x020972F0]

dbc_return:
  jmp 0x0025992D

  .align 0x10
dbc_zoom_hook:
  cmp dword ptr [dbc_gameplay],0x01
  jne dbc_zoom_done
  cmp dword ptr [dbc_zoom],0x00
  je dbc_zoom_done
  movss xmm0,[dbc_zoom]
dbc_zoom_done:
  addss xmm0,[0x02AEDF9C]
  jmp 0x0038237C

  .align 0x10
dbc_camera:
  .dq ]] .. string.rep("0x00, ", 25) .. [[0x00
dbc_poses:
  .dq ]] .. string.rep("0x00, ", 31) .. [[0x00
dbc_reached:
  .dq 0x00, 0x00
dbc_probed:
  .dq 0x00, 0x00
dbc_active:
  .dd 0x00
dbc_gameplay:
  .dd 0x00
dbc_swept_state:
  .dd 0x00
dbc_probed_state:
  .dd 0x00
dbc_focus:
  .dd 0x00
dbc_zoom:
  .dd 0x00
]]

M.stub = STUB

local SYMBOLS = { "dbc_hook", "dbc_poses", "dbc_active", "dbc_gameplay", "dbc_reached", "dbc_swept_state",
                  "dbc_probed", "dbc_probed_state", "dbc_focus", "dbc_zoom", "dbc_zoom_hook" }
local LEAST_FOV, MOST_FOV = 0.2, 2.4  -- radians; anything else was read wrong

function M.new(memory, addresses)
  return setmetatable({ memory = memory, at = addresses.camera, signature = addresses.signature,
                        imageBase = addresses.imageBase, follow = addresses.follow,
                        symbols = nil, buffer = 0 }, M)
end

local function sameBytes(memory, address, expected)
  local actual = memory.readArray(address, #expected)
  if #actual ~= #expected then return false end
  for i = 1, #expected do
    if actual[i] ~= expected[i] then return false end
  end
  return true
end

function M:install()
  local m = self.memory
  if m.readU16(self.imageBase) ~= 0x5A4D or not sameBytes(m, self.signature.address, self.signature.bytes) then
    return false, "unsupported game version"
  end
  if not sameBytes(m, self.at.applyHook, self.at.applyOriginal) then
    return false, "camera hook already used by another mod"
  end
  if m.assemble(STUB, SYMBOLS) == 0 then return false, "could not assemble the camera code" end
  self.symbols = {}
  for _, name in ipairs(SYMBOLS) do
    local address = m.getSymbol(name)
    if address == 0 then self.symbols = nil; return false, "missing symbol " .. name end
    self.symbols[name] = address
  end
  return self:attach()
end

function M:attach()
  local m = self.memory
  if m.assemble("jmp %dbc_hook%\nnop 0x02", self.at.applyHook) == 0 then
    return false, "could not patch the camera hook"
  end
  -- Optional: without it, talks are filmed with whatever lens the picture is drawn with.
  self.canZoom = sameBytes(m, self.at.zoomHook, self.at.zoomOriginal)
    and m.assemble("jmp %dbc_zoom_hook%\nnop 0x03", self.at.zoomHook) ~= 0
  return true
end

-- The field of view of the last picture, or nil when it is not known.
function M:drawnFov()
  local fov = self.memory.readFloat(self.at.drawnFov)
  return fov > LEAST_FOV and fov < MOST_FOV and fov or nil
end

-- Draws the gameplay camera with this field of view, or with the usual one for nil. Returns whether it can.
function M:zoom(fov)
  if not self.canZoom then return false end
  self.memory.writeFloat(self.symbols.dbc_zoom, fov and vec.clamp(fov, LEAST_FOV, MOST_FOV) or 0)
  return true
end

-- Free Camera drives the same gameplay camera, so stand aside while it is switched on.
function M:isFreeCameraOn()
  return not sameBytes(self.memory, self.at.selectSite, self.at.selectOriginal)
end

function M:isGameplayCamera()
  return self.memory.readU32(self.symbols.dbc_gameplay) == 1
end

local function readVec(m, a) return vec.new(m.readFloat(a), m.readFloat(a + 4), m.readFloat(a + 8)) end

function M:readNative()
  local m, c = self.memory, self.at
  local base = c.gameplay
  local pose = { position = readVec(m, base + c.position), lookAt = readVec(m, base + c.lookAt),
                 fov = m.readFloat(base + c.fov), roll = m.readFloat(base + c.roll) }
  if not vec.isFiniteVec(pose.position) or not vec.isFiniteVec(pose.lookAt)
     or not (pose.fov > 0.01 and pose.fov < math.pi) then
    return nil
  end
  return pose
end

function M:followBase()
  local f = self.follow
  local id = self.memory.readU32(f.workId)
  if id > 4 then return nil end
  return f.works + id * f.workSize + f.camera
end

-- State of the game's follow camera, or nil while the player has no control over it.
function M:readFollow()
  local m, f, base = self.memory, self.follow, self:followBase()
  if not base or m.readU32(base + f.playerControl) ~= 1 then return nil end
  local yaw, tilt = m.readFloat(base + f.yaw), m.readFloat(base + f.tilt)
  if not (yaw >= -0.01 and yaw <= 6.3 and tilt >= 0 and tilt <= 1) then return nil end
  return { yaw = yaw, tilt = tilt, input = math.abs(m.readFloat(base + f.yawInput)) > 0.001
                                         or math.abs(m.readFloat(base + f.tiltInput)) > 0.001 }
end

function M:steer(yaw, tilt)
  local m, f, base = self.memory, self.follow, self:followBase()
  if not base or not vec.isFinite(yaw) or not vec.isFinite(tilt) then return end
  m.writeFloat(base + f.yaw, yaw)
  m.writeFloat(base + f.tilt, tilt)
  m.writeU8(base + f.changed, 0)
end

-- Where a wall stopped the last sweep, or nil when the way was free.
function M:blockedAt()
  if self.memory.readU32(self.symbols.dbc_swept_state) ~= 2 then return nil end
  local reached = readVec(self.memory, self.symbols.dbc_reached)
  return vec.isFiniteVec(reached) and reached or nil
end

-- What the last check of `pose.probe` found: false when none ran, true when the way was free, or where a wall
-- stopped it.
function M:probed()
  local state = self.memory.readU32(self.symbols.dbc_probed_state)
  if state ~= 2 then return state == 1 end
  local reached = readVec(self.memory, self.symbols.dbc_probed)
  return vec.isFiniteVec(reached) and reached
end

-- pose = { position, lookAt, fov, pivot, wanted, probe = position or nil }: the sweeps run from `pivot` to
-- `wanted` and to `probe`.
-- Writes to the buffer the game is not reading, then publishes it with a single store.
function M:show(pose)
  if not vec.isFiniteVec(pose.position) or not vec.isFiniteVec(pose.lookAt) or not vec.isFinite(pose.fov) then
    self:release()
    return
  end
  local m = self.memory
  self.buffer = 1 - self.buffer
  local a = self.symbols.dbc_poses + self.buffer * 0x80
  for i, v in ipairs({ pose.position.x, pose.position.y, pose.position.z,
                       pose.lookAt.x, pose.lookAt.y, pose.lookAt.z, pose.fov }) do
    m.writeFloat(a + (i - 1) * 4, v)
  end
  local probe = pose.probe or pose.wanted
  for i, v in ipairs({ pose.pivot.x, pose.pivot.y, pose.pivot.z, 1, pose.wanted.x, pose.wanted.y, pose.wanted.z, 1,
                       probe.x, probe.y, probe.z, 1 }) do
    m.writeFloat(a + 0x20 + (i - 1) * 4, v)
  end
  m.writeU32(self.symbols.dbc_active, self.buffer + 1)
end

-- Metres in front of the shown camera that are sharp, or nil to leave it to the game.
function M:focusAt(distance)
  if self.symbols then self.memory.writeFloat(self.symbols.dbc_focus, distance or 0) end
end

function M:release()
  if not self.symbols then return end
  self.memory.writeU32(self.symbols.dbc_active, 0)
  self.memory.writeU32(self.symbols.dbc_swept_state, 0)
  self.memory.writeU32(self.symbols.dbc_probed_state, 0)
end

return M
