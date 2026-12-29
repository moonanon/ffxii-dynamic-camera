-- Runs the mod's frames. The loader drops a callback for good when it raises an error, so an error here is logged
-- and the mod starts afresh; only when errors keep coming does it stop.
local M = {}
M.__index = M

local MOST = 10                -- errors before the mod gives up
local FORGET_SECONDS = 60      -- without an error, after which earlier ones no longer count

function M.new(mod, log)
  return setmetatable({ mod = mod, log = log, errors = 0, quiet = 0 }, M)
end

function M:frame(dt)
  if self.stopped then return end
  local ok, err = pcall(self.mod.frame, self.mod, dt)
  self.quiet = self.quiet + dt
  if self.quiet >= FORGET_SECONDS then self.errors = 0 end
  if ok then self.failing = false; return end
  self.errors, self.quiet = self.errors + 1, 0
  if not self.failing then self.log("error, starting afresh: " .. tostring(err)) end
  self.failing = true
  if not pcall(self.mod.reset, self.mod) then pcall(self.mod.standDown, self.mod) end
  if self.errors >= MOST then
    self.stopped = true
    self.log("stopped after too many errors; the game's own camera is back")
  end
end

return M
