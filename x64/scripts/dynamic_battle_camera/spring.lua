-- Moves a number to a goal, speeding up and slowing down instead of starting at full speed.
local SPRING = 1.25  -- makes a move with a soft start take as long as one without

-- Returns the number and its speed after `dt`. `seconds` is the time constant.
return function(value, speed, goal, dt, seconds)
  local w, off = 2 / (SPRING * seconds), value - goal
  local pull, fade = speed + w * off, math.exp(-w * dt)
  return goal + (off + pull * dt) * fade, (speed - w * pull * dt) * fade
end
