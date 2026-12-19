# DLT Mod Menu

Adds a **MODS** button to Drug Lord Tycoon's main menu and pause menu: a settings screen for DLT mods, styled like the game's own Settings, plus **Report a bug**.
Built on [UE4SS](https://github.com/UE4SS-RE/RE-UE4SS) v4.0.0. Required by [DLT Multiplayer](https://github.com/Its3rr0rsWRLD/DLT-Multiplayer), which installs it automatically if it's missing.

## Install
Download the zip from [Releases](../../releases) and follow README.txt inside.

## For mod makers
Register settings from your own Lua mod with the shared library in `Mods/shared/DLT` (`settings.lua`); they show up as a tab in MODS.
Option types: toggle, slider, dropdown, keybind, text.

## Layout
- `Mods/DLT_ModSettings`: the Mod Menu
- `Mods/shared/DLT`: shared Lua library (UI, settings, bug reports)
- Bug reports are sent by DLTHelper (C++), whose source is in the DLT-Multiplayer repo.
