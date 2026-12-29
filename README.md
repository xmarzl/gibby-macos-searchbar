<div align="center">

<img src="Resources/Logo.png" width="128" alt="gibby logo">

# gibby

**G**lobal **I**ndex **B**ar, **B**uilt for **Y**ou.

A fast, keyboard-first search bar for macOS.<br>
Press <kbd>⌥</kbd> <kbd>Space</kbd>, type, hit <kbd>Return</kbd>.

[![macOS 14+](https://img.shields.io/badge/macOS-14%2B-000000?logo=apple&logoColor=white)](#install)
[![Swift 6](https://img.shields.io/badge/Swift-6-F05138?logo=swift&logoColor=white)](Package.swift)
[![Version 0.16.1](https://img.shields.io/badge/version-0.16.1-2ea44f)](releases/0.16.1)
[![License: PolyForm Noncommercial / Internal Use](https://img.shields.io/badge/license-PolyForm%20Noncommercial%20%2F%20Internal%20Use-blue)](LICENSE.md)

[See it in action](#see-it-in-action) · [Features](#features) · [Install](#install) · [Shortcuts](#keyboard-shortcuts) · [Settings](#settings) · [Privacy](#privacy) · [Security](#security) · [Build](#build-from-source)

<br>

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/media/hero-dark.gif">
  <img src="docs/media/hero-light.gif" width="860" alt="Animation: the gibby search bar opens, s, sa, saf is typed and the results narrow down to Safari">
</picture>
<br><sub><a href="docs/media/hero.mp4">▶ Watch the video (MP4)</a></sub>
<br><sub><a href="docs/media/gibby-tour.mp4">▶ The whole tour in 90 seconds (MP4)</a></sub>

</div>

## What is gibby?

gibby lives in your menu bar, not in the Dock. One hotkey opens a bar in the middle of the screen. Type a few letters and gibby finds apps, contacts, mails, passwords, files and web searches, does math, looks up words, pastes from your clipboard history, runs scripts and controls your Mac. Everything stays on your Mac.

Every animation on this page is rendered from gibby's own interface code with made-up demo data, in light and dark (whatever your GitHub theme is).

## See it in action

### Calculator

Type math right away: `12*7+3`. Start with `=` for functions and constants: `sqrt`, `sin`, `cos`, `tan` (radians), `log` (base 10), `log2`, `ln`, `exp`, `abs`, `round`, `floor`, `ceil`, `trunc`, `dtor` and `rtod` (degrees and radians), `pi`, `e`. The result shows while you type, <kbd>Return</kbd> copies it.

<div align="center">

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/media/calculator-dark.gif">
  <img src="docs/media/calculator-light.gif" width="860" alt="Animation: 12*7+3 gives 87, then = sqrt(144), = 2^10, = sin(pi/2), = round(pi*100)/100, = cos(dtor(60)), = log2(1024), = rtod(pi) and = (12*7)/3 + 2^4, each result copied with Return">
</picture>
<br><sub><a href="docs/media/calculator.mp4">▶ Watch the video (MP4)</a></sub>

</div>

## Features

### Web search and keywords

`wiki swift`, `maps berlin`, `duck`, `google`, `amazon`, `youtube`. Add your own searches and bookmarks. If nothing matches, gibby offers your default search engine. A keyword alone plus <kbd>Return</kbd> completes it, so you can type the search right after.

<div align="center">

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/media/web-search-dark.gif">
  <img src="docs/media/web-search-light.gif" width="860" alt="Animation: wiki swift searches Wikipedia, maps berlin searches Apple Maps, duck completes to DuckDuckGo and searches macos tips">
</picture>
<br><sub><a href="docs/media/web-search.mp4">▶ Watch the video (MP4)</a></sub>

</div>

### Clipboard history

`clip` or <kbd>⌥</kbd> <kbd>⌘</kbd> <kbd>V</kbd>: text, images and files you copied, newest first. <kbd>Return</kbd> pastes into the previous app, <kbd>⌘</kbd> <kbd>Return</kbd> only copies. Off until you turn it on.

<div align="center">

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/media/clipboard-dark.gif">
  <img src="docs/media/clipboard-light.gif" width="860" alt="Animation: clip lists five copied entries, the selection moves to a link and Return pastes it">
</picture>
<br><sub><a href="docs/media/clipboard.mp4">▶ Watch the video (MP4)</a></sub>

</div>

### Snippets

`snip` or a snippet's own keyword inserts text, with `{date}`, `{time}`, `{clipboard}` and `{cursor}` placeholders.

<div align="center">

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/media/snippets-dark.gif">
  <img src="docs/media/snippets-light.gif" width="860" alt="Animation: snip lists four snippets, snip meet narrows it down to Meeting reply">
</picture>
<br><sub><a href="docs/media/snippets.mp4">▶ Watch the video (MP4)</a></sub>

</div>

### Workflows

A keyword runs a script (zsh, AppleScript, Python 3, JavaScript). Output as notification, clipboard, paste, result list or sections (JSON). The bundled example `uuid` (Generate UUID, off until you turn it on) copies a fresh UUID, which then also shows up in your clipboard history.

<div align="center">

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/media/workflows-dark.gif">
  <img src="docs/media/workflows-light.gif" width="860" alt="Animation: uuid runs the Generate UUID workflow, then clip shows the new UUID at the top">
</picture>
<br><sub><a href="docs/media/workflows.mp4">▶ Watch the video (MP4)</a></sub>

</div>

### Universal Actions

<kbd>⌘</kbd> <kbd>→</kbd> on a result: open, open with, reveal, copy path, Quick Look, trash; copy, paste, search, change case, save as snippet, show large; plus your workflows.

<div align="center">

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/media/actions-dark.gif">
  <img src="docs/media/actions-light.gif" width="860" alt="Animation: safari, then Command-Right lists the actions for Safari and the selection moves to Show in Finder">
</picture>
<br><sub><a href="docs/media/actions.mp4">▶ Watch the video (MP4)</a></sub>

</div>

### Contacts

`anna`, `contact anna@`, `contact 0170`: names and companies in the normal search, the keyword also searches email and phone. <kbd>Return</kbd> opens the contact, <kbd>⌘</kbd> <kbd>→</kbd>: email, call, message, Maps, copy. Off until you turn it on.

<div align="center">

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/media/contacts-dark.gif">
  <img src="docs/media/contacts-light.gif" width="860" alt="Animation: contact anna finds two example contacts, Command-Right shows email, call, message, Maps and copy actions">
</picture>
<br><sub><a href="docs/media/contacts.mp4">▶ Watch the video (MP4)</a></sub>

</div>

### Music

`music`, `music next`, `music jazz`: current track, play/pause, next, previous, volume, love, and search in your library. <kbd>Return</kbd> plays.

<div align="center">

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/media/music-dark.gif">
  <img src="docs/media/music-light.gif" width="860" alt="Animation: music shows the current track and the commands, music jazz finds a playlist, an album and songs">
</picture>
<br><sub><a href="docs/media/music.mp4">▶ Watch the video (MP4)</a></sub>

</div>

### Passwords

`pass`, `pass mail`: 1Password (`op`) and Bitwarden/Vaultwarden (`bw`) through their official command line tools. <kbd>Return</kbd> copies the password, <kbd>⌘</kbd> <kbd>Return</kbd> the username, it is cleared from the clipboard after 30 seconds. Off until you turn it on.

<div align="center">

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/media/passwords-dark.gif">
  <img src="docs/media/passwords-light.gif" width="860" alt="Animation: pass lists four made-up entries, pass mail narrows them down, Return copies the password and the bar says it clears in 30 s">
</picture>
<br><sub><a href="docs/media/passwords.mp4">▶ Watch the video (MP4)</a></sub>

</div>

### Mail

`mail invoice`, `mail anna@`: messages from Apple Mail, matched by subject, sender and content, newest first. gibby reads the Apple Mail files directly, read-only, without Spotlight. Off until you turn it on. Settings, Mail: Maximum search time (default 3 s) and Maximum results (default 20).

<div align="center">

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/media/mail-dark.gif">
  <img src="docs/media/mail-light.gif" width="860" alt="Animation: mail invoice finds five example messages, newest first">
</picture>
<br><sub><a href="docs/media/mail.mp4">▶ Watch the video (MP4)</a></sub>

</div>

### SSH

`ssh` lists your saved hosts, `ssh anna@example.com` connects to any address. Opens in your terminal of choice. gibby stores no SSH passwords: log in with an SSH key or type the password in the terminal.

<div align="center">

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/media/ssh-dark.gif">
  <img src="docs/media/ssh-light.gif" width="860" alt="Animation: ssh lists three saved hosts, ssh anna@example.com offers to connect to that address">
</picture>
<br><sub><a href="docs/media/ssh.mp4">▶ Watch the video (MP4)</a></sub>

</div>

### System commands

`lock`, `sleep`, `trash`, `volup`, `kill`, `hide` and more. `kill` and `hide` list the running apps. Risky ones like `restart` or `emptytrash` ask you to press <kbd>Return</kbd> again.

<div align="center">

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/media/system-dark.gif">
  <img src="docs/media/system-light.gif" width="860" alt="Animation: kill and hide list running apps, sleep shows Sleep and Turn Off Displays">
</picture>
<br><sub><a href="docs/media/system.mp4">▶ Watch the video (MP4)</a></sub>

</div>

### Large Type

<kbd>⌘</kbd> <kbd>L</kbd> on a result shows it full screen: a calculator result, a snippet, a definition, a contact with its phone numbers. Any key closes it. Never for passwords.

<div align="center">

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/media/large-type-dark.gif">
  <img src="docs/media/large-type-light.gif" width="860" alt="Animation: anna finds a contact, Command-L shows the name and phone number full screen">
</picture>
<br><sub><a href="docs/media/large-type.mp4">▶ Watch the video (MP4)</a></sub>

</div>

### Dictionary

`define serendipity`: the definition from the dictionaries built into macOS, offline. <kbd>Return</kbd> opens the word in Dictionary, <kbd>⌘</kbd> <kbd>C</kbd> copies the definition.

<div align="center">

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/media/dictionary-dark.gif">
  <img src="docs/media/dictionary-light.gif" width="860" alt="Animation: define serendipity shows a short definition">
</picture>
<br><sub><a href="docs/media/dictionary.mp4">▶ Watch the video (MP4)</a></sub>

</div>

### DeepL

`deepl guten Tag`: the translation from DeepL in your default target language (Settings, Translation; German by default). `deepl en: guten Tag` picks the target language for this one call. The row shows the translation and "DeepL, DE→EN-US"; <kbd>Return</kbd> copies it, <kbd>⌘</kbd> <kbd>→</kbd> pastes it into the previous app or shows it large. Off until you turn it on and paste your own API key from your DeepL account (kept only in the keychain; keys ending in `:fx` use the Free API).

### Sections from your own scripts

A workflow with the output Sections (JSON) prints `{"sections":[{"title":"Verbs","items":["jump","bounce"]}]}`; gibby shows one row per section: the entries comma-separated, the section name small below. <kbd>Return</kbd> copies the row, <kbd>⌘</kbd> <kbd>→</kbd> copies all, a single entry or opens the optional `"url"` in your browser. Output over 64 KB, more than 20 sections or more than 50 entries in a section is rejected with a message.

### Search history

<kbd>↑</kbd> brings back what you ran before, newest first; <kbd>↓</kbd> goes back to your own input. Clipboard and password searches are never kept. Turn it off under Settings > Advanced.

<div align="center">

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/media/history-dark.gif">
  <img src="docs/media/history-light.gif" width="860" alt="Animation: the arrow up key steps through = sqrt(144), mail invoice and wiki swift">
</picture>
<br><sub><a href="docs/media/history.mp4">▶ Watch the video (MP4)</a></sub>

</div>

**More:** `safari` launches an app under the name Finder shows. `open reports` opens files and folders, `find invoice` reveals them in Finder, `in quarterly plan` searches file contents, `tags red` searches Finder tags. Results you pick rise to the top for the same input; optional suggestions when the bar is empty. `?` lists every active keyword.

### Everything at a glance

| Input | Result |
|---|---|
| `safari` | Launch an app |
| `12*7+3`, `= sqrt(144)`, `= sin(pi/2)` | Calculator, Return copies the result |
| `open reports` | Open files and folders (a leading space or `'` works too) |
| `find invoice` | Reveal in Finder |
| `in quarterly plan` | Full-text search in file contents |
| `tags red` | Search by Finder tag |
| `lock`, `sleep`, `kill`, `trash`, `volup` | System commands (some ask for confirmation) |
| `wiki swift`, `maps berlin` | Web searches (keywords are configurable) |
| `example.org` | Open a URL |
| `clip`, `clip invoice`, **Option+Cmd+V** | Clipboard history: text, images, files. Return pastes into the previous app, Cmd+Return only copies |
| `snip`, a snippet keyword | Insert text snippets with `{date}`, `{time}`, `{clipboard}`, `{cursor}` |
| `uuid`, `lower Hello`, your own keywords | Workflows: keyword runs a script (zsh, AppleScript, Python 3, JavaScript), output as notification, clipboard, paste or result list |
| **Cmd+Right** on a result | Universal Actions: open with, reveal, copy path, Quick Look, trash; copy, paste, search, change case, save as snippet; plus your workflows |
| `anna`, `contact anna@`, `contact 0170` | Contacts: names and companies in the normal search, the keyword also searches email and phone. Return opens the contact, Cmd+Right: email, call, message, Maps, copy |
| `mail invoice`, `mail anna@` | Mail: messages from Apple Mail, read straight from its mail files (no Spotlight), words match subject, sender (name and address) and content, newest first. Each search runs at most 3 s and finds up to 20 messages (Settings, Mail: Maximum search time 1–60 s, Maximum results 5–200); if time runs out it tells you how far back it searched. Return opens the message in Mail (without a Message-ID it reveals the file), Cmd+Return reveals it in Finder, Cmd+Right: copy subject, copy sender |
| `music`, `music next`, `music jazz` | Music: current track, play/pause, next, previous, volume, love; with text it searches songs, albums and playlists in your library, Return plays |
| `pass`, `pass mail` | Passwords from 1Password (`op`) and Bitwarden/Vaultwarden (`bw`): Return copies the password, Cmd+Return the username, Cmd+Right: username, password, one-time code, website |
| `ssh`, `ssh user@host:port` | SSH: saved hosts and free addresses, opened in your default terminal |
| `define serendipity` | Dictionary: the definition from the macOS dictionaries, Return opens it in Dictionary, Cmd+C copies it |
| `deepl guten Tag`, `deepl en: guten Tag` | DeepL (off by default, your own API key): translation into the default or the given target language, Return copies it, Cmd+Right: paste, show large |
| **Cmd+L** on a result | Large Type: show the result full screen |
| **Up** in the bar | Search history: what you ran before, newest first |
| `gibby`, `gibby appearance` | Open the settings, or a settings page |
| `?` | List all active keywords |

If nothing matches, gibby offers your default web search (DuckDuckGo unless you pick another).

All system commands: `screensaver`, `trash`, `emptytrash`, `logout`, `sleep`, `sleepdisplays`, `lock`, `restart`, `shutdown`, `hide`, `kill`, `kill-with-force`, `quitall`, `volup`, `voldown`, `mute`, plus `eject` and `ejectall` (off by default). `emptytrash`, `logout`, `restart`, `shutdown`, `kill-with-force` and `quitall` ask for confirmation. Every keyword can be changed or turned off.

## Install

### Download

1. Get the latest zip from [`releases/0.16.1/`](releases/0.16.1): `gibby-0.16.1.zip` and `gibby-0.16.1.zip.sha256`.
2. Optional: check it with `shasum -a 256 -c gibby-0.16.1.zip.sha256`.
3. Unzip and move `gibby.app` to `~/Applications` (or any folder you can write to, so gibby can update itself).
4. Open it. gibby is not notarized: if macOS refuses to open it, allow it under System Settings > Privacy & Security.
5. The setup assistant asks whether gibby should start at login (on by default, you can turn it off).

### Setup assistant

On first launch (once after installing, and once after updating from an older version) gibby asks whether it should start at login and shows which permissions are missing, taking you to the right place in System Settings. After that it only appears when a permission is missing. Full Disk Access finds all files and mails, Accessibility locks the Mac and pastes, Automation empties the trash, logs out and restarts, Music is optional. Start at login takes effect right away; the same switch is under Settings > General and Settings > About, where the status line shows Active, Off, Not found or that approval is needed in System Settings > General > Login Items (with a button to open it). You can reopen the assistant from the menu bar icon or from Settings > About.

<div align="center">

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/media/setup-dark.gif">
  <img src="docs/media/setup-light.gif" width="560" alt="Animation: the setup assistant Hi, I'm Gibby, permissions turn to Granted one by one, then Done">
</picture>
<br><sub><a href="docs/media/setup.mp4">▶ Watch the video (MP4)</a></sub>

</div>

### Updates

- gibby checks `VERSION` in this repository at launch and every 6 hours, downloads the matching zip and verifies the SHA-256, the bundle and its signature. Any error leaves the old version untouched.
- gibby asks before installing: the search bar shows "Update X is ready – Return installs, Esc later", Settings > About has Install now, and the menu bar icon has Install update X. After you agree, gibby replaces itself once the search bar is closed and restarts. Later does nothing; a download you have not approved is discarded after 24 hours and fetched again on the next check.
- Settings > About > Permissions > Install updates without asking (off by default) installs updates silently once the search bar is closed. This also applies to existing installs: updating no longer happens silently unless you turn it on.
- Turn checking off under Settings > General, or check by hand under Settings > About.
- `VERSION` holds the current version.
- Each release lives in `releases/<version>/` as `gibby-<version>.zip` plus `gibby-<version>.zip.sha256`.
- gibby compares `VERSION` with its own version and verifies the SHA-256 before installing.
- Create a release with `./scripts/release.sh X.Y.Z`.

## Keyboard shortcuts

| Keys | In the search bar |
|---|---|
| <kbd>⌥</kbd> <kbd>Space</kbd> | Open or close the bar on the current space (change it under Settings > General). Input you did not run is back, selected, so typing replaces it |
| <kbd>⌥</kbd> <kbd>⌘</kbd> <kbd>V</kbd> | Open the clipboard history (when it is on) |
| <kbd>Return</kbd> | Open, run, paste or copy the selected result |
| <kbd>⌘</kbd> <kbd>Return</kbd> | Reveal in Finder (apps, files, mails), copy without pasting (clipboard, snippets), copy the username (passwords) |
| <kbd>⌘</kbd> <kbd>1</kbd> … <kbd>9</kbd> | Run result 1 to 9 |
| <kbd>↑</kbd> <kbd>↓</kbd> | Move the selection |
| <kbd>↑</kbd> on the first result | Search history: older input; <kbd>↓</kbd> back to newer |
| <kbd>Tab</kbd> | Complete a keyword or folder path |
| <kbd>Space</kbd> after <kbd>↑</kbd> <kbd>↓</kbd> | Take over the selected keyword |
| <kbd>⌘</kbd> <kbd>→</kbd>, or <kbd>→</kbd> at the end of the input | Universal Actions for the selected result |
| <kbd>←</kbd> at the start of the input | Back from the actions |
| <kbd>⌘</kbd> <kbd>L</kbd> | Large Type for the selected result |
| <kbd>⌘</kbd> <kbd>C</kbd> | Copy the definition (dictionary result, nothing selected in the input) |
| <kbd>⌘</kbd> <kbd>⌫</kbd> | Delete the selected clipboard entry |
| <kbd>Esc</kbd> | Back from the actions, otherwise close the bar |

## Settings

Type `gibby` or use the menu bar icon (<kbd>⌘</kbd> <kbd>,</kbd> in its menu). Every feature can be switched on or off, every keyword renamed. Themes: light, dark, high contrast, color blind friendly (blue/orange) or large text, or every color and size in your own `theme.json`. English and German, following your system language. The footer shows the version.

<div align="center">

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/media/settings-dark.gif">
  <img src="docs/media/settings-light.gif" width="860" alt="Animation: the settings window, clicking through Overview, General, Features, Appearance with the Light and Dark themes, Mail, Passwords and About with all permissions granted">
</picture>
<br><sub><a href="docs/media/settings.mp4">▶ Watch the video (MP4)</a></sub>

</div>

## Privacy

<img src="Resources/Logo.png" width="28" height="28" align="absmiddle" alt=""> gibby has no telemetry, no analytics and no account. It only goes online for:

- **Updates**: `VERSION` and the release zip from this repository on `raw.githubusercontent.com`. Can be turned off. Installing waits for your consent unless you turn on Install updates without asking.
- **Favicons**: for web searches, bookmarks and URLs, `favicon.ico` or `apple-touch-icon.png` straight from that site, cached in `~/Library/Application Support/gibby/icons/`. No third-party icon service.
- **DeepL (only when turned on)**: the text you type and the target language go to DeepL. Only the text after the `deepl` keyword, at least 2 characters, 400 ms after you stop typing; never your clipboard, never input after the password or clipboard keyword. Your API key stays in the keychain (`gibby.deepl`), never in `config.json` or logs. Translations stay in memory only and are never learned or kept in the search history.

Web searches and URLs open in your browser. The password manager CLIs and your own workflow scripts do their own networking. Settings, learned results, the search history and the clipboard history live in `~/Library/Application Support/gibby/`. Learning keeps which result you picked for which input, for 180 days and up to 50 MB by default; turn it off or clear it under Settings > Advanced.

The clipboard history is off until you turn it on (Settings, Features, Clipboard). It never stores content marked as concealed or transient by password managers, nor copies from excluded apps (Keychain Access and Passwords by default). It keeps up to 500 entries for 30 days by default. Pasting needs the Accessibility permission, otherwise gibby only copies.

Contacts are off until you turn them on (Settings, Contacts) and grant access in the setup assistant. gibby keeps the index in memory only and updates it when your address book changes. Music control is on by default and only queries the Music app while it is running and gibby has the Automation permission for Music; without it the bar shows "Allow Music".

Mail search is off until you turn it on (Settings, Mail) and only runs after the keyword, never in the normal search. It needs Full Disk Access; without it there are no mail results. It does not use Spotlight: each search reads the Apple Mail files (`.emlx` in `~/Library/Mail`) in place, read-only. Nothing is copied, extracted, indexed or cached; the file list and headers only live for the running search. Results stay in memory only, never on disk or in logs, and gibby never learns them.

Passwords are off until you turn them on (Settings, Passwords). gibby talks to the official command line tools only: 1Password CLI `op` with the desktop app integration (Settings > Developer in 1Password, 1Password asks for Touch ID itself) and Bitwarden CLI `bw` (set your server, e.g. Vaultwarden, and log in with `bw config server` and `bw login` yourself). gibby looks in `/opt/homebrew/bin` and `/usr/local/bin`, or uses the path you set. For Bitwarden the bar shows "Unlock Bitwarden"; Return opens a secure field, the master password goes to `bw unlock` through a pipe (never on disk, in arguments or in the environment), and the session stays in memory only. It locks after 5 minutes idle (adjustable), when the screen locks and when gibby quits. The item list (title, username, URLs) stays in memory for at most 10 minutes, never on disk or in logs; passwords are fetched only when you copy them. Copied values are marked as concealed (your clipboard history skips them) and cleared after 30 seconds if the clipboard still holds them. gibby never pastes a password and never learns password results.

Workflows live in `~/Library/Application Support/gibby/workflows/` (one folder per workflow, `workflow.json` plus `script`, private permissions). The three bundled examples are off until you turn them on (Settings, Workflows). The argument is passed as a separate argv entry and in `GIBBY_QUERY`, never inserted into the script. Packages (`.gibbyworkflow`, a zip with `workflow.json` and `script`) are only imported after you review the script and click Import.

## Security

- The app is signed with the Hardened Runtime; entitlements are limited to Apple Events and Contacts.
- Updates install only when the new app carries the same signature as the running one, and only after you agree (or with Install updates without asking on). The bundle is checked again right before it replaces the app. Ad-hoc signed builds do not update themselves.
- gibby stores no SSH passwords and never types them; the terminal runs plain `ssh` with your own SSH settings.
- Bitwarden: while the vault is unlocked, the session key is passed to each `bw` call and can be read by processes running under your own account. Keep the auto-lock short.

## Build from source

Requirements: macOS 14 or later, Swift 6 (Xcode Command Line Tools).

```
git clone https://github.com/xmarzl/gibby-macos-searchbar.git
cd gibby-macos-searchbar
./scripts/install.sh
```

The script builds the app and installs it to `~/Applications`.

Other scripts:

- `swift build -c release` builds the Swift package.
- `./scripts/build-app.sh` builds `build/gibby.app` with the version from `VERSION` and signs it (with a local `gibby Signing` certificate if present, otherwise ad hoc).
- `./scripts/release.sh X.Y.Z` writes `VERSION`, builds the app and creates the release zip and checksum.
- `./scripts/render-media.sh` renders the animations on this page into `docs/media/` (offscreen from the interface code, made-up demo data only). `./scripts/check-readme.sh` checks every link and image of this README and the size of `docs/media/`.

Developer notes (in German): [docs/README.md](docs/README.md).

## License

Source-available, free for noncommercial use (PolyForm Noncommercial 1.0.0) or for internal use (PolyForm Internal Use 1.0.0). Selling or redistributing gibby commercially is not permitted. See [LICENSE.md](LICENSE.md).

<div align="center">

<img src="Resources/Logo.png" width="48" alt="">

Free software but happy for donations!

</div>
