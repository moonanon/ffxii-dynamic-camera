-- How large the leader is. An Esper is up to five times as tall as a person, and the shots are made for a person.
-- Never touches game memory.
local M = {}

local PERSON = 2                 -- metres: most models of the party, the tallest is 2.2; those of the Espers are 3.5 to 10
local MOST = 3.5                 -- the largest ones may leave the picture
local LARGE = 1.3                -- from this size on somebody is an Esper and no person

-- 1 for a person of the usual height or a shorter one, else how many times as tall. The camera never comes closer for it.
function M.of(leader) return math.min(math.max((leader.height or 0) / PERSON, 1), MOST) end

function M.isLarge(size) return size >= LARGE end

return M
