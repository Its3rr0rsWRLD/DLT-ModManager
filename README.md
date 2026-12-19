# DLT Mod Manager

One-file mod loading for **Drug Lord Tycoon**. Install once; after that every mod is a single `.dll` you drop in
`Drug Lord Tycoon\Mods`. Adds a **MODS** screen to the main and pause menus for mod settings, plus in-game bug reports.
Built on [UE4SS](https://github.com/UE4SS-RE/RE-UE4SS) v4.0.0.

## How it works
- `dwmapi.dll` is the **DLT Loader**: UE4SS's proxy plus a step that runs before UE4SS starts. It reads every `.dll` in
  `<game>\Mods` and unpacks what changed into `ue4ss\Mods`; mods whose DLL was deleted are removed. Folders it didn't
  create (other UE4SS mods) are never touched.
- A DLT mod package is a tiny resource-only DLL with the mod's files appended (`Loader/pack-dltmod.py`). The loader
  only reads it as data, it never loads or runs it. Any other DLL is installed as a UE4SS C++ mod.
- New loader/UE4SS versions ship inside `DLT-ModManager.dll`; the game shows "restart to finish the update".

## For mod makers
Register settings from your Lua mod with `Mods/shared/DLT/settings.lua`; they show up as a tab in MODS
(toggle, slider, dropdown, keybind, text). Package your mod with
`python pack-dltmod.py dltmod_stub.dll YourMod.dll path\to\YourMod=YourMod`.

## Layout
- `Mods/DLT_ModSettings`: the Mod Manager screen (Lua)
- `Mods/shared/DLT`: shared Lua library (UI, settings, bug reports, game-thread scheduler)
- `Loader`: the loader (`dlt_loader.cpp`), the package base (`dltmod_stub.c`), the packer, and the patch to UE4SS's
  proxy generator that calls the loader (`ue4ss-proxy.patch`)
