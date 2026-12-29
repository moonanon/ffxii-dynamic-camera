# FFXII: The Zodiac Age - Dynamic Battle Camera

This is a work-in-progress leader-focused dynamic battle camera for FINAL FANTASY XII THE ZODIAC AGE (PC), inspired by Final Fantasy XIII.

[![Fran fighting Tiamat in Cinematic View](docs/preview.jpg)](https://youtu.be/uMEXjxIngzY)

*[Watch the video on YouTube](https://youtu.be/uMEXjxIngzY)*

In battle the camera moves between three shots. Your party leader and the enemy they are fighting are in all of them:
- **Side:** low and from the side, with the leader on one half of the screen and the enemy on the other.
- **Close:** low behind the leader, with the leader off to one side.
- **Wide:** higher and further back, with nearby allies in view.

It also:
- Sweeps down behind the leader when a fight starts.
- Steps back and looks up at large enemies so they fit on screen.
- Pushes in for a moment when the enemy takes a big hit.
- Moves to an open spot when a wall is in the way.
- Follows the leader when they change target.
- Moves slowly closer and further away during a shot.
- Pans slowly to one side if a shot holds for more than 3 seconds.

Outside battle you get the normal game camera.

## Recommended Game Settings

For best results, set these in the game's Config menu:
- **Battle Mode:** Wait
- **Battle Speed:** the slowest setting

To hide the HP bars over characters' heads, use
[The Insurgent's Vision](https://www.nexusmods.com/finalfantasy12/mods/220) by Xeavin and set `noOverheadHpBars = true` in
`x64/scripts/config/TheInsurgentsVisionConfig.lua`. This hides enemy HP bars too.

## Installation

You need the Steam version of the game (1.0.4.0) and:
- [FF12 External File Loader](https://www.nexusmods.com/finalfantasy12/mods/170)
- [FF12 LUA Loader](https://www.nexusmods.com/finalfantasy12/mods/171) 1.9.8 or later

1. Download `DynamicBattleCamera-<version>.zip` from [Releases](../../releases).
2. Extract it into the game folder (the one with `FFXII_TZA.vbf`), so the script lands at
   `x64/scripts/DynamicBattleCamera.lua`. With a mod manager (Vortex, Amethyst), add the zip as a mod instead.
3. Start the game and get into a fight. If your game build differs, the mod changes nothing and logs why in `x64/hook.log`.

Uninstall by deleting `x64/scripts/DynamicBattleCamera.lua`, `x64/scripts/dynamic_battle_camera` and, in
`x64/scripts/config`, everything named `DynamicBattleCamera`.

### Linux/Proton

- Set the game's launch options in Steam to `WINEDLLOVERRIDES="dinput8=n,b" %command%`, or the mod loader won't start.
- **If the game closes a few seconds after pressing Play:** the FF12 External File Loader's `simpleLog.dll` needs the Visual
  C++ 2015–2022 runtime **14.40 or newer**; many Proton prefixes still have 14.29, which crashes (`ff12-trampoline.dll failed
  to initialize` in a `PROTON_LOG=1` log). Install a current runtime into the prefix (`protontricks 595520 vcrun2022`), or copy
  a 14.40+ `msvcp140.dll`, `vcruntime140.dll` and `vcruntime140_1.dll` next to `FFXII_TZA.exe`.

## Controls

- Turning the camera yourself stops the mod from steering for 3 seconds.
- The mod does not steer while you run.
- Changing leader in battle moves the camera to the new one.
- F8 switches between the presets. Your choice is saved.

## Configuration

Optional. In `x64/scripts/config`, copy `DynamicBattleCamera.example.json` to `DynamicBattleCamera.json`, edit it, and
restart the game.

### Presets

Press F8 in game to switch, or set `preset` to one of these:

| Preset | Shown in game as | Look |
|---|---|---|
| `cinematic` | Cinematic View | Default. Low, close and mostly from the side, like Final Fantasy XIII |
| `tactical` | Tactical View | High and far back, no panning |

```json
{
  "preset": "tactical"
}
```

To make your own, copy a file in `x64/scripts/config/DynamicBattleCamera`, rename it, and use the new name as the `preset`.

### Settings

Add any of these next to `preset`. They apply to every preset.

| Setting | Default | Range | What it does |
|---|---|---|---|
| `floor` | 0.24 | 0 to 1 | Height of the side and close shots |
| `ceiling` | 0.46 | 0 to 1 | Height of the wide shot |
| `side` | 60 | 0 to 85 | How far round the side shot goes, in degrees. 0 keeps the camera behind the leader |
| `dolly` | 0.9 | 0 to 2 | How far the camera slowly moves closer and further away, in metres. 0 turns it off |
| `lens` | 46 | 20 to 120 | Widest field of view in battle, in degrees. Lower looks more zoomed in |
| `sway` | 14 | 0 to 30 | How far the camera pans to each side, in degrees. 0 turns it off |
| `intensity` | 1.0 | 0 to 1.5 | How strong the zoom and camera angles are |
| `shotSeconds` | 18.0 | 3 to 60 | Longest time on the main shot. The others last about a third of it |
| `punch` | true | true, false | Push in when the enemy takes a big hit |
| `intro` | true | true, false | Sweep down behind the leader when a fight starts |
| `presetKey` | "F8" | key name | Key that switches preset. "" turns it off |
| `probe` | false | true, false | For debugging: logs battles without moving the camera |

For `floor` and `ceiling`, 0 is low and close, 1 is high and far away.

### The camera is too close to the ground

Raise `floor`:

```json
{
  "preset": "cinematic",
  "floor": 0.35
}
```

Raise `ceiling` for a higher wide shot.

## Known Issues

- Some shots will look awkward when there isn't enough room, for example when the leader's back is against a wall and the
  camera tries to get behind them.
- Camera behavior differs depending on enemy size, but the game doesn't consistently tag large enemies as such and you may
  run into odd cases.
- The battle camera is off while Free Camera (part of The Insurgent's Vision) is on.

## Development

- `x64/scripts/DynamicBattleCamera.lua`: the entry script.
- `x64/scripts/dynamic_battle_camera/`: `director.lua` picks the shot, `framing.lua` composes it, `rig.lua` moves the
  camera, and `game/` holds everything that touches the game's memory.
- `tools/deploy.sh "<game folder>"` installs a working copy (`--remove` uninstalls); `tools/package.sh <version>` builds the
  release zip.
- Tests: `lua tests/run.lua` (Lua 5.4). `tests/hook_test.sh` runs the camera hook against your own `FFXII_TZA.exe`; it
  needs builds of AsmJit and AsmTK.

## Credits

- **ffgriever** for the FF12 External File Loader and FF12 LUA Loader.
- **Xeavin** for the LUA Loader documentation, and for
  [Free Camera](https://www.nexusmods.com/finalfantasy12/mods/514) and
  [The Insurgent's Vision](https://www.nexusmods.com/finalfantasy12/mods/220), used as
  references for how the game's camera works. No code or files from those mods are included.
- **Cybranfox** for [ffxii-thor-companion](https://github.com/Cybranfox/ffxii-thor-companion) and **Drahsid** for
  [XII Hook](https://github.com/Drahsid/FFXIITZA-FPS-Unlocker), whose published research helped locate party and camera data.

An unofficial fan project, not affiliated with or endorsed by Square Enix. FINAL FANTASY is a trademark of Square Enix.
You need your own copy of the game; no game files are included.
