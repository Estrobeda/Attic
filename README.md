# Attic

A native macOS app (SwiftUI, macOS 14 or later) that lists installed apps and command-line tools by size
and last use, makes removing unused ones easy, and finds leftover folders from software you already removed.

## Build and run

Needs Xcode or the Xcode Command Line Tools (`xcode-select --install`).

```bash
./build-app.sh
open "build/Attic.app"
```

Drag `build/Attic.app` to /Applications if you want to keep it.
For a quick try without building the .app: `swift run`.

## What it looks at

| List | Where it looks | Last used comes from |
|---|---|---|
| Applications | /Applications, ~/Applications and one level of subfolders; Homebrew casks | macOS's "last opened" record (Spotlight `kMDItemLastUsedDate`) |
| Command-line tools | Homebrew formulae, global npm packages, pipx, `cargo install`, and loose programs in /usr/local/bin, /opt/homebrew/bin, ~/.local/bin, ~/bin | the later of: last time typed in zsh (`~/.zsh_history`, needs timestamps) and the program file's access time |
| Leftovers | ~/Library: Application Support, Caches, Preferences, Saved Application State, Logs, HTTPStorages, WebKit, LaunchAgents; known hidden tool folders in your home (.gradle, .m2, .docker, …) | the folder's modification date |

Each app's size includes its own settings, caches and data in ~/Library (matched by app ID or exact name).

## How removing works

Nothing is removed without the confirmation sheet.

- **Apps and leftovers** go to the Trash. **Undo** in the bottom bar puts them back; so does the Trash.
- Apps that are open are quit first.
- **Homebrew, npm, pipx and Cargo** items are removed with their own command
  (`brew uninstall …`, `npm uninstall -g …`, …). The sheet shows the exact commands. These can't be undone, only reinstalled.
- **Keep settings and data** leaves an app's Library files in place.
- Protected, never offered: apps that ship with macOS, Homebrew formulae other formulae need, npm and corepack.
- Folders that can hold keys (.ssh, .aws, .kube, .gnupg) are never suggested as leftovers.

## Leftover labels

- **Safe to remove**: caches, logs and saved window state of something that isn't installed.
- **Owner removed**: named after an app ID when nothing from that developer is installed, a login item that
  starts a program that's gone, or a known tool folder whose tool is gone.
- **Check first**: doesn't match anything installed, but the match is a guess. Look inside first.

## Known limits (v0.1)

- ~/Library/Containers and Group Containers aren't read: macOS asks for permission for every app's container
  unless Attic has Full Disk Access.
- Global `pip` packages, gem, nvm and pyenv versions aren't listed yet.
- File access times are only a hint: backup and indexing tools can touch files too.
- zsh only records when a command ran if `EXTENDED_HISTORY` is on (Oh My Zsh turns it on).

## Download a built copy

Every push is built on GitHub (the **Build** action) and published as the **Latest build** release.
Download `Attic.zip` from the repository's Releases page and unzip it.

Downloaded builds are signed with Attic's own signing certificate (not an Apple one) and are not notarized.
Because every build has the same identity, macOS keeps the permissions you give Attic (Full Disk Access and so on)
when you update. Builds you make yourself with `./build-app.sh` are only ad-hoc signed, so each rebuild is a new app
to macOS and its permissions have to be granted again. Don't swap between the two kinds without expecting that.

Because it is not notarized, macOS blocks a download the first time with
"could not verify Attic is free of malware". To allow it, either:

- open **System Settings → Privacy & Security**, scroll down and click **Open Anyway** next to Attic, or
- in Terminal: `xattr -dr com.apple.quarantine /path/to/Attic.app`

Building it yourself with `./build-app.sh` avoids this, because macOS only checks downloaded apps.
