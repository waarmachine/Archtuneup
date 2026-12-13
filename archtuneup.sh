#!/usr/bin/env bash
# Archtuneup - Arch Linux system maintenance
#
# Run as your normal user (not root): AUR helpers refuse to run as root.
# The script asks for your sudo password once and uses it only for the
# steps that need it.

set -Eeuo pipefail

VERSION="2.0"

# ---------------------------------------------------------------------------
# Settings (change with command-line options, see --help)
# ---------------------------------------------------------------------------
ASSUME_YES=0          # --yes: answer yes to this script's own questions
DRY_RUN=0             # --dry-run: show what would be done, change nothing
DEEP_CACHE=0          # --deep-cache: wipe all of ~/.cache, not just old files
DO_MIRRORS=0          # --mirrors: refresh the mirror list with reflector
CACHE_DAYS=30         # --cache-days: age for ~/.cache cleanup
KEEP_PKGS=3           # --keep: package versions kept in the pacman cache
JOURNAL_DAYS=7        # --journal-days: journal entries kept
SKIP=","              # --skip: comma-separated step names

STEPS="news snapshots mirrors update flatpak pacnew pkgcache aurcache orphans homecache journal services reboot"

STATE_DIR="${XDG_STATE_HOME:-$HOME/.local/state}/archtuneup"
LOG_FILE="$STATE_DIR/archtuneup.log"

# ---------------------------------------------------------------------------
# Output
# ---------------------------------------------------------------------------
if [[ -t 1 && -z "${NO_COLOR:-}" ]]; then
    RED=$'\e[0;31m' GREEN=$'\e[0;32m' YELLOW=$'\e[1;33m' BLUE=$'\e[0;34m'
    CYAN=$'\e[0;36m' BOLD=$'\e[1m' DIM=$'\e[2m' NC=$'\e[0m'
else
    RED="" GREEN="" YELLOW="" BLUE="" CYAN="" BOLD="" DIM="" NC=""
fi

log() {
    printf '[%(%Y-%m-%d %H:%M:%S)T] %s\n' -1 "$*" >>"$LOG_FILE" 2>/dev/null || true
}

