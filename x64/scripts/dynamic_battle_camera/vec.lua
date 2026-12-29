local M = {}

function M.new(x, y, z) return { x = x, y = y, z = z } end
function M.add(a, b) return M.new(a.x + b.x, a.y + b.y, a.z + b.z) end
function M.sub(a, b) return M.new(a.x - b.x, a.y - b.y, a.z - b.z) end
function M.scale(a, s) return M.new(a.x * s, a.y * s, a.z * s) end
function M.length(a) return math.sqrt(a.x * a.x + a.y * a.y + a.z * a.z) end
function M.distance(a, b) return M.length(M.sub(a, b)) end
function M.lerp(a, b, t) return M.add(a, M.scale(M.sub(b, a), t)) end

function M.clamp(v, lo, hi) return math.max(lo, math.min(hi, v)) end
function M.mix(a, b, t) return a + (b - a) * t end

function M.isFinite(v)
  return v == v and v > -1e6 and v < 1e6
end

function M.isFiniteVec(a)
  return M.isFinite(a.x) and M.isFinite(a.y) and M.isFinite(a.z)
end

return M
