-- Absolute addresses for the Steam 1.0.4.0 executable (fixed image base 0x120000).
return {
  imageBase = 0x120000,

  camera = {
    applyHook = 0x00259926,       -- the finished camera is about to be handed to the renderer
    applyOriginal = { 0x48, 0x8B, 0x0D, 0xC3, 0xD9, 0xE3, 0x01 },
    selectSite = 0x00259884,      -- patched by Free Camera while it is switched on
    selectOriginal = { 0xF3, 0x0F, 0x10, 0x0D, 0x10, 0x24, 0xA9, 0x01 },
    gameplay = 0x02097540,        -- slot 2 of the camera array, past its 0x20-byte header
    fov = 0x08,
    position = 0x90,
    lookAt = 0xA0,
    roll = 0xC4,
    zoomHook = 0x00382374,        -- the field of view for this frame's picture is in xmm0
    zoomOriginal = { 0xF3, 0x0F, 0x58, 0x05, 0x20, 0xBC, 0x76, 0x02 },
    drawnFov = 0x02AED568,        -- the one it was drawn with, radians
  },

  -- The game's follow camera. Yaw is the direction from the leader to the camera (atan2(x, z), 0 to 2pi);
  -- tilt runs from 0, low and close, to 1, high and far.
  follow = {
    workId = 0x02097614,          -- control block used by camera slot 2
    works = 0x02097D20,
    workSize = 0x860,
    camera = 0x2C0,
    changed = 0x40,               -- cleared by the game's own code after every change below
    yaw = 0x70,
    tilt = 0x7C,
    yawInput = 0xF8,              -- speed from the player's stick or mouse
    tiltInput = 0xFC,
    playerControl = 0x374,        -- 1 while the player may turn the camera
  },

  -- Depth of field of the game's post-processing.
  lens = {
    pointer = 0x01F7F5F0,         -- object that holds the values below
    on = 0x110,
    fNumber = 0x118,              -- used when the distance is set the way the camera hook does it
    scriptedUnit = 0x02AEDFA0,    -- u16, 0xFFFF unless a script keeps the focus on someone
    options = 0x01F82D20,         -- graphics settings
    enabled = 0x30,               -- "Depth of Field" in there
  },

  -- Where the game has decided that the camera is not almost inside a character.
  veil = {
    hook = 0x0042EC90,
    original = { 0x41, 0xB9, 0x03, 0x00, 0x00, 0x00 },
  },

  -- Unpatched code bytes that identify the build, away from the camera hook.
  signature = { address = 0x00229D20, bytes = { 0x0F, 0xB6, 0x0D, 0xAA, 0xAD, 0xE3, 0x01 } },

  state = {
    autoPause = 0x01FD4940,
    manualPause = 0x0209AD28,
    gameState = 0x02064AD3,       -- 2 while in the field
    mapLoadState = 0x02ADD0D8,    -- 1 once the map is ready
    weaponFlags = 0x022C1F48,     -- 0x04: weapons needed now, 0x01: needed or sheathing countdown
  },

  save = {
    pointer = 0x02EBF190,
    party = 0x021B290C,
    marker = 0x05071901,
    slots = 0x5A5A,
    slotCount = 4,
    leader = 0x5AA4,
    records = 0x08,
    recordSize = 0x1C8,
    maxMember = 0x27,
  },

  actors = {
    poolPointer = 0x0208E688,
    count = 0x0208E6A0,
    stride = 0xF50,
    maxCount = 1024,
    flags = 0x00,                 -- 0x10 while the actor takes part in battle
    unit = 0x10,
    record = 0x698,
    targetHandle = 0x710,
    action = 0x714,
    progress = 0x700,             -- 0x02 once the action has gone off; cleared when the next one starts
    actionSource = 0x708,         -- where the action came from; meaning not confirmed yet
    recordMaxHp = 0x24,
    recordHp = 0x48,
    recordMp = 0x4C,
    recordWeapon = 0x50,          -- u16, number of the weapon in hand
    castState = { 0x700, 0xB88, 0xB8C, 0xBC4 },  -- logged during a cast, to learn when its charge ends
    recordSide = 0x05,            -- 1 for an enemy
  },

  -- The battle pack's action list. The descriptor holds the count, the row size and the offset of the
  -- rows; the game adds that to a base in 32 bits. It never sets that base, so it is 0 and the offset an address.
  actions = {
    descriptor = 0x02EBF138,
    packBase = 0x01F83530,
    count = 0x04, stride = 0x08, rows = 0x0C,
    rowSize = 0x3C,
    area = 0x06, cost = 0x0A,
    lastSpell = 0x50,             -- magicks come first; only they cost MP
    attack = 0x96,                -- the plain attack
    last = 0xB5,                  -- items and technicks follow the magicks up to here; Quickenings come after
  },

  -- The battle pack's equipment, in a list like the one above.
  weapons = {
    descriptor = 0x02EBF0F8,
    count = 0x04, stride = 0x08, rows = 0x0C,
    rowSize = 0x34,
    first = 0x1000,               -- number of the first row
    category = 0x09, lastCategory = 17,  -- shields, armour and ammunition come after the weapons
    reach = 0x18,                 -- tenths of a metre
    distance = 0x25, ranged = 2,  -- how its user stands to the target; 2 for bows, crossbows, guns and hand-bombs
  },

  handles = { manager = 0x02098E10, stride = 0x288, gate = 0x02089340 },

  -- Map unit an actor belongs to. Only kinds 1 and 3 carry a position.
  unit = { kind = 0x03, actor = 0x30, generation = 0x16, position = 0xB8, modelIndex = 0xC0,
           facing = { [1] = 0x38, [3] = 0xA8 } },  -- in the position's block, by kind; radians

  -- A talk with a character, or using something on the map: both run as a script on that unit.
  talk = {
    running = 0x02099DE5,         -- u8, 1 meanwhile
    target = 0x0209A2C0,          -- handle of whom the player would talk to now
    unitFlags = 0x0B, speaking = 0x08,  -- on the unit whose script runs
    classes = 5, mostUnits = 1024,
  },

  -- The model a unit is drawn with. Its size is what the game's own 0x3E4DD0(model, axis) returns.
  models = {
    listPointer = 0x022C6F28,
    stride = 0x740,
    maxCount = 0x1000,
    flags = 0x284,                -- 0 while the slot is free
    data = 0x400,                 -- the model file's description of the body
    shape = 0x02,                 -- in there, u16: where its measurements start
    size = 0x114,                 -- in those: width, height and depth, then scaled by the three below
    baseScale = 0x160,            -- per axis
    axisScale = 0x260,            -- per axis
    scale = 0x26C,
    skeleton = 0x04, eyes = 0x4C, -- in the description, u16: where the skeleton starts; in there: the eyes above the feet
    points = 0x0C, noBone = 0xFFFF,  -- in the description, u16: where the named points start. The first is the face: u16 bone, float3 at +4
    -- The moving skeleton, found the way the game's own 0x3E57D0 and 0x3710E0 do. Short addresses count from packBase.
    group = 0x10, groupList = 0xD98, number = 0x18,
    entries = 0x38, blocks = 0x10, blockAddress = 0x10, stride2 = 0x48, shift = 0x4C, mask = 0x50,
    bones = 0x84, boneCount = 0x88, boneSize = 0x290, boneMatrix = 0x80, mostBones = 512,
  },
}
