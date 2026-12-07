# Palworld UE4SS Helper

One Windows tool to keep UE4SS and your Workshop mods working in Palworld, on the Steam client and on a Windows dedicated server.

- Checks the UE4SS setup and fixes what it can (UE4SS not ticked in the Mod Manager, leftover `dwmapi.dll` / `xinput1_3.dll` from a manual install, Workshop resync damage).
- **Checks your mods**: lists the ones that are probably broken with the current game version and the ones that interfere with each other.
- Diagnoses crashes from UE4SS, Palworld, Unreal and Windows records, including minidumps.
- Configures server mods (`PalModSettings.ini`, `bAllowClientMod`) without breaking the file encoding.
- Optional, advanced: installs a pinned Experimental UE4SS build and goes back to the Workshop one whenever you want.

## Download

Get `Palworld-UE4SS-Helper.cmd` from the [latest release](https://github.com/ZdradaKali/Palworld-UE4SS-Workshop-Helper/releases/latest) and double-click it. No administrator rights needed.

The CMD file contains its whole PowerShell source as readable text. Copies from anywhere else are unverified.

## Recommended setup: Workshop UE4SS

The [UE4SS Workshop item](https://steamcommunity.com/sharedfiles/filedetails/?id=3625223587) (UE4SS Stable 4.0.0 for Palworld) works again, so it is the default.

1. Subscribe to it.
2. In Palworld: Options > Mod Management, turn Enable Mod on, tick UE4SS, save and restart.
3. Run the helper and choose **1. Check and fix UE4SS setup**.

If you installed UE4SS by hand before, the helper finds `dwmapi.dll` / `xinput1_3.dll` in `Pal\Binaries\Win64` and moves them to a backup: they load a second UE4SS and crash the game.

## Check my mods

Option **4** looks for suspect mods. It never claims a mod is broken for sure: each finding has a reason and a confidence level (High, Medium, Low).

**Probably broken or incompatible**
- a dependency is missing or turned off;
- the mod declares a newer game version than yours (`MinRevision`);
- errors in the last session name the mod, for example a game function it hooks no longer exists (typical after a Palworld update), a Lua error, a C++ mod DLL that fails to load, or PalSchema rejecting its data;
- a minidump shows the crash inside the mod's DLL or the DLL on the crashing stack;
- not updated since the last game update (Low: only a hint).

**Mods that interfere with each other**
- two pak mods replace the same game files (the helper reads the pak index, nothing is unpacked);
- two Lua mods register the same hotkey;
- two PalSchema mods change the same value;
- several Workshop items use the same package name;
- two Lua mods hook the same game function (Low: usually fine).

**Setup problems**: active but never deployed, debug-mode packages, client-only mods enabled on a server.

Encrypted paks and IoStore-only (`.utoc`) content cannot be inspected; the report says how many were skipped.

## Crashes

- **5. Diagnose the last crash or session** reads what is already on disk.
- **6. Launch and monitor** starts Palworld (through Steam) or PalServer, waits until it closes or crashes, and reports only that session. Best for a crash you can reproduce.

Both can save a text report to share, in `_UE4SS-Helper\Diagnostics` inside the game or server folder.

## Dedicated server

Run the helper from the server folder, or pick "A Palworld dedicated server" at the start.

1. Copy the Workshop item folders (UE4SS included) into `<server>\Mods\Workshop`.
2. **2. Configure server mods** adds them to `ActiveModList`, sets `bGlobalEnableMod=true` and can set `bAllowClientMod=True`. Accented or emoji server names are kept intact.
3. Start the server once so it deploys the packages.

Only packages with a server install rule (`IsServer`) are installed by the server.

## Experimental UE4SS (advanced)

Use it only when a mod needs it. Two builds are accepted, each pinned by SHA-256, so a changed upstream file is refused:

| Build | Release | Asset |
| --- | --- | --- |
| Palworld-specific (Okaetsu) | `experimental-palworld` | `UE4SS-Palworld.zip` |
| Official (UE4SS-RE) | `experimental-latest` | `UE4SS_v3.0.1-1018-g662df915.zip` |

How it works: the runtime goes to `Pal\Binaries\Win64\ue4ss` with `dwmapi.dll`, the Workshop `UE4SS.dll` is renamed (not deleted), and on the client the Workshop `Mods` folder becomes a junction so Palworld keeps deploying mods (NTFS needed). Your mods, `mods.txt` entries and `UE4SS-settings.ini` are kept.

When Steam or Palworld redeploys the Workshop item, the home screen shows it and **1. Check and fix** offers a repair. **2/3. Sync mod activation** makes UE4SS follow the Mod Manager. The same menu takes you back to the Workshop UE4SS.

## Safety

- Every change runs as a transaction: it is backed up under `_UE4SS-Helper\Backups` and fully undone on failure, Ctrl+C included. `operation-error.txt` in the backup says which step failed.
- Nothing is changed while the game or server is running.
- `mods.txt` entries are your manual overrides and are never edited.

## Upgrading from 2.x

Replace both old CMD files with `Palworld-UE4SS-Helper.cmd`. An Experimental setup made by 2.x is recognized as is. If you want the Workshop UE4SS back, use **7. Experimental UE4SS > Go back to the Workshop UE4SS**.

## Building from source

The helper is written as PowerShell 5.1 modules in `src\`. `build\Build.ps1` joins them behind the CMD launcher into `dist\Palworld-UE4SS-Helper.cmd` (ASCII only, parse-checked).

```powershell
powershell -NoProfile -File build\Build.ps1
Install-Module Pester -MinimumVersion 5.5 -Scope CurrentUser
Invoke-Pester tests
```

CI runs the tests on Windows PowerShell 5.1 for every push and pull request. Publishing a release on GitHub with a new `v*` tag (or pushing such a tag) attaches the built CMD file and its SHA-256.

## Credits

Original scripts and helpers by ZdradaKali (GitHub) / Yani Neco (Steam) / sato.yaniko (Discord). UE4SS by the [RE-UE4SS](https://github.com/UE4SS-RE/RE-UE4SS) team.
