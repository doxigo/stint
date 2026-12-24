<p align="center">
  <img src="docs/screenshots/both-apps.png" alt="Stint for Teamwork and Stint for Keito, each with its timer in the menu bar and its popover open below" width="100%">
</p>

<h1 align="center">Stint</h1>

<p align="center">
  Fast, native macOS menu bar timers for <a href="https://www.teamwork.com">Teamwork.com</a> and <a href="https://keito.ai">Keito</a>.<br>
  Built in SwiftUI for Apple silicon. An independent project, not made or endorsed by Teamwork.com or Keito.
</p>

<p align="center">
  <a href="https://github.com/doxigo/stint/actions/workflows/build.yml"><img src="https://github.com/doxigo/stint/actions/workflows/build.yml/badge.svg" alt="Build"></a>
  <img src="https://img.shields.io/badge/macOS-26%2B-1D1C39" alt="macOS 26+">
  <img src="https://img.shields.io/badge/Swift-6-6438E0" alt="Swift 6">
</p>

---

## Two apps

| App | Tracks time in | Download |
| --- | --- | --- |
| **Stint for Teamwork** | [Teamwork.com](https://www.teamwork.com) | [`Stint-for-Teamwork.dmg`](https://github.com/doxigo/stint/releases/latest/download/Stint-for-Teamwork.dmg) |
| **Stint for Keito** | [Keito](https://keito.ai) | [`Stint-for-Keito.dmg`](https://github.com/doxigo/stint/releases?q=keito), in its newest release |

They come from one source but are separate apps, each with its own sign-in, settings, pins and menu bar item, so both can run at once. Each updates itself from its own releases.

## Why

Teamwork's own desktop timer is an Electron 4 app that runs under Rosetta and feels it. Stint is a small native app that lives in the menu bar, uses Teamwork's own server timers (so a timer you start on the web shows up here, and the other way round), and keeps tracking down to a click or a keystroke.

## Features

These are Stint for Teamwork's. Stint for Keito has most of them; [what differs](#stint-for-keito) is below.

- **Menu bar first.** The running timer ticks in the menu bar as time, task and time, or just an icon, and turns into a purple pill while it runs.
- **A popover for the whole day.** Today's timers and logged time, a week strip with daily totals, one-click Start and Pause, and your daily target from your Teamwork working hours (or your own, in Settings).
- **Pinned tasks.** Pin the work you repeat and start it with ⌘1–⌘9. Type to search your pins, drag to reorder them.
- **Starred projects, Due Today and Recent** at the top of every picker. Search any task or project, or paste a Teamwork task link.
- **Log with care.** Edit the duration (`1:30`, `1.5h`, `90m`), round up or down to a step you choose, mark the task complete, or log every timer at once.
- **Edit as you go.** Move a running timer to another task, change its notes, billable or tracked time, and edit or delete logged entries.
- **Idle detection.** Come back from a break and choose to keep the idle time, or remove it and continue or stop.
- **Reminders.** A nudge at the end of the working day if timers are left, and an alert for timers left running too long.
- **A library window.** Timers, Today, This Week, This Month, Pinned, Starred Projects and My Tasks, with Settings and your account in the same window. Every page has a filter field: type to narrow it by task, project or notes.
- **Light and Dark Mode**, in Teamwork's palette.

## Screenshots

<table>
  <tr>
    <td width="50%"><img src="docs/screenshots/popover-light.png" alt="Popover in Light Mode, with today's total against the daily target and a timer's Edit and Log buttons on hover"></td>
    <td width="50%"><img src="docs/screenshots/popover-dark.png" alt="Popover in Dark Mode, with a confirmation after logging time"></td>
  </tr>
  <tr>
    <td><img src="docs/screenshots/today.png" alt="Today in the main window"></td>
    <td><img src="docs/screenshots/week-dark.png" alt="This Week in Dark Mode, with a chart of logged time per day against the target"></td>
  </tr>
  <tr>
    <td><img src="docs/screenshots/settings.png" alt="Settings: menu bar style, keyboard shortcut, rounding and working-day target"></td>
    <td align="center"><img src="docs/screenshots/menubar-badge.png" alt="The menu bar while a timer runs" width="200"><br><sub>The menu bar while a timer runs</sub></td>
  </tr>
</table>

<sub>Stint for Teamwork, with sample data. Stint for Keito is shown <a href="#stint-for-keito">below</a>.</sub>

## Stint for Keito

The same menu bar timer for Keito: the popover, the window, pins, shortcuts, targets, idle detection and reminders. What differs:

- **Stopping a timer saves its time**, so nothing stays paused and there is no Log step. Every entry has a play button that starts the same work again.
- **Tickets.** An entry linked to a ticket, such as one started from Keito's Jira panel, shows the ticket with a link to it, and keeps that link when it's started again. Links to Jira need your Jira site in Settings › Account.
- **A look of its own:** one soft teal, the week as bars and a simpler popover. Settings › General › Look switches to Stint for Teamwork's.

<table>
  <tr>
    <td width="50%"><img src="docs/screenshots/keito-popover-light.png" alt="Stint for Keito's popover in Light Mode: the running timer with a Stop button, the week as bars, and today's entries, one with its Edit button on hover"></td>
    <td width="50%"><img src="docs/screenshots/keito-popover-dark.png" alt="Stint for Keito's popover in Dark Mode"></td>
  </tr>
  <tr>
    <td><img src="docs/screenshots/keito-today.png" alt="Today in Stint for Keito's main window"></td>
    <td><img src="docs/screenshots/keito-week-dark.png" alt="This Week in Stint for Keito in Dark Mode, with a chart of each day's time against the target"></td>
  </tr>
</table>

<sub>Stint for Keito, with sample data.</sub>

## Install

1. Download the app from [the table above](#two-apps) and open the disk image: `Stint-for-Teamwork.dmg` for Teamwork, `Stint-for-Keito.dmg` for Keito.
2. Drag the app onto the Applications folder, then open it from Applications.

Releases are signed with a Developer ID and notarized once the [signing secrets](#releases) are configured. Until then they are published as **unsigned releases**: macOS blocks the first launch. Open the app, click **Done** on the warning, then click **Open Anyway** in **System Settings › Privacy & Security › Security** (it's there for about an hour) and enter your login password to confirm. Or run `xattr -dr com.apple.quarantine "/Applications/Stint.app"` (`"/Applications/Stint for Keito.app"` for the other one).

Requires macOS 26 or later on Apple silicon. After that, each app updates itself. To turn that off, open Settings › Updates.

## Sign in

Open the window (⌘0 from the popover), then **Sign In** at the bottom of the sidebar.

### Stint for Teamwork

- **Sign in with Teamwork**: Teamwork's login page opens in a Stint window. Sign in (single sign-on works too) and the window closes by itself. It keeps no Teamwork cookies afterwards. Release builds offer this once Stint's own Teamwork app is registered. Builds without it (including your own builds from source) show the two options below instead.

Under **Advanced**:

- **API token**: in Teamwork, open your profile, choose **Edit My Details**, then **API & Mobile**, and copy the token. Enter your site (for example `acme.teamwork.com`) and the token.
- **Your own app** (OAuth): create an app in your site's Developer Portal (`https://<your-site>/developer`), add a redirect URL, and paste its client ID and secret. The redirect can be `stint://oauth/callback` or a loopback address such as `http://localhost:8123` (the default).

### Stint for Keito

On Keito's [API & Developers](https://app.keito.ai/settings/developers) page, copy your **Company ID** and create an API key with **All permitted operations**; a read-only key can't start timers. The key is under **Personal API keys**, or under **Integration keys** for owners and administrators. Keito shows it once. Paste both into Stint for Keito.

### Where it's kept

Credentials are stored in your Keychain, each app's apart. Builds signed without an Apple Developer certificate ask for your login password once after each update; choose **Always Allow**.

## Keyboard

| Shortcut | Action |
| --- | --- |
| ⌘N | New timer |
| ⌘↩ | Pause the running timer, or resume the last one |
| ⌘1–⌘9 | Start a pinned task (popover) |
| ⌘1–⌘7 | Switch pages (window) |
| ← → | Previous or next day (popover) |
| ⌘[ ⌘] | Previous or next day, week or month (window) |
| ⌘T | Back to today |
| ⌘0 | Open the main window |
| ⌘, | Settings |
| ⌘R | Refresh |
| ⌘F | Filter the page by task, project or notes |

A global Start/Pause shortcut can be set in Settings. In Stint for Keito, pausing is stopping, which saves the time.

## Build from source

You need macOS 26 and either Xcode 26 or the Command Line Tools.

```bash
./check.sh    # models, OAuth validation, mocked session/logging/pagination, the forms, a type-check of every source file, and release packaging checks
./bundle.sh   # builds, signs and installs both apps: "/Applications/Stint.app" and "/Applications/Stint for Keito.app"
```

`bundle.sh` installs neither app unless both compile, so a change to the code they share reaches both. `KEITO=0 ./bundle.sh` makes Stint for Teamwork alone, `KEITO=1 ./bundle.sh` Stint for Keito alone.

It signs with a self-signed identity it creates once in `.signing/` (git-ignored), so the Keychain keeps recognising the app between local builds. "Sign in with Teamwork" needs the built-in client from `TEAMWORK_CLIENT_ID` and `TEAMWORK_CLIENT_SECRET`; without them, a local install keeps the client of the Stint it replaces, so rebuilding never drops it. Release builds only take it from those variables. Every push to `main` runs the checks and a release build on GitHub Actions.

### Releases

A `v*` tag publishes both apps, each as a release of its own: `v0.7.0` with `Stint-for-Teamwork.dmg`, and `keito-v0.7.0` with `Stint-for-Keito.dmg`. A `keito-v*` tag publishes Stint for Keito alone. Only Stint for Teamwork's release is GitHub's "latest", because that's the one it updates itself from.

They are signed, notarized and stapled when these GitHub Actions secrets exist, otherwise unsigned, with notes that say how to open them:

- `MACOS_CERTIFICATE_P12`: base64-encoded Developer ID Application certificate, including its private key.
- `MACOS_CERTIFICATE_PASSWORD`: the exported certificate's password.
- `APPLE_ID`, `APPLE_APP_PASSWORD`, `APPLE_TEAM_ID`: the Apple account, app-specific password, and team for notarization.
- `TEAMWORK_CLIENT_ID` and, optionally, `TEAMWORK_CLIENT_SECRET`: Stint's Developer Portal app, for **Sign in with Teamwork**. `bundle.sh` writes them into the built app only, never the repo. A secret shipped in an app can be read out of it; [DESIGN.md](DESIGN.md#built-in-sign-in) covers that trade-off.
- `TEAMWORK_REDIRECT` (an Actions *variable*, optional): the redirect registered for that app. `stint://oauth/callback` (the default) signs in through a browser sheet that shares your browser's Teamwork session; `https://www.teamwork.com/callback` signs in inside Stint's own window instead.

For a signed local release, import your Developer ID Application identity, create a profile with `xcrun notarytool store-credentials`, then run:

```bash
SIGNING_IDENTITY="Developer ID Application: Your Name (TEAMID)" NOTARY_PROFILE="your-profile" ./bundle.sh
```

The notarized disk images are `build/Stint-for-Teamwork.dmg` and `build/Stint-for-Keito.dmg`. Local builds without these variables use the development signing identity and are not public release artifacts.

Account data is isolated by site and user. Pins, recents and idle adjustments saved before that are adopted once by the first account that signs in.

If a logging response is lost, check Teamwork before retrying. The log form lets you confirm that the entry exists and remove the leftover timer, or confirm that no entry exists and allow a retry. Successful posts awaiting timer removal are recorded atomically on disk, so restarting the app does not post them again.

[DESIGN.md](DESIGN.md) holds the reverse-engineering notes on the old app, the information architecture, and the Teamwork API details.

## Project layout

```
Sources/TeamworkTimer/
  TeamworkTimerApp.swift   scenes and menu commands
  Store.swift              app state, polling, caching, logging rules
  APIClient.swift          HTTP, sign-in headers and rate limits, shared by the two clients
  TeamworkClient.swift     Teamwork v3 API (timers, time logs, tasks, projects)
  KeitoClient.swift        Keito API v2, in its place in Stint for Keito
  Models.swift             API models, duration parsing, working-hours and date helpers
  Auth.swift               Keychain, Launchpad OAuth, the sign-in window, stint:// and loopback redirects
  StatusItem.swift         the menu bar item and its popover window
  Popover.swift            the menu bar popover
  Quiet.swift              the quiet look of Stint for Keito
  MainWindow.swift         the library window
  Forms.swift              Log Time, Edit Timer, Edit Entry and Log All
  MenuBarView.swift        rows and the task picker, shared by the popover and the window
  WeekChart.swift          This Week's chart
  SettingsView.swift       Settings and Account
  Chrome.swift, Brand.swift  the shared design system and palette
  Idle.swift, Reminders.swift, HotKey.swift, Updater.swift
                           idle prompt, notifications, global shortcut, self-update
Checks/                    assert checks and anonymised API fixtures
```

## Disclaimer

An independent project, not affiliated with or endorsed by Teamwork.com or Keito. "Teamwork", the Teamwork brand colours and "Keito" belong to their owners.
