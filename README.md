# Archtuneup - Arch Linux System Maintenance

One command to update and tidy an Arch Linux system, with checks for the
things Arch expects you to handle yourself.

## What it does

| Step | What happens |
|---|---|
| `news` | Shows Arch news posted since your last full upgrade and asks before continuing, since some updates need manual steps |
| `snapshots` | Shows your latest snapper snapshots and whether snap-pac will snapshot this update |
| `mirrors` | *(only with `--mirrors`)* Refreshes the mirror list with reflector and backs up the old one |
| `update` | Updates everything with `paru`, `yay` or plain `pacman` |
| `flatpak` | Updates Flatpak apps and removes unused runtimes |
| `pacnew` | Lists `.pacnew`/`.pacsave` config files waiting to be merged |
| `pkgcache` | Keeps the 3 newest versions of each installed package in the pacman cache and removes uninstalled ones |
| `aurcache` | Keeps the newest build of each AUR package and removes builds of uninstalled ones |
| `orphans` | Lists orphan packages and asks before removing them |
| `homecache` | Deletes files in `~/.cache` unused for 30 days (or everything with `--deep-cache`) |
| `journal` | Trims the system journal to the last 7 days |
| `services` | Lists failed system and user services |
| `reboot` | Tells you if a kernel update needs a reboot |

At the end you get a summary of each step and how much space was freed. If
one step fails, the others still run, and the summary marks the one that failed.

## Requirements

- Arch Linux or an Arch-based distribution
- `pacman-contrib` (provides `paccache`, `pacdiff`, `checkupdates`)
- `curl` and `python3` (for the news check)
- Optional: `paru` or `yay`, `flatpak`, `snapper` with `snap-pac`, `reflector`

```bash
sudo pacman -S --needed pacman-contrib curl python
```

## Installation

```bash
git clone https://github.com/waarmachine/Archtuneup.git
cd Archtuneup
./archtuneup.sh --dry-run
```

## Usage

Run it as your **normal user**, not with `sudo`: AUR helpers refuse to run as
root. The script asks for your sudo password once, at the start, and uses it
only for the steps that need it.

```bash
./archtuneup.sh                     # full run, asks before removing anything
./archtuneup.sh --dry-run           # show what would happen, change nothing
./archtuneup.sh --yes               # don't ask this script's questions
./archtuneup.sh --skip orphans,homecache
./archtuneup.sh --mirrors           # also refresh the mirror list
```

### Options

| Option | Meaning |
|---|---|
| `-y`, `--yes` | Answer yes to this script's questions. pacman and your AUR helper still ask their own |
| `-n`, `--dry-run` | Show what would be done, with space estimates; change nothing |
| `--skip LIST` | Skip steps, comma-separated (names in the table above) |
| `--mirrors` | Refresh the mirror list with reflector |
| `--deep-cache` | Wipe all of `~/.cache` instead of only old files. Close your browser first |
| `--cache-days N` | Age in days for `~/.cache` cleanup (default 30) |
| `--keep N` | Package versions kept in the pacman cache (default 3) |
| `--journal-days N` | Days of journal kept (default 7) |
| `-h`, `--help` | Show help |
| `-V`, `--version` | Show version |

Set `NO_COLOR=1` for plain output.

## Log

Each run is logged to `~/.local/state/archtuneup/archtuneup.log`
(or `$XDG_STATE_HOME/archtuneup/`), including every command it ran.

## Safety notes

- Orphan removal always lists the packages and asks first (unless `--yes`).
  Orphans are often build tools left over from AUR builds, but check the list.
- The default `~/.cache` cleanup only removes files nobody has used for 30
  days. `--deep-cache` removes everything, which slows apps down until their
  caches rebuild.
- If the news step finds announcements, read them before saying yes. That's
  where Arch warns about updates that need manual steps.
