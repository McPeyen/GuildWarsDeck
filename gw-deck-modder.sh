#!/bin/bash
# GW Deck Modder — one-shot Guild Wars (Reforged) mod setup for Steam Deck / Linux+Proton
#
#   bash gw-deck-modder.sh              install (GUI via kdialog if available)
#   bash gw-deck-modder.sh --uninstall  remove everything it installed
#
# What it installs, next to Gw.exe:
#   version.dll    Ultimate ASI Loader (ThirteenAG) — loaded in-process by Gw.exe.
#                  Cross-process injection (GWToolbox.exe) is broken under Proton
#                  (WriteProcessMemory error 299), so we sideload instead.
#   GWToolbox.asi  GWToolboxdll (latest gwdevhub release) — the in-game overlay.
#   d3d9.dll       gMod (texture mod loader) + d3dx9_43.dll helper.   [optional]
#   *.tpf          recommended texture packs, auto-downloaded from the  [optional]
#                  authors' MEGA links into mods/ (mega_get.py) and
#                  registered in modlist.txt (CRLF, Windows paths).
# Plus a launch wrapper at ~/launch-gw-with-toolbox.sh that sets WINEDLLOVERRIDES
# (Wine prefers its builtin version.dll/d3d9.dll otherwise) and auto-updates
# GWToolbox.asi from GitHub before each launch.
set -u

VERSION="1.0"

# ASI Loader and gMod are fetched from their latest GitHub release; these tags
# are only the fallback if the GitHub API can't be reached.
ASI_LOADER_FALLBACK="v9.7.2"
GMOD_FALLBACK="v1.9.0.3"
GW_SETUP_URL="https://cloudfront.guildwars2.com/client/GwSetup.exe"

# Recommended texture packs — public MEGA links (best-effort auto-download via
# mega_get.py; falls back to the README instructions if a download fails).
declare -A TPF_MEGA_URL=(
    ["Minimalus UI v2.1.tpf"]="https://mega.nz/file/zhRnAaQS#Jw8Yjb41IiZPvq-RyQB_VBVEUkSf4gVVld1WK5K55oc"
    ["Borderless Cartography Made Easy 2015 1.3.tpf"]="https://mega.nz/#!97gyiILI!2GhWLi-g5DlA_wDH7qEwcxTw_OsA4Zx0UMiqWydxOWU"
)
GAME_NAME="Guild Wars® Reforged"   # proper Steam title of the ArenaNet edition

HERE="$(cd "$(dirname "$0")" && pwd)"
MODS_DIR="$HERE/mods"
MEGA_GET="$HERE/mega_get.py"
PYHELP="$HERE/steam-shortcuts.py"
MANIFEST="$HOME/.gw-deck-modder-manifest"
WRAPPER="$HOME/launch-gw-with-toolbox.sh"
LAUNCH_OPTS="$WRAPPER %command%"

# ------------------------------------------------------- UI helpers (terminal)
banner() {
    cat <<'ART'
  =============================================================
    ____ __        __    ____  _____ ____ _  __
   / ___|\ \      / /   |  _ \| ____/ ___| |/ /
  | |  _  \ \ /\ / /    | | | |  _|| |   | ' /
  | |_| |  \ \V  V /    | |_| | |__| |___| . \
   \____|   \_/\_/      |____/|_____\____|_|\_\
                M  O  D  D  E  R
  =============================================================
   Guild Wars (Reforged) + GWToolbox + gMod  -  Steam Deck setup
  =============================================================
ART
    echo "                                                  v$VERSION"
    echo
}

