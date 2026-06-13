# GW Deck Modder

**Disclaimer**
 - This is a fan project and not associated with ArenaNet, the developers of Guild Wars Reforged.
 - This project was also written with a lot of help from Claude. Claude primarily discovered various fixes to getting all of this working in the weird world of Proton. They're discussed briefly in the dev section down below.

---

One-shot mod setup for **Guild Wars (Reforged)** running under Proton on a
Steam Deck (or any Linux + Steam box). Installs:

- **GWToolbox++** — the in-game overlay (quest/build/inventory tooling)
- **Recommended mods** *(optional, one yes/no at install)* — gMod (texture
  mod loader) with **Minimalus UI** (clean, minimal interface skin) and
  **Cartography Made Easy** (borderless, fully-explored mission map)
- A **launch wrapper** that keeps GWToolbox auto-updated from GitHub

## Install

You don't need to clone this repo. In **Desktop Mode**, with internet, pick one:

**A. One-liner (easiest).** Open Konsole and paste:

```
curl -fsSL https://raw.githubusercontent.com/McPeyen/GuildWarsDeck/main/install.sh | bash
```

**B. Double-click installer (Decky-style).** Download **[`GW-Deck-Modder.desktop`](https://github.com/McPeyen/GuildWarsDeck/releases/latest/download/GW-Deck-Modder.desktop)** (from the latest release), then:

1. *(Firefox only)* it may save as `GW-Deck-Modder.desktop.download` — rename it
   back to `GW-Deck-Modder.desktop`.
2. Move it to your Desktop, right-click → **Properties → Permissions → "Is
   executable"** (or `chmod +x` it), then double-click to run. If KDE warns the
   file is untrusted, choose **Continue / Execute**.

Both do the same thing: download the tool into `~/gw-deck-modder/` and open its
menu in a terminal. Re-running either refreshes the tool to the latest version.
No root/sudo is used and nothing is installed system-wide.

If you'd rather grab the files manually, download the repo and run `bash gw-deck-modder.sh` from the `gw-deck-modder/` folder.

## Menu

Everything happens in the terminal — a menu offers:

1. **Install Guild Wars® Reforged + mods** — installs the ArenaNet edition
   from scratch (see below; if it's already installed it just continues),
   then GWToolbox + the recommended mods, and writes the launch options
   straight into the Steam shortcut (Steam restarts briefly).
2. **Add mods to an existing Guild Wars install** — finds `Gw.exe`
   automatically (Steam-installed in `steamapps/common`, or any install
   inside a Proton prefix) and installs just the mods.
3. **Remove the mods** — uninstalls everything from options 1/2, restores
   backups, keeps the game and your settings.
4. **Remove Guild Wars COMPLETELY** — double-confirmed: deletes the whole
   Proton prefix (game + mods + GWToolbox settings), the GwSetup download,
   the Steam shortcut and its Proton mapping, the wrapper and logs.
5. **Quit.**

(`--install`, `--add-mods`, `--uninstall`, `--remove-game` skip the menu.)

Launch the game; the GWToolbox overlay appears after you load a character.

## No Guild Wars installed? It installs the game too

If no `Gw.exe` is found, the tool offers a from-scratch install:

1. downloads ArenaNet's `GwSetup.exe` to `~/Games/Guild Wars/`
2. closes Steam, adds a "Guild Wars" non-Steam shortcut for it with a
   Proton compatibility tool forced (newest GE-Proton if present, else
   Proton Experimental), restarts Steam
3. the tool launches the "Guild Wars" shortcut for you — you **don't** need
   to start it from the library. When ArenaNet's installer window opens, just
   click through it; almost immediately it creates and opens the game client
   (Gw.exe), which starts downloading the game — leave it running
4. the tool detects the running `Gw.exe` inside the shortcut's new prefix,
   closes it (the download resumes on the next launch), repoints the same
   Steam shortcut at the installed `Gw.exe` (same appid, so the prefix is
   kept), sets the launch options, and proceeds with the mod install

Steam shortcut editing is done by the bundled `steam-shortcuts.py` (binary
`shortcuts.vdf` + `config.vdf` CompatToolMapping); every edited file is backed
up first as `<file>.gwdm-bak`. Run from **Desktop Mode** — the flow closes and
restarts Steam.

## Uninstall

```
bash gw-deck-modder.sh --uninstall
```

Removes everything it installed (recorded in `~/.gw-deck-modder-manifest`),
restores any files it backed up (`*.pre-gwdm`), and strips its lines from
`modlist.txt`. Then clear the Launch Options in Steam.

## How it works (and why not the normal GWToolbox.exe)

GWToolbox normally injects its DLL into a running `Gw.exe`. Under Proton that
final cross-process write fails (`WriteProcessMemory` error 299 — known
upstream: [gwdevhub/GWToolboxpp#1530](https://github.com/gwdevhub/GWToolboxpp/issues/1530)).
So instead everything is loaded **in-process** via DLL search order:

| File next to Gw.exe         | What it is                                                                                                                 |
| --------------------------- | -------------------------------------------------------------------------------------------------------------------------- |
| `version.dll`               | Ultimate ASI Loader (ThirteenAG v9.7.2). Gw.exe imports VERSION.dll; Wine finds this one first and it chain-loads `*.asi`. |
| `GWToolbox.asi`             | `GWToolboxdll.dll`, renamed. The actual Toolbox.                                                                           |
| `d3d9.dll` + `d3dx9_43.dll` | gMod v1.9.0.3 (renamed `gMod.dll`) — texture replacement only, reads `.tpf` packs listed in `modlist.txt`.                 |

The wrapper script exports `WINEDLLOVERRIDES="version,d3d9=n,b"` (Wine would
otherwise prefer its builtin DLLs over the ones in the game folder) and
auto-updates `GWToolbox.asi` before each launch (`GWTB_NOUPDATE=1` to skip;
log at `~/gwtoolbox-update.log`; previous DLL kept as `GWToolbox.asi.bak`).

## Adding more mods later

- **Texture pack (.tpf):** copy it into the Guild Wars folder and add one
  line to `modlist.txt` with its full Windows path
  (e.g. `C:\Program Files (x86)\Guild Wars\MyPack.tpf`), CRLF line endings.
  Load order = file order.
- **Code plugin DLL (32-bit only):** rename to `.asi` and drop it next to
  `Gw.exe` — the ASI loader picks it up.
- **GWToolbox plugins:** prefix `Documents/GWToolboxpp/<COMPUTERNAME>/plugins/`.

## Recommended texture packs

These are community-made packs by their original authors. This repo does
**not** redistribute them. When you answer **yes** to "Install Recommended
Mods", the tool makes a **best-effort attempt to download them for you** from
the authors' public MEGA links (decrypting them locally with `mega_get.py`,
which needs only `python3` + `openssl` — both already on a Steam Deck) and
caches them in `mods/`.

If that auto-download fails (MEGA link moved, no network, etc.) the tool just
skips the pack and tells you to grab it manually: download the `.tpf` from the
official Guild Wars Wiki page below, drop it into the `mods/` folder next to the
script, and re-run. Everything else still installs.

| Pack                             | Put this file in `mods/`                        | Download (author's page)                                                                |
| -------------------------------- | ----------------------------------------------- | --------------------------------------------------------------------------------------- |
| Minimalus UI                     | `Minimalus UI v2.1.tpf`                         | <https://wiki.guildwars.com/wiki/User:Jujin/Minimalus_UI_Mod>                           |
| Borderless Cartography Made Easy | `Borderless Cartography Made Easy 2015 1.3.tpf` | <https://wiki.guildwars.com/wiki/User:Ruine_Eternelle/Borderless_Cartography_Made_Easy> |

The filenames must match exactly (the script looks for those names). Newer
versions exist on those pages — if you grab a different version, either rename
it to match or edit the two filenames in `gw-deck-modder.sh` (the `for t in …`
line).

## Credits

Wouldn't be possible without the work from various other sources below.

**Guild Wars itself**
- **[ArenaNet](https://www.arena.net/)** - The guys behind *Guild Wars*.
  *Guild Wars* and all related marks are trademarks of NCSOFT/ArenaNet. This is
  an unofficial, fan-made tool and is not affiliated with or endorsed by
  ArenaNet or NCSOFT.

**Bundled / downloaded components**
- **[GWToolbox++](https://github.com/gwdevhub/GWToolboxpp)** (gwdevhub)
- **[Ultimate ASI Loader](https://github.com/ThirteenAG/Ultimate-ASI-Loader)**
  (ThirteenAG)
- **[gMod](https://github.com/gwdevhub/gMod)** (gwdevhub)

**Texture packs (not redistributed here)**
- **Minimalus UI** by **[Jujin](https://wiki.guildwars.com/wiki/User:Jujin/Minimalus_UI_Mod)**
- **Borderless Cartography Made Easy** by **[Ruine Eternelle](https://wiki.guildwars.com/wiki/User:Ruine_Eternelle/Borderless_Cartography_Made_Easy)**

**Platform**
- **[Valve / Proton](https://github.com/ValveSoftware/Proton)** and
  **[GE-Proton](https://github.com/GloriousEggroll/proton-ge-custom)** (GloriousEggroll).

**Development**
- The `WINEDLLOVERRIDES` setup, and the workaround for the
  `WriteProcessMemory` injection failure was figured out and built with heavy
  lifting from **[Claude](https://www.anthropic.com/claude)** (Anthropic).

## License

MIT — see [LICENSE](LICENSE).
