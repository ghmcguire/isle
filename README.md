# Isle

A lightweight Dynamic Island for the MacBook notch. Hover the notch to open it.

- **Home Assistant**: pinned lights, scenes and scripts; calendars and timers. Click a light to toggle it, scroll
  or drag across it to dim, or open its palette for warmth and a color wheel
- **Music**: Spotify and YouTube in the browser, anything in macOS Now Playing, and Music Assistant players
- **Live activities**: calls, music, timers, upcoming events, builds and AI coding agents, with extra ones in bubbles beside the notch
- **Calls**: mute, camera and leave for Zoom, Teams, Meet and others; FaceTime and iPhone calls show up
- **Developer tools**: builds, listening servers, Android and iOS devices, recent downloads and a file shelf
- **Discord**: recent notifications

It is built around push sources (tracking areas, distributed notifications, CoreAudio listeners, FSEvents,
kqueue, WebSocket) with no polling while collapsed. Looping animations run in Core Animation. On the author's
MacBook Pro it idles at about 18 MB with no measurable CPU.

This is a personal project, shaped around one person's setup. Parts of it will need adjusting for yours.

## Gestures
Swipe with two fingers on the notch: sideways to change track, up or down for volume. This works anywhere on
the closed island, and on the open one over the header or the music page. A skip arrow follows your fingers and
lights up when the swipe counts; volume shows as a bar. While a Music Assistant speaker is playing, volume
means that speaker; the music page has a slider for it too. Tabs with nothing to show are hidden.

Bluetooth headphones get a short animation with their battery level when they connect.

## Requirements
- A Mac with macOS 14 or later (built and tried on macOS 15; a notch is optional)
- Xcode command line tools (Swift 5.9 or later)
- Optional: Home Assistant, for the home, calendar, timer, Music Assistant and Hub Dev features

## Install
```bash
./build.sh install                        # build, copy to /Applications and launch
ln -s "$PWD/bin/isle" /opt/homebrew/bin/isle
```
`build.sh` signs with your "Apple Development" identity if you have one, otherwise ad hoc.

## Setup
- **Home Assistant**: Settings (gear), enter your URL and a long-lived access token, then pick pinned controls.
  The token is kept in the Keychain.
- **Discord**: grant Full Disk Access, then relaunch. Isle reads the macOS notification database for Discord banners only.
- **Calls**: Accessibility (camera and leave shortcuts) and Automation (browser tabs) prompts appear on first use.
  Mute is system-wide and is undone when the call ends or Isle quits.

### Browser music
Run `isle browser`, then load `extension/` unpacked in Chrome, Edge, Brave, Arc or another Chromium browser
(`isle browser --remove` undoes it). Anything else playing on the Mac falls back to a helper that reads
macOS Now Playing through `/usr/bin/perl`, a private-API workaround that an OS update could break.

The source menu on the music tab switches between this Mac and Music Assistant players.

### AI coding apps
`isle connect` adds hooks to Claude Code (`~/.claude/settings.json`), Antigravity (`~/.gemini/config/hooks.json`)
and Freebuff (`~/.agents/hooks.json`), backing up each file first. `--dry-run` previews, `--remove` undoes.
Only the app name, state and project folder name are sent. Freebuff runs tool hooks only, so 90 s of
silence counts as finished.

## Command line
```bash
isle run ./gradlew installDebug     # live activity with success or failure
isle timer 12m Tea                  # countdown (90s, 5m, 1h30m)
isle notify "Deploy done"           # flash a message
isle open calendar                  # open a tab
```

## Timers and calendar
The calendar tab has quick timers, your Home Assistant `timer.*` helpers and the next 7 days from Home
Assistant's calendars (the filter button hides some). Events appear in the island 10 minutes before they start.

## Hub Dev
An optional tab of build buttons for people running a matching setup: a `sensor.deskpanel` entity that reports
jobs and git status, and `script.deskpanel_<job>` scripts that start them. Neither is included here.
Choose the cards in `~/.config/isle/hubdev.json`:

```json
[
  {"name": "My App", "jobs": [{"job": "android_build", "label": "Android build"}]},
  {"name": "My Server", "jobs": [{"job": "server_start", "label": "Start"}, {"job": "server_stop", "label": "Stop"}]}
]
```
Each `name` must match the `project` field the sensor reports. "Log" opens `~/Library/Logs/deskpanel/<job>.log`.
