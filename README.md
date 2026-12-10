# Enhanced First Person Mode (FPEnhanced) for Planet Coaster 2

Walk your park in first person without getting thrown out. Right-click no longer exits, Esc leaves the camera where you are standing, movement is faster with better jumping, and you can open and close animated doors.

Made for story-driven and walkthrough parks.

## Features

- **Stay in first person.** Right-click no longer exits. Double right-click is a safety exit.
- **Leave where you stand.** Press Esc and the overview camera stays at your spot instead of snapping back.
- **Better movement.** Faster walking and running, higher jumps, and you can jump across gaps and off paths and stairs.
- **Doors.** Look at an animated door and click to open or close it. Doors set to "On trigger only" show as Locked, so a sequencer can open them for scripted moments.
- **Works with the game's own interactions.** Event sequencers and ride boarding work as normal.
- **End-of-day report fix.** You can still close the park report while in first person.

## Requirements

Install these first:

- [ACSE](https://www.nexusmods.com/planetcoaster2/mods/1) (Lua loader)
- [ForgeUtils](https://www.nexusmods.com/planetcoaster2/mods/18) (helper library)

They are not included here. Get them from their own pages.

## Install

1. Download `FPEnhanced-v1.0.zip` from the [Releases](../../releases) page.
2. In Steam, right-click Planet Coaster 2 > Manage > Browse local files.
3. Open `Win64\ovldata`.
4. Copy the `FPEnhanced` folder from the zip into `ovldata`. You should end up with:
   ```
   ...\Planet Coaster 2\Win64\ovldata\FPEnhanced\Main.ovl
   ...\Planet Coaster 2\Win64\ovldata\FPEnhanced\Manifest.xml
   ```
5. Start the game. The version text on the start screen should show `ACSE` and `FPEnhanced 1.0`.

**Update:** replace the `FPEnhanced` folder with the new one.
**Uninstall:** delete the `FPEnhanced` folder. No game files are changed and your parks are not affected.

## Controls (in first person)

| Action | Input |
|---|---|
| Move, walk/run toggle, jump | The game's normal first person keys |
| Leave first person where you stand | Esc |
| Safety exit | Double right-click |
| Open/close a door | Look at it and click |
| Gamepad | B no longer exits; use the Start menu |

## Known limits

- Only paths and terrain are solid. Walls, scenery and buildings are not, same as the base game.
- Walking stops at path edges. Jump to step off or cross a gap.
- No climbing or ladders yet.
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
```

The scripts are packed into `Main.ovl` with [cobra-tools](https://github.com/OpenNaja/cobra-tools) (`ovl_tool_cmd.py new`, using the `lua_flatten` config from ForgeUtils). This repository contains only this mod's own code. No game files or game scripts are included.

## License

[MIT](LICENSE). Planet Coaster 2 is a trademark of Frontier Developments. This is an unofficial fan mod, not affiliated with or endorsed by Frontier.