ui_msg() {   # framed message
    echo
    echo "  -------------------------------------------------------------"
    printf '%s\n' "$1" | sed 's/^/   /'
    echo "  -------------------------------------------------------------"
    echo
}
ui_error() {
    printf '\n  ERROR: %s\n\n' "$1" >&2
    exit 1
}
ui_yesno() { # ui_yesno "question" [Y]  (second arg = default answer)
    local a def="${2:-N}"
    if [ "$def" = Y ]; then
        read -r -p "$1 [Y/n] " a; [[ ! "$a" == [nN]* ]]
    else
        read -r -p "$1 [y/N] " a; [[ "$a" == [yY]* ]]
    fi
}
ui_pick() {  # ui_pick "prompt" item... -> echoes chosen item
    local prompt="$1"; shift
    echo "$prompt" >&2
    local it; select it in "$@"; do [ -n "${it:-}" ] && { echo "$it"; return; }; done
}
press_enter() { read -r -p "  Press Enter to continue... " _; }

note() { printf '  -> %s\n' "$*"; }

# ------------------------------------------------------------- find Gw.exe
find_gw() {
    local roots=()
    if [ -n "${GWDM_SEARCH_ROOTS:-}" ]; then
        read -r -a roots <<< "$GWDM_SEARCH_ROOTS"
    else
        for r in "$HOME/.local/share/Steam/steamapps" "$HOME/.steam/steam/steamapps" \
                 /run/media/*/steamapps /run/media/*/*/steamapps; do
            [ -d "$r" ] && roots+=("$r")
        done
    fi
    [ ${#roots[@]} -gt 0 ] || ui_error "No Steam library folders found."

    echo "Searching for Gw.exe (Steam library + Proton prefixes)..." >&2
    # Steam-installed copy lives in steamapps/common; a non-Steam-shortcut
    # install usually lives inside its prefix's drive_c. Cover both.
    find "${roots[@]/%//common}" -maxdepth 3 -iname 'Gw.exe' 2>/dev/null
    find "${roots[@]/%//compatdata}" -maxdepth 8 -ipath '*drive_c*' -iname 'Gw.exe' 2>/dev/null
}

# Windows-side path of a unix path, as the game's Wine prefix sees it.
# Inside drive_c -> C:\..., anywhere else -> Z:\<unix path> (Wine's default Z: maps /).
win_path() {
    local p="$1"
    if [[ "$p" == */drive_c/* ]]; then
        echo "C:\\${p#*/drive_c/}" | tr '/' '\\'
    else
        echo "Z:$p" | tr '/' '\\'
    fi
}

# ------------------------------------------------- Steam shortcut plumbing
steam_running() { pgrep -x steam >/dev/null 2>&1; }

steam_stop() {
    steam_running || return 0
    echo "Closing Steam (it must not be running while its config is edited)..."
    steam -shutdown >/dev/null 2>&1
    local i
    for i in $(seq 1 60); do steam_running || { sleep 2; return 0; }; sleep 1; done
    ui_error "Steam did not shut down within 60s — close it manually and re-run."
}

steam_start() {
    echo "Restarting Steam..."
    (nohup steam >/dev/null 2>&1 &)
}

launch_shortcut() { # fire a non-Steam shortcut once the Steam client is back up
    local appid="$1" runid i
    # non-Steam-shortcut run id; python because (appid<<32) overflows bash's
    # signed 64-bit arithmetic for appids with the high bit set (all of ours)
    runid=$(python3 -c "print(($appid << 32) | 0x02000000)")
    for i in $(seq 1 30); do steam_running && break; sleep 2; done
    sleep 15   # client needs a moment past process start before it takes URLs
    steam "steam://rungameid/$runid" >/dev/null 2>&1 &
}

pick_compat_tool() {
    local ge
    ge=$(ls "$HOME/.local/share/Steam/compatibilitytools.d" 2>/dev/null \
        | grep -E '^GE-Proton' | sort -V | tail -1)
    echo "${ge:-proton_experimental}"
}

# Download + install Guild Wars itself via a Steam shortcut. Sets GWEXE_NEW.
do_game_install() {
    command -v python3 >/dev/null || ui_error "python3 not found (required to edit Steam shortcuts)."
    [ -f "$PYHELP" ] || ui_error "Missing $PYHELP — unzip the whole package."

    ui_msg "No $GAME_NAME install (Gw.exe) found.

Install it from scratch? This will:
 1. download ArenaNet's GwSetup.exe
 2. add it to Steam as a non-Steam game with Proton forced
    (Steam will close and restart)
 3. wait while YOU click through the installer in Steam
 4. the moment the game client appears, close it, point the Steam
    entry at the installed Gw.exe and set the launch options"
    ui_yesno "  Install Guild Wars now?" Y \
        || ui_error "Nothing to install without a Guild Wars install."

    local setupdir="$HOME/Games/Guild Wars"
    mkdir -p "$setupdir"
    echo "Downloading GwSetup.exe..."
    fetch "$GW_SETUP_URL" "$setupdir/GwSetup.exe" || ui_error "Download failed: GwSetup.exe"

    local tool; tool=$(pick_compat_tool)
    steam_stop
    local appid
    appid=$(python3 "$PYHELP" add --name "$GAME_NAME" \
        --exe "$setupdir/GwSetup.exe" --startdir "$setupdir" \
        --compat-tool "$tool") || ui_error "Could not edit shortcuts.vdf."
    echo "Added Steam shortcut '$GAME_NAME' (appid $appid, Proton: $tool)."
    steam_start

    ui_msg "Steam is restarting and the ArenaNet installer will open
AUTOMATICALLY in a moment (if it doesn't, launch '$GAME_NAME'
from the Steam library yourself).

YOUR BIT: just click through the installer.

Almost as soon as it runs, the game client (Gw.exe) is created and
opens, and starts DOWNLOADING the game. That is expected — leave it.
This tool spots it, closes it, and fixes the Steam entry; the download
simply resumes the next time you launch the game (with the mods
already active)."
    launch_shortcut "$appid"

    local pfx="$HOME/.local/share/Steam/steamapps/compatdata/$appid"
    echo "Waiting for Gw.exe to appear and run in prefix $appid (up to 1h, Ctrl-C to abort)..."
    local gwexe="" i
    for i in $(seq 1 720); do
        gwexe=$(find "$pfx" -maxdepth 8 -ipath '*drive_c*' -iname 'Gw.exe' 2>/dev/null | head -1)
        [ -n "$gwexe" ] && pgrep -f 'Gw\.exe' >/dev/null && break
        gwexe=""; sleep 5
    done
    [ -n "$gwexe" ] || ui_error "Timed out waiting for the Guild Wars install to finish."

    echo "Game detected: $gwexe"
    sleep 5   # let the installer's final writes settle
    echo "Closing Gw.exe and repointing the Steam shortcut..."
    pkill -f 'Gw\.exe'; sleep 3
    steam_stop
    python3 "$PYHELP" repoint --appid "$appid" --exe "$gwexe" \
        --startdir "$(dirname "$gwexe")" --launch-options "$LAUNCH_OPTS" \
        || ui_error "Could not repoint the Steam shortcut."
    steam_start
    GWEXE_NEW="$gwexe"
    OPTS_SET=1
}

# For an existing non-Steam-shortcut install: offer to write the launch
# options into shortcuts.vdf instead of asking the user to paste them.
offer_auto_launch_opts() {
    local gwdir="$1" appid rest
    [[ "$gwdir" == */compatdata/*/pfx/* ]] || return 0
    rest="${gwdir#*/compatdata/}"; appid="${rest%%/*}"
    command -v python3 >/dev/null && [ -f "$PYHELP" ] || return 0
    ui_yesno "Set the game's Steam Launch Options automatically?
(Only works for non-Steam shortcuts; Steam will close and restart.)" || return 0
    steam_stop
    if python3 "$PYHELP" set-launch-options --appid "$appid" --options "$LAUNCH_OPTS"; then
        OPTS_SET=1
    else
        echo "Could not set them automatically (no shortcut with appid $appid) — set them manually." >&2
    fi
    steam_start
}

# --------------------------------------------------------------- downloads
fetch() { # fetch url dest
    curl -sfL --max-time 120 -o "$2" "$1"
}

latest_tag() { # repo  ->  latest release tag on stdout (empty on failure)
    curl -sf --max-time 15 "https://api.github.com/repos/$1/releases/latest" \
        | grep -m1 '"tag_name"' | cut -d'"' -f4
}

# Best-effort: make sure a recommended texture pack is present in MODS_DIR,
# downloading it from its public MEGA link if missing. Returns 0 if the file
# ends up available, 1 otherwise (caller then points the user at the README).
# Downloads are cached in MODS_DIR so this only ever runs once per pack.
ensure_tpf() { # pack-filename
    local name="$1" url="${TPF_MEGA_URL[$1]:-}"
    [ -f "$MODS_DIR/$name" ] && return 0
    [ -n "$url" ] && command -v python3 >/dev/null 2>&1 && [ -f "$MEGA_GET" ] || return 1
    mkdir -p "$MODS_DIR"
    note "Fetching texture pack from MEGA: $name"
    python3 "$MEGA_GET" "$url" "$MODS_DIR/$name" >&2 || return 1
    # TPF magic is f4 74 a7 3b; reject anything that didn't decrypt cleanly.
    local magic; magic=$(head -c4 "$MODS_DIR/$name" 2>/dev/null | od -An -tx1 | tr -d ' \n')
    [ "$magic" = "f474a73b" ] && return 0
    note "Downloaded $name failed format check — discarding."
    rm -f "$MODS_DIR/$name"
    return 1
}

download_all() { # $1 = tmpdir, $2 = want_gmod (1/empty)
    local tmp="$1" want_gmod="$2"
    echo "Downloading components..."

    local asi_tag; asi_tag=$(latest_tag ThirteenAG/Ultimate-ASI-Loader)
    [ -n "$asi_tag" ] || { asi_tag="$ASI_LOADER_FALLBACK"; note "GitHub API unreachable — using pinned ASI Loader $asi_tag"; }
    note "Ultimate ASI Loader $asi_tag"
    fetch "https://github.com/ThirteenAG/Ultimate-ASI-Loader/releases/download/$asi_tag/Ultimate-ASI-Loader.zip" \
        "$tmp/asiloader.zip" || ui_error "Download failed: Ultimate ASI Loader (check internet)."
    ( cd "$tmp" && unzip -o -q asiloader.zip dinput8.dll ) \
        || ui_error "Ultimate ASI Loader zip did not contain dinput8.dll."
    mv "$tmp/dinput8.dll" "$tmp/version.dll"

    note "GWToolboxdll (latest release)"
    local tag
    tag=$(curl -sf --max-time 15 "https://api.github.com/repos/gwdevhub/GWToolboxpp/releases/latest" \
        | grep -m1 '"tag_name"' | cut -d'"' -f4)
    [ -n "$tag" ] || ui_error "Could not query the latest GWToolbox release from GitHub."
    fetch "https://github.com/gwdevhub/GWToolboxpp/releases/download/$tag/GWToolboxdll.dll" \
        "$tmp/GWToolbox.asi" || ui_error "Download failed: GWToolboxdll.dll ($tag)."
    [ "$(head -c2 "$tmp/GWToolbox.asi")" = "MZ" ] && [ "$(stat -c%s "$tmp/GWToolbox.asi")" -ge 4000000 ] \
        || ui_error "Downloaded GWToolboxdll failed sanity checks (not a DLL?)."
    echo "$tag" > "$tmp/gwtoolbox.tag"
    note "GWToolbox $tag OK"

    if [ -n "$want_gmod" ]; then
        local gmod_tag; gmod_tag=$(latest_tag gwdevhub/gMod)
        [ -n "$gmod_tag" ] || { gmod_tag="$GMOD_FALLBACK"; note "GitHub API unreachable — using pinned gMod $gmod_tag"; }
        note "gMod $gmod_tag"
        fetch "https://github.com/gwdevhub/gMod/releases/download/$gmod_tag/gMod.dll" \
            "$tmp/d3d9.dll" || ui_error "Download failed: gMod.dll."
        fetch "https://github.com/gwdevhub/gMod/releases/download/$gmod_tag/d3dx9_43.dll" \
            "$tmp/d3dx9_43.dll" || ui_error "Download failed: d3dx9_43.dll."
    fi
}

# ----------------------------------------------------------- install pieces
record() { echo "$1" >> "$MANIFEST"; }

install_file() { # install_file src dest  (backs up an unrelated pre-existing dest)
    local src="$1" dest="$2"
    if [ -f "$dest" ]; then
        mv "$dest" "$dest.pre-gwdm"
        record "backup|$dest.pre-gwdm"
    fi
    cp "$src" "$dest" || ui_error "Could not write $dest"
    record "file|$dest"
}

write_wrapper() { # $1 = GW dir, $2 = overrides string
    local gwdir="$1" overrides="$2"
    [ -f "$WRAPPER" ] && { mv "$WRAPPER" "$WRAPPER.pre-gwdm"; record "backup|$WRAPPER.pre-gwdm"; }
    cat > "$WRAPPER" <<WRAP
#!/bin/bash
# Generated by GW Deck Modder. Launch options:  $LAUNCH_OPTS
# 1. Auto-updates GWToolbox.asi (= GWToolboxdll) from GitHub before launch.
#    Synchronous on purpose: the ASI loads the moment Gw.exe starts, so
#    swapping it mid-launch would race. Skip with GWTB_NOUPDATE=1.
# 2. Forces native version.dll/d3d9.dll over Wine builtins so the ASI
#    loader and gMod actually load (injection is broken under Proton).

GW_DIR="$gwdir"
ASI="\$GW_DIR/GWToolbox.asi"
VERFILE="\$HOME/.gwtoolbox-asi-version"
LOG="\$HOME/gwtoolbox-update.log"

log() { echo "[\$(date '+%F %T')] \$*" >> "\$LOG"; }

if [[ -z "\${GWTB_NOUPDATE:-}" && -f "\$ASI" ]]; then
    tag=\$(curl -sf --max-time 8 \\
        "https://api.github.com/repos/gwdevhub/GWToolboxpp/releases/latest" \\
        | grep -m1 '"tag_name"' | cut -d'"' -f4)
    cur=\$(cat "\$VERFILE" 2>/dev/null)
    if [[ -n "\$tag" && "\$tag" != "\$cur" ]]; then
        tmp=\$(mktemp /tmp/gwtoolboxdll.XXXXXX)
        url="https://github.com/gwdevhub/GWToolboxpp/releases/download/\$tag/GWToolboxdll.dll"
        if curl -sfL --max-time 90 -o "\$tmp" "\$url" \\
           && [[ \$(head -c2 "\$tmp") == "MZ" ]] \\
           && [[ \$(stat -c%s "\$tmp") -ge 4000000 ]]; then
            cp -f "\$ASI" "\$ASI.bak"
            mv -f "\$tmp" "\$ASI"
            chmod 644 "\$ASI"
            echo "\$tag" > "\$VERFILE"
            log "updated GWToolbox.asi: \${cur:-unknown} -> \$tag"
        else
            rm -f "\$tmp"
            log "update to \$tag failed download/sanity check; keeping current"
        fi
    fi
fi

export WINEDLLOVERRIDES="$overrides\${WINEDLLOVERRIDES:+;\$WINEDLLOVERRIDES}"
exec "\$@"
WRAP
    chmod +x "$WRAPPER"
    record "file|$WRAPPER"
}

# -------------------------------------------------------------- uninstall
do_uninstall() {
    [ -f "$MANIFEST" ] || ui_error "No manifest at $MANIFEST — nothing recorded to uninstall."
    ui_yesno "  Remove the mods this tool installed (game itself stays)?" || return 0
    local appid_hint
    appid_hint=$(grep -o 'compatdata/[0-9]*/' "$MANIFEST" | head -1 | cut -d/ -f2)
    # restore backups last so they can't be clobbered by file removal order
    while IFS='|' read -r kind path; do
        case "$kind" in
            file)         rm -f "$path"; note "removed $path" ;;
            modlist-line) ;; # handled below
        esac
    done < "$MANIFEST"
    while IFS='|' read -r kind path; do
        if [ "$kind" = backup ] && [ -f "$path" ]; then
            mv "$path" "${path%.pre-gwdm}"; note "restored ${path%.pre-gwdm}"
        fi
    done < "$MANIFEST"
    # rebuild modlist.txt without our lines (drop the file if it ends up empty)
    local ml lines
    ml=$(grep -m1 '^modlist|' "$MANIFEST" | cut -d'|' -f2)
    if [ -n "$ml" ] && [ -f "$ml" ]; then
        lines=$(grep '^modlist-line|' "$MANIFEST" | cut -d'|' -f2-)
        local keep; keep=$(sed 's/\r$//' "$ml" | grep -vFx -f <(echo "$lines") | grep -v '^$')
        if [ -n "$keep" ]; then
            : > "$ml"
            while IFS= read -r l; do printf '%s\r\n' "$l" >> "$ml"; done <<< "$keep"
        else rm -f "$ml"; note "removed $ml"; fi
    fi
    rm -f "$MANIFEST"
    if [ -n "$appid_hint" ] && command -v python3 >/dev/null && [ -f "$PYHELP" ]; then
        if ui_yesno "  Also clear the game's Steam Launch Options automatically? (restarts Steam)" Y; then
            steam_stop
            python3 "$PYHELP" set-launch-options --appid "$appid_hint" --options "" \
                || echo "  Could not clear them automatically — clear Properties -> Launch Options manually." >&2
            steam_start
            ui_msg "Mods removed and launch options cleared."
            return 0
        fi
    fi
    ui_msg "Mods removed. Last step: clear the game's Launch Options in Steam (Properties -> Launch Options)."
}

# ------------------------------------------------- remove the game entirely
do_remove_game() {
    mapfile -t found < <(find_gw | xargs -d '\n' -r realpath 2>/dev/null | sort -u)
    local setupdir="$HOME/Games/Guild Wars"
    if [ ${#found[@]} -eq 0 ] && [ ! -d "$setupdir" ]; then
        ui_error "No Guild Wars install found — nothing to remove."
    fi

    local prefixes=() appids=() steamcopies=() f
    for f in "${found[@]}"; do
        if [[ "$f" == */compatdata/*/pfx/* ]]; then
            local pfxroot="${f%%/pfx/*}"
            prefixes+=("$pfxroot")
            appids+=("$(basename "$pfxroot")")
        else
            steamcopies+=("$f")
        fi
    done

    echo
    echo "  This will PERMANENTLY delete:"
    for f in "${prefixes[@]}"; do
        echo "    - $f"
        echo "      (entire Proton prefix: the game, all mods, AND your GWToolbox settings)"
    done
    [ -d "$setupdir" ] && echo "    - $setupdir (GwSetup.exe)"
    echo "    - the '$GAME_NAME' Steam shortcut + its Proton mapping"
    echo "    - the launch wrapper, install manifest and update logs"
    for f in "${steamcopies[@]}"; do
        echo "    - NOT $f -- that one is Steam-installed; uninstall it via Steam itself"
    done
    echo
    ui_yesno "  Really delete all of the above?" || { echo "  Aborted."; return 0; }
    ui_yesno "  LAST CHANCE -- this cannot be undone. Continue?" || { echo "  Aborted."; return 0; }

    if [ ${#appids[@]} -gt 0 ] && command -v python3 >/dev/null && [ -f "$PYHELP" ]; then
        steam_stop
        local a
        for a in "${appids[@]}"; do
            python3 "$PYHELP" remove --appid "$a" 2>/dev/null \
                && note "removed Steam shortcut (appid $a)" \
                || note "no Steam shortcut with appid $a (already gone)"
        done
        steam_start
    fi
    for f in "${prefixes[@]}"; do rm -rf "$f"; note "deleted $f"; done
    rm -rf "$setupdir" && note "deleted $setupdir"
    rm -f "$MANIFEST" "$WRAPPER" "$HOME/.gwtoolbox-asi-version" \
          "$HOME/gwtoolbox-update.log" "$WRAPPER.pre-gwdm"
    note "deleted wrapper/manifest/logs"
    ui_msg "Guild Wars and everything this tool installed are gone."
}

# ----------------------------------------------------------------- install
do_install() {
    [ -f "$MANIFEST" ] && ui_error "A previous install is recorded in $MANIFEST.
Run 'bash $0 --uninstall' first (or delete that file if it is stale)."

    # realpath dedupes the same install seen via symlinked roots (~/.steam/steam)
    mapfile -t found < <(find_gw | xargs -d '\n' -r realpath 2>/dev/null | sort -u)

    GWEXE_NEW=""; OPTS_SET=""
    # ArenaNet edition = GwSetup-installed Gw.exe inside a Proton prefix.
    # A copy in steamapps/common is the Steam-store edition instead.
    local mode="${1:-existing}" gwexe="" arenanet=() f
    for f in "${found[@]}"; do
        [[ "$f" == */compatdata/*/pfx/* ]] && arenanet+=("$f")
    done

    if [ "$mode" = arenanet ]; then
        if [ ${#arenanet[@]} -eq 1 ]; then
            gwexe="${arenanet[0]}"
            echo "  $GAME_NAME is already installed:"
            echo "    $gwexe"
            echo "  Continuing with the mod install."
        elif [ ${#arenanet[@]} -gt 1 ]; then
            gwexe=$(ui_pick "Several installs found — which one?" "${arenanet[@]}")
        else
            do_game_install      # installs the ArenaNet edition, sets GWEXE_NEW
            gwexe="$GWEXE_NEW"
        fi
    else
        [ ${#found[@]} -gt 0 ] || ui_error "No existing Guild Wars install (Gw.exe) found.
Use option 1 to install $GAME_NAME."
        if [ ${#found[@]} -eq 1 ]; then
            gwexe="${found[0]}"
            echo "  Found: $gwexe"
        else
            gwexe=$(ui_pick "Several Guild Wars installs found — which one?" "${found[@]}")
        fi
    fi
    [ -n "$gwexe" ] && [ -f "$gwexe" ] || ui_error "No install selected — aborting."
    local gwdir; gwdir="$(dirname "$gwexe")"
    echo "Target: $gwdir"

    # what to install (GWToolbox itself is always installed)
    local want_gmod="" tpfs=()
    echo
    echo "  Recommended mods (loaded by gMod, installed alongside GWToolbox):"
    echo "    - Minimalus UI            clean, minimal interface skin"
    echo "    - Cartography Made Easy   borderless, fully-explored mission map"
    echo
    if ui_yesno "  Install Recommended Mods?" Y; then
        want_gmod=1
        local t
        for t in "Minimalus UI v2.1.tpf" "Borderless Cartography Made Easy 2015 1.3.tpf"; do
            if ensure_tpf "$t"; then
                tpfs+=("$t")
            else
                echo "  NOTE: couldn't fetch $t automatically — skipping it." >&2
                echo "        Download it from the link in README.md (\"Recommended texture packs\")," >&2
                echo "        drop the .tpf into $MODS_DIR, then re-run. Everything else still installs." >&2
            fi
        done
    fi

    tmp=$(mktemp -d /tmp/gwdm.XXXXXX)
    trap 'rm -rf "${tmp:-}"' EXIT
    download_all "$tmp" "$want_gmod"

    echo "Installing into $gwdir"
    : > "$MANIFEST"
    install_file "$tmp/version.dll"   "$gwdir/version.dll"
    install_file "$tmp/GWToolbox.asi" "$gwdir/GWToolbox.asi"
    cp "$tmp/gwtoolbox.tag" "$HOME/.gwtoolbox-asi-version"
    record "file|$HOME/.gwtoolbox-asi-version"

    local overrides="version=n,b"
    if [ -n "$want_gmod" ]; then
        install_file "$tmp/d3d9.dll"     "$gwdir/d3d9.dll"
        install_file "$tmp/d3dx9_43.dll" "$gwdir/d3dx9_43.dll"
        overrides="version,d3d9=n,b"
        if [ ${#tpfs[@]} -gt 0 ]; then
            local ml="$gwdir/modlist.txt"
            [ -f "$ml" ] && { cp "$ml" "$ml.pre-gwdm"; record "backup|$ml.pre-gwdm"; }
            record "modlist|$ml"
            for t in "${tpfs[@]}"; do
                cp "$MODS_DIR/$t" "$gwdir/$t" || ui_error "Could not copy $t"
                record "file|$gwdir/$t"
                local wline; wline="$(win_path "$gwdir/$t")"
                grep -qFx "$wline"$'\r' "$ml" 2>/dev/null || printf '%s\r\n' "$wline" >> "$ml"
                record "modlist-line|$wline"
            done
            note "modlist.txt: ${#tpfs[@]} pack(s) registered"
        fi
    fi

    write_wrapper "$gwdir" "$overrides"

    [ -z "$OPTS_SET" ] && offer_auto_launch_opts "$gwdir"

    local optmsg
    if [ -n "$OPTS_SET" ]; then
        optmsg="Steam Launch Options are already set — just launch the game."
    else
        optmsg="ONE MANUAL STEP — in Steam, set the game's Launch Options
(Properties -> Launch Options) to:

  $LAUNCH_OPTS"
    fi
    ui_msg "Installed:
  GWToolbox (overlay)            $gwdir
  ${want_gmod:+gMod + ${#tpfs[@]} texture pack(s)     same folder}

$optmsg

The GWToolbox overlay appears once you load a character.
Uninstall any time with:  bash $0 --uninstall"

    [ -z "$OPTS_SET" ] && printf '\nLaunch options to set in Steam:\n\n  %s\n\n' "$LAUNCH_OPTS"
    return 0
}

main_menu() {
    banner
    echo "   1) Install $GAME_NAME + mods    - game, GWToolbox + texture mods"
    echo "   2) Add mods to an existing install        - GWToolbox + texture mods only"
    echo "   3) Remove the mods                        - game and settings stay"
    echo "   4) Remove Guild Wars completely           - game, prefix, Steam entry, mods"
    echo "   5) Quit"
    echo
    local c; read -r -p "   Choice [1-5]: " c
    echo
    case "$c" in
        1) do_install arenanet ;;
        2) do_install existing ;;
        3) do_uninstall ;;
        4) do_remove_game ;;
        *) exit 0 ;;
    esac
}

case "${1:-}" in
    "")            main_menu ;;
    --install)     banner; do_install arenanet ;;
    --add-mods)    banner; do_install existing ;;
    --uninstall)   banner; do_uninstall ;;
    --remove-game) banner; do_remove_game ;;
    *) echo "usage: $0 [--install|--add-mods|--uninstall|--remove-game]   (no args = menu)"; exit 2 ;;
esac
