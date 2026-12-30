# FFXII: The Zodiac Age - Immersive Camera Mod

This is a work-in-progress camera mod for FINAL FANTASY XII THE ZODIAC AGE (PC). It changes both the overworld camera and
the battle camera to be more reminiscent of Final Fantasy XIII and later games: when you talk to NPCs, outside battle and
during battle.

This started off as only a more dynamic battle camera, but has expanded to make the camera in the game feel more immersive
and dynamic in general:

- **Talking to NPCs:** the camera moves in behind your party leader's shoulder and shows who you're talking to.
- **Exploration:** the camera follows your party leader over the shoulder.
- **In battle:** it moves between shots of your leader and the enemy. The way the camera moves in FFXIII's battles was
  studied, and its flow was recreated in FFXII as closely as was practical.

| | |
|---|---|
| [![Vaan blocking an attack in a field fight, filmed from the side](docs/preview-2.jpg)](https://youtu.be/na3qUeu4zJo)<br>*[Watch on YouTube: overworld and battle camera, with the Battle Music mod](https://youtu.be/na3qUeu4zJo)* | [![Fran fighting Tiamat in Cinematic View](docs/preview.jpg)](https://youtu.be/uMEXjxIngzY)<br>*[Watch on YouTube: the first battle camera video](https://youtu.be/uMEXjxIngzY)* |

It's still a work in progress.

## In battle

FFXII isn't FFXIII. Fights happen out on the open map and can be over in seconds. A camera that never sits still would get
annoying, so the longer a battle goes on, the more it shifts into a battle scene:

- **Start of a fight:** the camera moves slowly to the side, with your party leader on one half of the screen and the enemy on
  the other. It holds that shot for up to 9 seconds, so many small fights only need the one.
- **As it goes on:** it starts switching between the side shot, a close shot behind the leader, and a wide shot with
  nearby allies.
- **After 10 seconds:** the camera begins to pull back when your leader uses something that hits several targets, like
  Cura, Fira or a mote, so you can see everyone it hits. There's a cooldown attached so that it won't do this every
  time. If only one target is in range, or your leader uses something on a single target, the camera only moves when that
  target is out of frame.
- **After 10 seconds:** the camera moves in and lower while your leader casts a spell, then back out as it goes off. It
  starts out subtle and gets stronger as the fight goes on, and won't do it again for 20 seconds.
- **After 30 seconds:** some of the close shots are filmed from behind the enemy instead, with your leader facing the camera.
- **After 10 seconds:** the background slowly starts to blur, up to full strength at 45 seconds. Your leader and the enemy
  stay sharp. This needs Depth of Field switched on in the game's graphics settings.
- **Among many enemies:** it turns as little as it can and skips the close shot, so it doesn't swing round every time your
  leader picks another target.
- **When your target is beaten:** if there are more enemies left, it swings quickly round to the next one.
- **When the party is in trouble:** it pushes in when your leader takes a huge hit, shows allies who are low on HP or have
  just fallen, and pushes in on your leader's face when they're low on HP.
- **When a boss is almost beaten:** shots get shorter, lower and closer.
- **After a short fight:** it goes back behind your leader so you can carry on walking.

Large enemies get more from the start: the camera sweeps down as the fight begins, then steps back and looks up to fit
them in. It also pushes in briefly when an enemy takes a big hit.

You can turn the camera yourself at any time. You have two views, Cinematic and Tactical, that you can toggle between
with F8.

On slopes, the camera goes up or down with the ground, in and outside battle.

## Outside battle

In Cinematic View you get an over-the-shoulder camera, and in Tactical View the normal game camera. The
over-the-shoulder camera moves in close when your leader stands still for a moment and pulls back when they run. It turns behind
your leader when they run sideways or towards it, waits 3 seconds after you turn it yourself, and changes shoulder
when a wall is in the way. It also rises a little to see over party members who run in front of it. Party members who
cover your leader turn see-through, in battle too. Enemies do as well, except a very large one you are fighting.

When you talk to someone, the camera moves in behind your leader's shoulder and shows who you're talking to. If there's
a wall behind your leader, you get a close-up instead. Chocobos and other large creatures are shown whole. Scenes where the game moves the camera itself are left alone. Set
`talk` to `false` to turn this off.

| | |
|---|---|
| ![The camera moves in over Vaan's shoulder as he talks to a refugee](docs/shots/talk-refugee.webp)<br>Talking to someone | ![The camera moves in over Vaan's shoulder as he talks to a moogle](docs/shots/talk-moogle.webp)<br>Talking to a moogle |
| ![The camera films a beach fight from the side as Penelo and the party run in](docs/shots/beach.webp)<br>Walking into a fight | ![The camera moves to the side as Penelo runs up to an enemy by a palm tree and hits it](docs/shots/side.webp)<br>Moving to the side as Penelo attacks |
| ![The camera swings round behind Ashe as she fires at a skeleton](docs/shots/ashe-shot.webp)<br>Ashe taking a shot | ![The camera pulls back from Fran to show Larsa being healed](docs/shots/curaga.webp)<br>Pulling back to focus on Larsa as Fran heals him with Curaga |
| ![The camera moves in as Penelo casts Cura, then pulls back to show it heal the whole party](docs/shots/cura.webp)<br>Moving in as Penelo casts Cura, then back to show everyone it heals | ![The camera swings to a low side shot and closes in as Fran and Belias trade the last blows](docs/shots/finish.webp)<br>Finishing off a boss |
| ![The leader changes to Vaan and the camera swings round to him](docs/shots/leader-vaan.webp)<br>Switching leader to Vaan | ![The camera swings from one side of the fight to the other](docs/shots/swing.webp)<br>Swinging from one side to the other |
| ![The camera low behind Fran, facing Tiamat](docs/shots/close.webp)<br>Close shot | ![A fight with several enemies seen from high up](docs/shots/tactical.webp)<br>Tactical View |

## Companion mods

These are separate mods that go well with this one. None of them needs the others.

- [Battle Music](https://github.com/moonanon/ffxii-tza-battle-music): takes cues from FFXVI, where battle music fades in and
  out. It fades the field song out when a normal fight starts, plays "Flash of Steel", and fades the field song back in
  after the fight.
- [Battle Spacing](https://github.com/moonanon/ffxii-tza-battle-spacing): stops your party members and enemies from awkwardly clumping up.
- [Battle Queue](https://github.com/moonanon/ffxii-tza-battle-queue): lets you queue up commands for each party member in battle.
- [Hybrid Job Titles](https://github.com/moonanon/ffxii-tza-job-combination-titles): shows one title for a character's two jobs.

## What it doesn't do

There's a methodology behind the shots, but there's no intelligent script, so the camera doesn't react to big enemy attacks,
like a scripted zoom in on a boss as it uses a big move. While this is possible, the mod would need to know which moves
count as "big" for every enemy in the game, and putting that list together is a huge job.

## Recommended Game Settings

For best results, set these in the game's Config menu:
- **Battle Mode:** Active
- **Battle Speed:** the slowest setting

To hide the HP bars over characters' heads, use
[The Insurgent's Vision](https://www.nexusmods.com/finalfantasy12/mods/220) by Xeavin and set `noOverheadHpBars = true` in
`x64/scripts/config/TheInsurgentsVisionConfig.lua`. This hides enemy HP bars too.

## Installation

You need the Steam version of the game (1.0.4.0) and:
- [FF12 External File Loader](https://www.nexusmods.com/finalfantasy12/mods/170)
- [FF12 LUA Loader](https://www.nexusmods.com/finalfantasy12/mods/171) 1.9.8 or later

The mod's files are still called `DynamicBattleCamera`, so older settings keep working.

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
- F8 switches between the presets, in and outside battle. Your choice is saved.

## Configuration

Optional. In `x64/scripts/config`, copy `DynamicBattleCamera.example.json` to `DynamicBattleCamera.json`, edit it, and
restart the game.

### Presets

Press F8 in game to switch, or set `preset` to one of these:

| Preset | Shown in game as | Look |
|---|---|---|
| `cinematic` | Cinematic View | Default. Low, close and mostly from the side, like Final Fantasy XIII. Over the shoulder outside battle |
| `tactical` | Tactical View | High and far back, no panning. The normal game camera outside battle |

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
| `focus` | 1.0 | 0 to 2 | How much the background blurs in longer fights. 0 turns it off |
| `punch` | true | true, false | Push in when the enemy takes a big hit |
| `spells` | true | true, false | Move in while the leader casts, pull back for the leader's multi-target actions, and show targets who are out of frame |
| `reactions` | true | true, false | React to party members in trouble, to a boss that is almost beaten and to a beaten target |
| `weaponShots` | true | true, false | Film a leader with a bow, crossbow, gun or hand-bombs mostly from behind, and move in a little on one who fights up close |
| `behind` | true | true, false | Go back behind the leader after a short fight |
| `intro` | true | true, false | Sweep down when a fight with a large enemy starts |
| `explore` | true | true, false | Over-the-shoulder camera outside battle |
| `exploreDistance` | 4.6 | 2 to 5.7 | How close that camera is when your leader stands still, in metres |
| `playerFollow` | true | true, false | Turn that camera behind a leader who runs sideways or towards it, like Player Follow (Movement) in Final Fantasy XVI |
| `talk` | true | true, false | Show whoever you talk to over the leader's shoulder, or close up where there is no room. Off in Tactical View |
| `seeThrough` | true | true, false | Draw party members and enemies see-through while they cover your leader |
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
- The battle camera is off while Free Camera (part of The Insurgent's Vision) is on.

## Development

- `x64/scripts/DynamicBattleCamera.lua`: the entry script.
- `x64/scripts/dynamic_battle_camera/`: `director.lua` picks the shot, `framing.lua` composes it, `rig.lua` moves the
  camera, and `game/` holds everything that touches the game's memory.
- `tools/deploy.sh "<game folder>"` installs a working copy (`--remove` uninstalls); `tools/package.sh <version>` builds the
  release zip.
- Tests: `lua tests/run.lua` (Lua 5.4). `tests/hook_test.sh` runs the camera hook against your own `FFXII_TZA.exe`; it
  needs builds of AsmJit and AsmTK.

## AI disclosure

This mod was made with an AI coding assistant, which wrote most of the code, tests and documentation. I decide what the
mod does: the philosophy of XIII and XVI's camera, how it should be adapted and feel in FFXII, and play-test it in the
game. The images and clips on this page are real gameplay.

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
