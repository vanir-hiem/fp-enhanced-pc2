# Enhanced First Person Mode (FPEnhanced) for Planet Coaster 2

Walk your park like a real place: solid walls and scenery, no falling between floors, head bob, footsteps that match the ground, ladders you can climb, benches and tables you can sit at, and right-click no longer throws you out.

Made for story-driven and walkthrough parks. Also on [Nexus Mods](https://www.nexusmods.com/planetcoaster2/mods/89).

## Features

New in 2.0:

- **Solid walls and scenery.** Buildings, walls and props block you. Open doors let you through; closed and locked doors don't.
- **No falling between floors.** Walking off an edge inside a building won't drop you to the floor below. Jumping still works.
- **Head bob and footsteps.** Sounds change with the ground and speed up when you run. A thud and a camera dip when you land.
- **Running.** Slightly wider view, and breathing when you stop after a long run.
- **Ladders and seats.** Look at a ladder, bench, seat or table and click.
- **Park entrance start.** After loading a park, your first trip into first person starts at the entrance.
- **In-game settings.** Head bob, footsteps, solid walls and more.

From 1.0:

- **Stay in first person.** Right-click no longer exits. Double right-click is a safety exit.
- **Leave where you stand.** Press Esc and the overview camera stays at your spot instead of snapping back.
- **Better movement.** Faster walking and running, higher jumps, and you can jump across gaps and off paths and stairs.
- **Doors.** Look at an animated door and click to open or close it. Doors set to "On trigger only" show as Locked, so a sequencer can open them for scripted moments.
- **Works with the game's own interactions.** Event sequencers, ride boarding and the end-of-day report work as normal.

## Requirements

Install these first:

- [ACSE](https://www.nexusmods.com/planetcoaster2/mods/1) (Lua loader)
- [ForgeUtils](https://www.nexusmods.com/planetcoaster2/mods/18) (helper library)

They are not included here. Get them from their own pages.

## Install

1. Download the 2.0 zip from the [Releases](../../releases) page.
2. In Steam, right-click Planet Coaster 2 > Manage > Browse local files.
3. Open `Win64\ovldata`.
4. Copy the `FPEnhanced` folder from the zip into `ovldata`. You should end up with:
   ```
   ...\Planet Coaster 2\Win64\ovldata\FPEnhanced\Main.ovl
   ...\Planet Coaster 2\Win64\ovldata\FPEnhanced\Manifest.xml
   ```
5. Copy the files in the zip's `FPEnhanced Sounds` folder into `Documents\Frontier Developments\Planet Coaster 2\UserAudio`. Without them, footsteps are silent.
6. Start the game. The version text on the start screen should show `ACSE` and `FPEnhanced 2.0`.

**Update:** replace the `FPEnhanced` folder with the new one. Coming from 1.0, also do step 5.
**Uninstall:** delete the `FPEnhanced` folder, and the `FPE ...` files from `UserAudio` if you like. No game files are changed and your parks are not affected.

## Controls (in first person)

| Action | Input |
|---|---|
| Move, walk/run toggle, crouch, jump | The game's normal first person keys |
| Leave first person where you stand | Esc |
| Safety exit | Double right-click |
| Use a door, ladder, bench or table | Look at it and click |
| Stand up | Move, jump or right-click |
| Settings | Double-tap Crouch for the next setting, double-tap Walk/Run to change it |
| Gamepad | B no longer exits; use the Start menu |

## Known limits

- Some scenery pieces have rough or missing collision shapes.
- Footsteps are picked by kind of ground (path, scenery, terrain, water), not exact material yet.
- Settings reset when you quit the game.
- Tested on game version 1.13.2 with ACSE 0.729. A game update may break it until the mod is updated.

## Source layout

```
src/FPEnhanced/
  Manifest.xml                          ACSE content pack manifest
  Main/database/fpenhancedluadatabase.lua   registers the mod with ACSE
  Main/managers/fpenhancedmanager.lua       re-applies hooks on each park load
  Main/fpenhanced/visitorcamerahooks.lua    right-click/Esc handling, exit position
  Main/fpenhanced/movement.lua              walking, jumping, falling tweaks
  Main/fpenhanced/doors.lua                 door and gate interaction
  Main/fpenhanced/collision.lua             solid walls, scenery and floors
  Main/fpenhanced/footsteps.lua             footstep, landing and breathing sounds
  Main/fpenhanced/props.lua                 ladders, benches and tables
  Main/fpenhanced/actions.lua               scripted moves: sitting down, climbing
  Main/fpenhanced/settings.lua              in-game settings line
```

The scripts are packed into `Main.ovl` with [cobra-tools](https://github.com/OpenNaja/cobra-tools) (`ovl_tool_cmd.py new`, using the `lua_flatten` config from ForgeUtils). This repository contains only this mod's own code. No game files or game scripts are included.

## Credits

Footstep sounds edited from Pixabay recordings by freesound_community, Dragon Studio and lordsonny, under the [Pixabay Content License](https://pixabay.com/service/license-summary/). They come with the release zip only and are not covered by this repository's license.

## License

[MIT](LICENSE). Planet Coaster 2 is a trademark of Frontier Developments. This is an unofficial fan mod, not affiliated with or endorsed by Frontier.
