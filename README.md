<div align="center">

<img src="Resources/Logo.png" width="128" alt="gibby logo">

# gibby

**G**lobal **I**ndex **B**ar, **B**uilt for **Y**ou.

A fast, keyboard-first search bar for macOS.<br>
Press <kbd>⌥</kbd> <kbd>Space</kbd>, type, hit <kbd>Return</kbd>.

[![macOS 14+](https://img.shields.io/badge/macOS-14%2B-000000?logo=apple&logoColor=white)](#install)
[![Swift 6](https://img.shields.io/badge/Swift-6-F05138?logo=swift&logoColor=white)](Package.swift)
[![Version 0.13.5](https://img.shields.io/badge/version-0.13.5-2ea44f)](releases/0.13.5)
[![License: PolyForm Noncommercial / Internal Use](https://img.shields.io/badge/license-PolyForm%20Noncommercial%20%2F%20Internal%20Use-blue)](LICENSE.md)

[Features](#features) · [Install](#install) · [Shortcuts](#keyboard-shortcuts) · [Settings](#settings) · [Privacy](#privacy) · [Security](#security) · [Build](#build-from-source)

<br>

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/images/hero-dark.png">
  <img src="docs/images/hero-light.png" width="860" alt="The gibby search bar with the input s and five matching apps, Safari selected">
</picture>

</div>

## What is gibby?

gibby lives in your menu bar, not in the Dock. One hotkey opens a bar in the middle of the screen. Type a few letters and gibby finds apps, files, contacts, mails, passwords and web searches, does math, pastes from your clipboard history, runs scripts and controls your Mac. Everything stays on your Mac.

<div align="center">
<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/images/typing-dark.png">
  <img src="docs/images/typing-light.png" width="860" alt="Animation: typing s, sa, saf narrows the results down to Safari">
</picture>
</div>

## Features

<table>
<tr>
<td width="50%" valign="top">

### Calculator
Type math right away, `12*7+3`, or use `=` for more, `= sqrt(2)`. <kbd>Return</kbd> copies the result.

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/images/calc-dark.png">
  <img src="docs/images/calc-light.png" alt="Calculator result 44 for (12*7)/3 + 2^4">
</picture>

</td>
<td width="50%" valign="top">

### Web search and keywords
`wiki swift`, `maps berlin`, `duck`, `google`, `amazon`, `youtube`. Add your own searches and bookmarks. If nothing matches, gibby offers your default search engine.

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/images/websearch-dark.png">
  <img src="docs/images/websearch-light.png" alt="Keyword wiki macOS searches Wikipedia">
</picture>

</td>
</tr>
<tr>
<td width="50%" valign="top">

### Clipboard history
`clip` or <kbd>⌥</kbd> <kbd>⌘</kbd> <kbd>V</kbd>: text, images and files you copied. <kbd>Return</kbd> pastes into the previous app, <kbd>⌘</kbd> <kbd>Return</kbd> only copies. Off until you turn it on.

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/images/clipboard-dark.png">
  <img src="docs/images/clipboard-light.png" alt="Clipboard history with a note, a link, an image, a PDF and a text">
</picture>

</td>
<td width="50%" valign="top">

### Mail
`mail invoice`, `mail anna@`: messages from Apple Mail, matched by subject, sender and content, newest first. gibby reads the Apple Mail files directly, read-only, without Spotlight. Off until you turn it on. Settings, Mail: Maximum search time (default 3 s) and Maximum results (default 20).

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/images/mail-dark.png">
  <img src="docs/images/mail-light.png" alt="Mail search for invoice with five example messages">
</picture>

</td>
</tr>
<tr>
<td width="50%" valign="top">

### System commands
`lock`, `sleep`, `trash`, `volup`, `kill`, `hide` and more. Risky ones like `restart` or `emptytrash` ask you to press <kbd>Return</kbd> again.

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/images/kill-dark.png">
  <img src="docs/images/kill-light.png" alt="kill lists running apps to quit">
</picture>

</td>
<td width="50%" valign="top">

### Make it yours
Light, dark, high contrast, color blind friendly (blue/orange) or large text. Or define every color and size in your own `theme.json`.

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/images/settings-appearance-dark.png">
  <img src="docs/images/settings-appearance-light.png" alt="Appearance settings with theme presets">
</picture>

</td>
</tr>
</table>

<table>
<tr>
<td width="33%" valign="top">

**Apps and files**<br>
`safari` launches an app, under the name Finder shows. `open reports` opens files and folders, `find invoice` reveals them in Finder, `in quarterly plan` searches file contents, `tags red` searches Finder tags.

</td>
<td width="33%" valign="top">

**Snippets**<br>
`snip` or a snippet's own keyword inserts text, with `{date}`, `{time}`, `{clipboard}` and `{cursor}` placeholders.

</td>
<td width="33%" valign="top">

**Workflows**<br>
A keyword runs a script (zsh, AppleScript, Python 3, JavaScript). Output as notification, clipboard, paste or result list. Examples: `uuid`, `lower Hello`.

</td>
</tr>
<tr>
<td valign="top">

**Universal Actions**<br>
<kbd>⌘</kbd> <kbd>→</kbd> on a result: open with, reveal, copy path, Quick Look, trash; copy, paste, search, change case, save as snippet; plus your workflows.

</td>
<td valign="top">

**Contacts**<br>
`anna`, `contact anna@`, `contact 0170`: names and companies in the normal search, the keyword also searches email and phone.

</td>
<td valign="top">

**Music**<br>
`music`, `music next`, `music jazz`: current track, play/pause, next, previous, volume, love, and search in your library.

</td>
</tr>
<tr>
<td valign="top">

**Password managers**<br>
`pass`, `pass mail`: 1Password (`op`) and Bitwarden/Vaultwarden (`bw`) through their official command line tools.

</td>
<td valign="top">

**SSH**<br>
`ssh` lists your saved hosts, `ssh user@example.com:2222` connects to any address. Opens in your terminal of choice. gibby stores no SSH passwords: log in with an SSH key or type the password in the terminal.

</td>
<td valign="top">

**Learns from you**<br>
Results you pick rise to the top for the same input. Optional: suggestions when the bar is empty.

</td>
</tr>
</table>

### Everything at a glance

| Input | Result |
|---|---|
| `safari` | Launch an app |
| `12*7+3`, `= sqrt(2)` | Calculator, Return copies the result |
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
| `gibby`, `gibby appearance` | Open the settings, or a settings page |
| `?` | List all active keywords |

If nothing matches, gibby offers your default web search (DuckDuckGo unless you pick another).

All system commands: `screensaver`, `trash`, `emptytrash`, `logout`, `sleep`, `sleepdisplays`, `lock`, `restart`, `shutdown`, `hide`, `kill`, `kill-with-force`, `quitall`, `volup`, `voldown`, `mute`, plus `eject` and `ejectall` (off by default). `emptytrash`, `logout`, `restart`, `shutdown`, `kill-with-force` and `quitall` ask for confirmation. Every keyword can be changed or turned off.

## Install

### Download

1. Get the latest zip from [`releases/0.13.5/`](releases/0.13.5): `gibby-0.13.5.zip` and `gibby-0.13.5.zip.sha256`.
2. Optional: check it with `shasum -a 256 -c gibby-0.13.5.zip.sha256`.
3. Unzip and move `gibby.app` to `~/Applications` (or any folder you can write to, so gibby can update itself).
4. Open it. gibby is not notarized: if macOS refuses to open it, allow it under System Settings > Privacy & Security.

### Setup assistant

On first launch gibby shows which permissions are missing and takes you to the right place in System Settings. Full Disk Access finds all files and mails, Accessibility locks the Mac and pastes, Automation empties the trash, logs out and restarts, Music is optional. You can reopen the assistant from the menu bar icon or from Settings > About.

<div align="center">
<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/images/setup-dark.png">
  <img src="docs/images/setup-light.png" width="520" alt="Setup assistant: Hi, I'm Gibby, with the permission list">
</picture>
</div>

### Updates

- gibby checks `VERSION` in this repository at launch and every 6 hours, downloads the matching zip, verifies the SHA-256, the bundle and its signature, and replaces itself once the search bar is closed. Any error leaves the old version untouched.
- Turn it off under Settings > General, or check by hand under Settings > About.
- `VERSION` holds the current version.
- Each release lives in `releases/<version>/` as `gibby-<version>.zip` plus `gibby-<version>.zip.sha256`.
- gibby compares `VERSION` with its own version and verifies the SHA-256 before installing.
- Create a release with `./scripts/release.sh X.Y.Z`.

## Keyboard shortcuts

| Keys | In the search bar |
|---|---|
| <kbd>⌥</kbd> <kbd>Space</kbd> | Open or close the bar (change it under Settings > General) |
| <kbd>⌥</kbd> <kbd>⌘</kbd> <kbd>V</kbd> | Open the clipboard history (when it is on) |
| <kbd>Return</kbd> | Open, run, paste or copy the selected result |
| <kbd>⌘</kbd> <kbd>Return</kbd> | Reveal in Finder (apps, files, mails), copy without pasting (clipboard, snippets), copy the username (passwords) |
| <kbd>⌘</kbd> <kbd>1</kbd> … <kbd>9</kbd> | Run result 1 to 9 |
| <kbd>↑</kbd> <kbd>↓</kbd> | Move the selection |
| <kbd>Tab</kbd> | Complete a keyword or folder path |
| <kbd>Space</kbd> after <kbd>↑</kbd> <kbd>↓</kbd> | Take over the selected keyword |
| <kbd>⌘</kbd> <kbd>→</kbd>, or <kbd>→</kbd> at the end of the input | Universal Actions for the selected result |
| <kbd>←</kbd> at the start of the input | Back from the actions |
| <kbd>⌘</kbd> <kbd>⌫</kbd> | Delete the selected clipboard entry |
| <kbd>Esc</kbd> | Back from the actions, otherwise close the bar |

## Settings

Type `gibby` or use the menu bar icon (<kbd>⌘</kbd> <kbd>,</kbd> in its menu). Every feature can be switched on or off, every keyword renamed. English and German, following your system language.

<table>
<tr>
<td width="50%">
<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/images/settings-overview-dark.png">
  <img src="docs/images/settings-overview-light.png" alt="Settings overview with all features and their keywords">
</picture>
</td>
<td width="50%">
<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/images/settings-info-dark.png">
  <img src="docs/images/settings-info-light.png" alt="About page with version, updates and permissions">
</picture>
</td>
</tr>
</table>

## Privacy

gibby has no telemetry, no analytics and no account. It only goes online for:

- **Updates**: `VERSION` and the release zip from this repository on `raw.githubusercontent.com`. Can be turned off.
- **Favicons**: for web searches, bookmarks and URLs, `favicon.ico` or `apple-touch-icon.png` straight from that site, cached in `~/Library/Application Support/gibby/icons/`. No third-party icon service.

Web searches and URLs open in your browser. The password manager CLIs and your own workflow scripts do their own networking. Settings, learned results and the clipboard history live in `~/Library/Application Support/gibby/`. Learning keeps which result you picked for which input, for 180 days and up to 50 MB by default; turn it off or clear it under Settings > Advanced.

The clipboard history is off until you turn it on (Settings, Features, Clipboard). It never stores content marked as concealed or transient by password managers, nor copies from excluded apps (Keychain Access and Passwords by default). It keeps up to 500 entries for 30 days by default. Pasting needs the Accessibility permission, otherwise gibby only copies.

Contacts are off until you turn them on (Settings, Contacts) and grant access in the setup assistant. gibby keeps the index in memory only and updates it when your address book changes. Music control is on by default and only queries the Music app while it is running and gibby has the Automation permission for Music; without it the bar shows "Allow Music".

Mail search is off until you turn it on (Settings, Mail) and only runs after the keyword, never in the normal search. It needs Full Disk Access; without it there are no mail results. It does not use Spotlight: each search reads the Apple Mail files (`.emlx` in `~/Library/Mail`) in place, read-only. Nothing is copied, extracted, indexed or cached; the file list and headers only live for the running search. Results stay in memory only, never on disk or in logs, and gibby never learns them.

Passwords are off until you turn them on (Settings, Passwords). gibby talks to the official command line tools only: 1Password CLI `op` with the desktop app integration (Settings > Developer in 1Password, 1Password asks for Touch ID itself) and Bitwarden CLI `bw` (set your server, e.g. Vaultwarden, and log in with `bw config server` and `bw login` yourself). gibby looks in `/opt/homebrew/bin` and `/usr/local/bin`, or uses the path you set. For Bitwarden the bar shows "Unlock Bitwarden"; Return opens a secure field, the master password goes to `bw unlock` through a pipe (never on disk, in arguments or in the environment), and the session stays in memory only. It locks after 5 minutes idle (adjustable), when the screen locks and when gibby quits. The item list (title, username, URLs) stays in memory for at most 10 minutes, never on disk or in logs; passwords are fetched only when you copy them. Copied values are marked as concealed (your clipboard history skips them) and cleared after 30 seconds if the clipboard still holds them. gibby never pastes a password and never learns password results.

Workflows live in `~/Library/Application Support/gibby/workflows/` (one folder per workflow, `workflow.json` plus `script`, private permissions). The three bundled examples are off until you turn them on (Settings, Workflows). The argument is passed as a separate argv entry and in `GIBBY_QUERY`, never inserted into the script. Packages (`.gibbyworkflow`, a zip with `workflow.json` and `script`) are only imported after you review the script and click Import.

## Security

- The app is signed with the Hardened Runtime; entitlements are limited to Apple Events and Contacts.
- Updates install only when the new app carries the same signature as the running one. Ad-hoc signed builds do not update themselves.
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

Developer notes (in German): [docs/README.md](docs/README.md).

## License

Source-available, free for noncommercial use (PolyForm Noncommercial 1.0.0) or for internal use (PolyForm Internal Use 1.0.0). Selling or redistributing gibby commercially is not permitted. See [LICENSE.md](LICENSE.md).