print_box() {
    local text="$1" color="$2" text_color="$3" line
    line=$(printf '═%.0s' $(seq 1 $(( ${#text} + 2 ))))
    printf '%s╔%s╗%s\n' "$BOLD$color" "$line" "$NC"
    printf '%s║%s %s%s%s %s║%s\n' "$BOLD$color" "$NC" "$text_color" "$text" "$NC" "$BOLD$color" "$NC"
    printf '%s╚%s╝%s\n\n' "$BOLD$color" "$line" "$NC"
}
section() { printf '\n%s▶ %s%s\n%s%s%s\n' "$BOLD$YELLOW" "$1" "$NC" "$DIM$YELLOW" "$(printf '━%.0s' {1..60})" "$NC"; log "== $1"; }
ok()      { printf '%s✓ %s%s\n' "$GREEN" "$1" "$NC"; log "OK: $1"; }
err()     { printf '%s✗ %s%s\n' "$RED" "$1" "$NC" >&2; log "ERROR: $1"; }
warn()    { printf '%s! %s%s\n' "$YELLOW" "$1" "$NC"; log "WARN: $1"; }
info()    { printf '%sℹ %s%s\n' "$CYAN" "$1" "$NC"; log "INFO: $1"; }
# Result of an action: under --dry-run it's reported as not done.
did()     { if (( DRY_RUN )); then info "Dry run: $1 (not done)"; else ok "$1"; fi; }

# Strip control characters from text we didn't write (e.g. the news feed).
sanitize() { LC_ALL=C tr -d '\000-\010\013-\037\177'; }

human() { numfmt --to=iec --suffix=B "${1:-0}" 2>/dev/null || echo "${1:-0} bytes"; }

# Size in bytes of the given paths (0 if missing).
size_of() {
    local n
    n=$( { du -sbc "$@" 2>/dev/null || true; } | tail -n1 | cut -f1)
    echo "${n:-0}"
}

# ---------------------------------------------------------------------------
# Helpers
# ---------------------------------------------------------------------------
confirm() {
    local reply
    if (( DRY_RUN )); then
        printf '%s%s [y/N]%s y (dry run)\n' "$YELLOW" "$1" "$NC"
        return 0
    fi
    if (( ASSUME_YES )); then
        printf '%s%s [y/N]%s y (--yes)\n' "$YELLOW" "$1" "$NC"
        return 0
    fi
    if [[ ! -t 0 ]]; then
        warn "No terminal to ask \"$1\"; answering no. Use --yes to allow."
        return 1
    fi
    read -r -p "${YELLOW}$1 [y/N]${NC} " reply
    [[ "$reply" =~ ^([yY]|[yY][eE][sS])$ ]]
}

# Run a command that changes the system, or just show it under --dry-run.
run() {
    if (( DRY_RUN )); then
        local shown="$*"
        (( ${#shown} > 160 )) && shown="${shown:0:150}… ($# arguments)"
        printf '%s  would run: %s%s\n' "$DIM" "$shown" "$NC"
        log "DRY-RUN: $*"
        return 0
    fi
    log "RUN: $*"
    "$@"
}

have() { command -v "$1" >/dev/null 2>&1; }

skipped() { [[ "$SKIP" == *",$1,"* ]]; }

declare -A RESULT=()
TOTAL_FREED=0
REBOOT_NEEDED=0
add_freed() { TOTAL_FREED=$(( TOTAL_FREED + ${1:-0} )); }

# Run one maintenance step; a failure is recorded and the run continues.
step() {
    local name="$1" title="$2"
    if skipped "$name"; then
        RESULT[$name]="skipped"
        return 0
    fi
    section "$title"
    # Note: bash ignores set -e inside a function called from a condition,
    # so every step checks its own commands with `|| return`.
    local rc=0
    "step_$name" || rc=$?
    if (( rc == 0 )); then
        RESULT[$name]="${RESULT[$name]:-ok}"
    else
        RESULT[$name]="failed"
        err "$title failed (exit code $rc); continuing with the next step"
    fi
}

SUDO_KEEPALIVE_PID=""
cleanup() {
    [[ -n "$SUDO_KEEPALIVE_PID" ]] && kill "$SUDO_KEEPALIVE_PID" 2>/dev/null || true
}
trap cleanup EXIT
trap 'echo; err "Interrupted"; exit 130' INT TERM

usage() {
    cat <<EOF
Archtuneup $VERSION - Arch Linux system maintenance

Usage: ${0##*/} [options]

Options:
  -y, --yes              answer yes to this script's questions (pacman still asks its own)
  -n, --dry-run          show what would be done, change nothing
      --skip LIST        skip steps, comma-separated (see below)
      --mirrors          refresh the mirror list with reflector (off by default)
      --deep-cache       wipe all of ~/.cache instead of only old files
      --cache-days N     ~/.cache files unused for N days are removed (default $CACHE_DAYS)
      --keep N           package versions kept in the pacman cache (default $KEEP_PKGS)
      --journal-days N   days of system journal to keep (default $JOURNAL_DAYS)
  -h, --help             show this help
  -V, --version          show the version

Steps, in order: ${STEPS// /, }

Log: $LOG_FILE
EOF
}

need_number() {
    [[ "${2:-}" =~ ^[0-9]+$ ]] || { err "$1 needs a whole number"; exit 2; }
}

parse_args() {
    while (( $# )); do
        case "$1" in
            -y|--yes) ASSUME_YES=1 ;;
            -n|--dry-run) DRY_RUN=1 ;;
            --mirrors) DO_MIRRORS=1 ;;
            --deep-cache) DEEP_CACHE=1 ;;
            --skip) shift; [[ -n "${1:-}" ]] || { err "--skip needs a list"; exit 2; }
                    local s
                    for s in ${1//,/ }; do
                        [[ " $STEPS " == *" $s "* ]] || { err "Unknown step: $s (steps: $STEPS)"; exit 2; }
                    done
                    SKIP+="$1," ;;
            --cache-days) shift; need_number --cache-days "${1:-}"; CACHE_DAYS=$1 ;;
            --keep) shift; need_number --keep "${1:-}"; KEEP_PKGS=$1 ;;
            --journal-days) shift; need_number --journal-days "${1:-}"; JOURNAL_DAYS=$1 ;;
            -h|--help) usage; exit 0 ;;
            -V|--version) echo "Archtuneup $VERSION"; exit 0 ;;
            *) err "Unknown option: $1 (see --help)"; exit 2 ;;
        esac
        shift
    done
    (( DO_MIRRORS )) || SKIP+="mirrors,"
}

# ---------------------------------------------------------------------------
# Steps
# ---------------------------------------------------------------------------

# Prints news items newer than the given pacman.log timestamp.
read -r -d '' NEWS_PY <<'PY' || true
import sys, xml.etree.ElementTree as ET
from datetime import datetime
from email.utils import parsedate_to_datetime
last = sys.argv[1]
try:
    since = datetime.strptime(last, "%Y-%m-%dT%H:%M:%S%z") if last else None
except ValueError:
    since = None
for item in ET.fromstring(sys.stdin.read()).iter("item"):
    when = parsedate_to_datetime(item.findtext("pubDate"))
    if since is None or when > since:
        print(f"{when:%Y-%m-%d}  {item.findtext('title')}  {item.findtext('link')}")
PY

# Arch news: manual-intervention notices published since your last full upgrade.
step_news() {
    local last feed items
    last=$(grep -a 'starting full system upgrade' /var/log/pacman.log 2>/dev/null | tail -n1 | cut -c2-25 || true)
    if ! feed=$(curl -fsSL --max-time 15 https://archlinux.org/feeds/news/); then
        warn "Could not fetch Arch news (offline?). Check https://archlinux.org/news/ before updating."
        RESULT[news]="warning"
        return 0
    fi
    items=$(python3 -c "$NEWS_PY" "$last" <<<"$feed") \
        || { warn "Could not read the Arch news feed"; RESULT[news]="warning"; return 0; }
    items=$(sanitize <<<"$items")
    if [[ -z "$items" ]]; then
        ok "No Arch news since your last full upgrade${last:+ ($last)}"
        return 0
    fi
    warn "Arch news since your last full upgrade. Some updates need manual steps:"
    printf '%s%s%s\n' "$DIM" "$items" "$NC"
    RESULT[news]="warning"
    if ! confirm "Have you read these and want to continue?"; then
        info "Stopping so you can read the news first. Nothing was changed."
        exit 0
    fi
}

step_snapshots() {
    if ! have snapper; then
        info "snapper not installed; no automatic snapshots before updates"
        RESULT[snapshots]="skipped"
        return 0
    fi
    if pacman -Qq snap-pac >/dev/null 2>&1; then
        ok "snap-pac is installed: a snapshot is taken before and after the update"
    else
        warn "snapper is installed but snap-pac isn't; updates won't be snapshotted automatically"
        RESULT[snapshots]="warning"
    fi
    local latest
    latest=$(snapper --no-headers --csvout --separator ' | ' list --columns number,date,description \
             2>/dev/null | tail -n3 || true)
    [[ -n "$latest" ]] && printf '%sLatest snapshots:\n%s%s\n' "$DIM" "$latest" "$NC"
    return 0
}

step_mirrors() {
    have reflector || { warn "reflector not installed (sudo pacman -S reflector)"; RESULT[mirrors]="skipped"; return 0; }
    local list=/etc/pacman.d/mirrorlist
    run sudo cp -a "$list" "$list.bak" || return
    run sudo reflector --latest 20 --protocol https --sort rate --save "$list" || return
    did "Mirror list refreshed (previous one saved as $list.bak)"
}

step_update() {
    if (( DRY_RUN )); then
        local repo aur
        repo=$(checkupdates 2>/dev/null || true)
        aur=""
        [[ "$HELPER" != pacman ]] && aur=$("$HELPER" -Qua 2>/dev/null || true)
        info "Repo updates: $(grep -c . <<<"$repo" || true), AUR updates: $(grep -c . <<<"$aur" || true)"
        [[ -n "$repo$aur" ]] && printf '%s%s%s\n' "$DIM" "$(printf '%s\n%s' "$repo" "$aur" | sed '/^$/d')" "$NC"
        run "${UPDATE_CMD[@]}" || return
        return 0
    fi
    run "${UPDATE_CMD[@]}" || return
    did "System updated with $HELPER"
}

step_flatpak() {
    have flatpak || { info "Flatpak not installed"; RESULT[flatpak]="skipped"; return 0; }
    run flatpak update -y --noninteractive || return
    run flatpak uninstall -y --unused --noninteractive || return
    did "Flatpak apps updated and unused runtimes removed"
}

step_pacnew() {
    local files
    files=$(pacdiff -o 2>/dev/null || true)
    if [[ -z "$files" ]]; then
        ok "No .pacnew/.pacsave files waiting"
        return 0
    fi
    warn "Config files that need merging (pacman set these aside during updates):"
    printf '%s%s%s\n' "$DIM" "$files" "$NC"
    info "Review them with: sudo DIFFPROG='diff -u' pacdiff   (or set DIFFPROG=meld / vimdiff)"
    RESULT[pacnew]="warning"
}

step_pkgcache() {
    local dir=/var/cache/pacman/pkg before after
    if (( DRY_RUN )); then
        # paccache's own dry run reports what it would remove.
        info "Old versions: $(paccache -dk"$KEEP_PKGS" 2>&1 | tail -n1 | sed 's/^==> //')"
        info "Uninstalled packages: $(paccache -duk0 2>&1 | tail -n1 | sed 's/^==> //')"
        return 0
    fi
    before=$(size_of "$dir")
    run sudo paccache -rk"$KEEP_PKGS" || return   # keep the newest N versions of installed packages
    run sudo paccache -ruk0 || return   # remove all versions of uninstalled packages
    after=$(size_of "$dir")
    add_freed $(( before - after ))
    ok "Pacman cache cleaned: freed $(human $(( before - after ))) ($(human "$after") left)"
}

# Packages the AUR helper built: keep the newest one of each, drop uninstalled ones.
step_aurcache() {
    local dirs=() d
    for d in "$HOME/.cache/paru/clone" "$HOME/.cache/yay"; do
        [[ -d "$d" ]] && dirs+=("$d")
    done
    if (( ${#dirs[@]} == 0 )); then
        info "No AUR build cache found"
        RESULT[aurcache]="skipped"
        return 0
    fi
    local cachedirs=() before after
    while IFS= read -r -d '' d; do cachedirs+=(-c "$d"); done \
        < <(find "${dirs[@]}" -mindepth 1 -maxdepth 1 -type d -print0)
    (( ${#cachedirs[@]} )) || { ok "AUR build cache is empty"; return 0; }
    if (( DRY_RUN )); then
        info "Older builds: $(paccache -dk1 "${cachedirs[@]}" 2>&1 | tail -n1 | sed 's/^==> //')"
        info "Uninstalled: $(paccache -duk0 "${cachedirs[@]}" 2>&1 | tail -n1 | sed 's/^==> //')"
        return 0
    fi
    before=$(size_of "${dirs[@]}")
    run paccache -q -rk1 "${cachedirs[@]}" || return
    run paccache -q -ruk0 "${cachedirs[@]}" || return
    after=$(size_of "${dirs[@]}")
    add_freed $(( before - after ))
    ok "AUR build cache cleaned: freed $(human $(( before - after )))"
}

step_orphans() {
    local orphans
    orphans=$(pacman -Qdtq || true)
    if [[ -z "$orphans" ]]; then
        ok "No orphan packages"
        return 0
    fi
    warn "Orphan packages (installed as dependencies, no longer needed by anything):"
    printf '%s%s%s\n' "$DIM" "$(tr '\n' ' ' <<<"$orphans")" "$NC"
    if confirm "Remove these $(wc -l <<<"$orphans") packages?"; then
        # shellcheck disable=SC2086  # one package name per word is intended
        run sudo pacman -Rns --noconfirm $orphans || return
        did "Orphan packages removed"
    else
        info "Kept orphan packages"
        RESULT[orphans]="skipped"
    fi
}

step_homecache() {
    local cache="$HOME/.cache" before after
    [[ -d "$cache" ]] || { info "No ~/.cache"; return 0; }
    before=$(size_of "$cache")
    if (( DEEP_CACHE )); then
        warn "This deletes everything in ~/.cache, including caches open apps are using."
        confirm "Close your browser and other apps, then continue?" || { RESULT[homecache]="skipped"; return 0; }
        run find "$cache" -mindepth 1 -delete || return
    else
        # Old files only. AUR build caches are handled by the aurcache step.
        local count
        count=$(find "$cache" \( -path "$cache/paru" -o -path "$cache/yay" \) -prune -o \
                -type f -atime +"$CACHE_DAYS" -mtime +"$CACHE_DAYS" -print 2>/dev/null | wc -l)
        local old_bytes
        old_bytes=$(find "$cache" \( -path "$cache/paru" -o -path "$cache/yay" \) -prune -o \
                    -type f -atime +"$CACHE_DAYS" -mtime +"$CACHE_DAYS" -printf '%s\n' 2>/dev/null \
                    | awk '{s+=$1} END {print s+0}')
        # shellcheck disable=SC2088  # "~" is display text here
        info "$count files in ~/.cache unused for over $CACHE_DAYS days ($(human "$old_bytes"))"
        if (( count )); then
            run find "$cache" \( -path "$cache/paru" -o -path "$cache/yay" \) -prune -o \
                -type f -atime +"$CACHE_DAYS" -mtime +"$CACHE_DAYS" -delete || return
            run find "$cache" -mindepth 1 -type d -empty -delete || return
        fi
    fi
    (( DRY_RUN )) && return 0
    after=$(size_of "$cache")
    add_freed $(( before - after ))
    # shellcheck disable=SC2088  # "~" is display text here
    ok "~/.cache cleaned: freed $(human $(( before - after )))"
}

step_journal() {
    run sudo journalctl --vacuum-time="${JOURNAL_DAYS}d" || return
    did "Journal trimmed to the last $JOURNAL_DAYS days"
}

step_services() {
    local sys user
    sys=$(systemctl --failed --no-legend --plain 2>/dev/null | awk '{print $1}' || true)
    user=$(systemctl --user --failed --no-legend --plain 2>/dev/null | awk '{print $1}' || true)
    if [[ -z "$sys$user" ]]; then
        ok "No failed systemd services"
        return 0
    fi
    [[ -n "$sys" ]] && warn "Failed system services: $(tr '\n' ' ' <<<"$sys")"
    [[ -n "$user" ]] && warn "Failed user services: $(tr '\n' ' ' <<<"$user")"
    info "Details: systemctl status <name>   or   journalctl -u <name> -b"
    RESULT[services]="warning"
}

step_reboot() {
    # After a kernel update, the running kernel's modules are gone from disk.
    if [[ ! -d "/usr/lib/modules/$(uname -r)" ]]; then
        warn "The kernel was updated; reboot to start using it (until then, new USB devices and modules may not load)"
        REBOOT_NEEDED=1
        RESULT[reboot]="warning"
    else
        ok "No reboot needed for the kernel"
    fi
}

# ---------------------------------------------------------------------------
# Main
# ---------------------------------------------------------------------------
main() {
    parse_args "$@"

    if (( EUID == 0 )); then
        err "Run this as your normal user, not root or sudo; it asks for sudo when needed."
        exit 1
    fi

    mkdir -p "$STATE_DIR"
    log "---- Archtuneup $VERSION started (dry-run=$DRY_RUN, yes=$ASSUME_YES, skip=${SKIP//,/ })"

    local title="Arch System Maintenance"
    (( DRY_RUN )) && title+=" (dry run)"
    print_box "$title" "$BLUE" "$CYAN"

    section "Checking requirements"
    local missing=()
    for c in pacman sudo paccache pacdiff checkupdates journalctl curl python3; do
        have "$c" || missing+=("$c")
    done
    if (( ${#missing[@]} )); then
        err "Missing: ${missing[*]} (paccache, pacdiff, checkupdates: sudo pacman -S pacman-contrib)"
        exit 1
    fi
    if have paru; then HELPER=paru; UPDATE_CMD=(paru -Syu)
    elif have yay; then HELPER=yay; UPDATE_CMD=(yay -Syu)
    else HELPER=pacman; UPDATE_CMD=(sudo pacman -Syu)
        info "No AUR helper found; updating official packages with pacman only"
    fi
    ok "All required tools found (updates via $HELPER)"

    if (( ! DRY_RUN )); then
        info "Asking for your sudo password once for the steps that need it"
        sudo -v || { err "sudo is required"; exit 1; }
        # Keep the sudo timestamp fresh during long updates; stops when we exit.
        ( while kill -0 "$$" 2>/dev/null; do sudo -n -v 2>/dev/null; sleep 50; done ) &
        SUDO_KEEPALIVE_PID=$!
    fi

    step news      "Arch news"
    step snapshots "Snapshots"
    step mirrors   "Mirror list"
    step update    "System update"
    step flatpak   "Flatpak"
    step pacnew    "Config files to merge"
    step pkgcache  "Pacman cache"
    step aurcache  "AUR build cache"
    step orphans   "Orphan packages"
    step homecache "Home cache"
    step journal   "System journal"
    step services  "Failed services"
    step reboot    "Reboot check"

    section "Summary"
    local s failed=0 color
    for s in $STEPS; do
        case "${RESULT[$s]:-skipped}" in
            ok) color=$GREEN ;; warning) color=$YELLOW ;; failed) color=$RED; failed=1 ;; *) color=$DIM ;;
        esac
        printf '  %-10s %s%s%s\n' "$s" "$color" "${RESULT[$s]:-skipped}" "$NC"
    done
    (( DRY_RUN )) || info "Space freed: $(human "$TOTAL_FREED")"
    (( REBOOT_NEEDED )) && warn "Reboot recommended"
    info "Log: $LOG_FILE"

    if (( failed )); then
        print_box "Maintenance finished with errors" "$RED" "$YELLOW"
        exit 1
    fi
    print_box "Maintenance completed$( (( DRY_RUN )) && echo ' (dry run, nothing changed)')" "$BLUE" "$GREEN"
}

main "$@"
