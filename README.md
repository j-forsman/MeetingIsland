# MeetingIsland

A small macOS app that shows a countdown right of the notch when a meeting is
about to start. It works on its own, but is made to sit next to AgentIsland (a
separate app that isn't public), which takes the left side with Claude usage.
Together they look like a single island, much like the Dynamic Island on
Apple's iPhones.

![The countdown by the notch: it opens on hover, turns red and ends at NOW](docs/demo.gif)

*Recorded with the app in Swedish and chaos mode on.*

- The countdown appears 1 minute before the start (30 s – 5 min, your choice).
  It turns orange at 0:30 and red at 0:15, and for the last 5 seconds the whole
  island flashes red (with Reduce Motion on, it glows red without flashing).
  When the meeting starts it says **NOW**, and the island stays for 5 minutes or
  until you click Hide.
- In-person meetings, meaning those with a location like "Room 3" (even if they
  also have a meeting link), appear 15 minutes before so you have time to walk
  there. You can change the time in Settings. If you click Hide that early, they
  come back for the usual countdown.
- Hold the pointer over the island to see the title, time and location. If the
  meeting has a Teams, Zoom, Meet, Webex or Whereby link there is also a Join
  button, in the service's color for the first four. Teams meetings open directly
  in the Teams app, without the browser in between (you can turn this off in
  Settings).
- If several meetings start at the same time, the island shows one of them and
  **+1**. The other titles show when you hold the pointer over the island.
- *Got it* in the same panel acknowledges the meeting: the countdown goes on, but
  silently, without flashing and without the pulse at NOW. *Hide* removes the
  island completely.
- **Chaos mode** (off by default, under Settings → Countdown): a sound at 10, 7,
  4 and 1 seconds left, and for the last 5 seconds the island opens into a big
  flashing card with giant digits. Clicking the card is the same as *Got it*,
  which also silences the sound. The sound is skipped while any app is using the
  microphone, for example in a call. MeetingIsland only asks macOS whether it is
  in use, never records and needs no microphone permission.
- All-day events, cancelled meetings, meetings you have declined and time marked
  as free are skipped.
- The menu bar icon lists ongoing meetings and those in the next 12 hours. Click
  one with a link to join, even if you have hidden it on the island. The icon
  changes to an exclamation mark when the calendar can't be read.
- The app is in Swedish and English. It follows the Mac's language until you pick
  one under Settings → App → *Språk / Language*.

If you use AgentIsland, run it with Codex turned off so that it only takes the
left side.

## Build and run

```sh
./run.sh            # builds, signs and launches .build/MeetingIsland.app
./run.sh --install  # also copies it to ~/Applications (needed for "Start with macOS")
./run.sh --demo     # launches with a test countdown
swift test
```

Requires macOS 15 or later and Xcode. `run.sh` signs with your first "Apple
Development" identity, so that macOS remembers the calendar permission between
builds.

## Calendar source

Chosen in Settings.

### macOS Calendar (easiest)

Add your work account under **System Settings → Internet Accounts → Microsoft
Exchange** and allow calendar access when MeetingIsland asks. All calendars in
the Calendar app count until you turn them off in Settings.

### Outlook via Microsoft Graph

Reads the calendar directly from Microsoft 365. This requires an app registration
in Entra ID, which you do once:

1. **Entra admin center → App registrations → New registration.** Name:
   `MeetingIsland`. Supported account types: *Accounts in this organizational
   directory only*.
2. **Authentication → Add a platform → Mobile and desktop applications.** Add
   `meetingisland://auth` as a custom redirect URI.
3. **API permissions → Add a permission → Microsoft Graph → Delegated
   permissions →** `Calendars.Read`. If users can't consent for themselves in
   your tenant, *Grant admin consent* is needed too.
4. Copy the **Application (client) ID** and **Directory (tenant) ID** from
   Overview to MeetingIsland's settings. Choose Outlook and click *Sign in with
   Microsoft*.

Sign-in is OAuth 2.0 with an authorization code and PKCE, without a client
secret. The refresh token is stored in the login keychain, and the calendar is
fetched every five minutes. *Sign out* removes the token. Responses from Graph are
never saved to disk.

## Network and data

- **macOS Calendar:** no network calls of its own, only local reading through
  EventKit. Every five minutes it asks macOS to sync the calendar accounts.
- **Graph:** calls only to `login.microsoftonline.com` and `graph.microsoft.com`,
  with only the read permission `Calendars.Read`.
- Meeting links are only opened if they are https links to known meeting services,
  since invites can come from outside. Only then are Teams links turned into
  `msteams:` links, and only if they lead to a meeting.

## License

[MIT](LICENSE)
