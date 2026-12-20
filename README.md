# DLT Mod Manager

One-file mod loading for **Drug Lord Tycoon**. Install once; after that every mod is a single `.dltmod` file you drop
in `Drug Lord Tycoon\Mods`. Adds a **MODS** screen to the main and pause menus for mod settings, in-game bug reports
and update notices. Built on [UE4SS](https://github.com/UE4SS-RE/RE-UE4SS) v4.0.0.

## How it works
- `dwmapi.dll` is the **DLT Loader**: UE4SS's proxy plus a step that runs before UE4SS starts. It reads every `.dltmod`
  in `<game>\Mods` and unpacks what changed into `ue4ss\Mods`; mods whose file was deleted are removed. Folders it
  didn't create (other UE4SS mods) are never touched.
- A `.dltmod` is a plain data archive of the mod's files (`Loader/pack-dltmod.py`); the loader only reads it, nothing in
  it is run. Old 1.0.0 `.dll` packages still load and are removed once their `.dltmod` is there. Any other DLL in
  `Mods` is installed as a UE4SS C++ mod.
- New loader/UE4SS versions ship inside `DLT-ModManager.dltmod`; the game shows "restart to finish the update".
- Update notices: release builds check the latest GitHub release; test builds (`x.y.z-test.N`) also check pre-releases.

## For mod makers
Register settings from your Lua mod with `Mods/shared/DLT/settings.lua`; they show up as a tab in MODS
(toggle, slider, dropdown, keybind, text). Package your mod with
`python pack-dltmod.py - YourMod.dltmod path\to\YourMod=YourMod`.

## Layout
- `Mods/DLT_ModSettings`: the Mod Manager screen (Lua)
- `Mods/shared/DLT`: shared Lua library (UI, settings, bug reports, game-thread scheduler)
- `Loader`: the loader (`dlt_loader.cpp`), the package base (`dltmod_stub.c`), the packer, and the patch to UE4SS's
  proxy generator that calls the loader (`ue4ss-proxy.patch`)
