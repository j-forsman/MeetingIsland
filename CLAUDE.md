# CLAUDE.md

Guidance for coding agents in this repository.

## Commands

```sh
./run.sh [--install] [--demo]   # build (release), sign, launch; --demo starts a test countdown
swift build
swift test
"$(swift build --show-bin-path)/MeetingIsland" --render <dir> -language en   # PNGs of every island state + Settings (or sv)
```

Use `--render` to check UI changes: it needs no screen-recording permission.

## What this is

An accessory (LSUIElement) app that shows a countdown right of the notch
before meetings. It is the mirror image of AgentIsland's one-sided island
(`../AgentIsland`, Codex disabled), which ends at the notch's right edge;
`IslandMetrics` puts this island's left wall on the notch's left edge so the
two read as one island. Hover is split the same way in both apps: in the top
strip each island only opens and stays open from its own side of the notch
(`updateHover` here, `isPastNotchInTopStrip` in AgentIsland). If AgentIsland's
geometry or hover changes, update this one to match.

## Architecture

- `MeetingStore` is the single source of truth: settings (UserDefaults),
  `meetings`, and `current`, the meeting on screen. A 1 s timer picks
  `current` with `Countdown.meetingToShow`: the lead differs per meeting (longer
  without a link), so the start nearest now wins, not the latest. Meetings
  reload every 300 s, on wake and on `EKEventStoreChanged`; the first two also
  ask macOS to sync its accounts, since its Exchange push can hang after sleep.
- Sources: `EventKitSource` (macOS Calendar) and `GraphClient` (OAuth code +
  PKCE as a public client, refresh token in the Keychain, `/me/calendarView`).
  The pure helpers (`Countdown`, `JoinLink`, `Graph`) are what the tests cover.
- `IslandWindowController` holds a fixed-size `NSPanel` that is ordered in only
  while `current != nil`. Hover is polled, and the panel ignores the mouse
  unless expanded, so it never steals clicks from AgentIsland or the menu bar.

## Rules

- The app is in Swedish and English. Text for the user goes through
  `L("svenska", "English")` (`Language.swift`), and the README uses the English
  labels. Text that is stored rather than drawn (`problem`, untitled meetings)
  is remade by the `refresh()` in `MeetingStore.language`.
- The only network calls go to `login.microsoftonline.com` and
  `graph.microsoft.com`. Document any new one here and in the README.
- Invite text comes from outside senders. Only open links that pass
  `JoinLink.isMeeting`. `JoinLink.teamsAppURL` turns those into `msteams:` links;
  keep it to meeting paths, since other `msteams:` links run commands in Teams.
- EventKit under the hardened runtime needs the calendars entitlement
  (`Support/MeetingIsland.entitlements`), and `Support/Info.plist` holds the
  usage text. Never request calendar access from a bare `swift run` binary: it
  crashes.
- The `beginActivity` in `MeetingStore.start()` is load-bearing. Without it,
  App Nap delays the 1 s timer while the island is hidden, and countdowns show
  up late.
