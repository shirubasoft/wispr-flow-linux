[< Back to learnings](index.md)

# Meeting speaker attribution — live speaker names in the Notetaker

Hey! On Windows and Mac the Notetaker labels remote speech with the remote
person's name while the call is still running. On Linux every remote speaker
is "Them". This page covers how Windows and Mac do it, the full helper
protocol, what Linux can actually read, and why the fork doesn't implement it
yet.

**Short version:** Windows reads the meeting app's accessibility tree (Google
Meet in Chrome, Zoom, Teams, Slack huddles). On Linux the equivalent tree is
AT-SPI, and on a stock desktop Chrome doesn't put web page content on it. With
`--force-renderer-accessibility` Chrome does expose the page, with DOM
`class` attributes, but it drops and flattens the kinds of `<div>` a speaking
indicator is made of. Nothing could be checked against a real call. So there
is no reliable source, and the fork ships no speaker poller. What it ships is
a probe ([`scripts/maint/probe-meeting-a11y.py`](../../scripts/maint/probe-meeting-a11y.py))
to collect the missing evidence during a real call.

All references are to Wispr 1.6.1710's `.webpack/main/index.js`. Identifiers
are minified, so search for the strings, not the letters.

## What Windows and Mac do

### Starting and stopping

The speaker-polling module (search `[SpeakerPolling] start`) opens with:

```js
I = new Set(["darwin", "win32"])
```

Every entry point returns early when `!I.has(process.platform)`:

- **start**, when a Notetaker session starts. It skips the start if
  `session.speakerPollingActive` is already set. It then works out which meeting
  app holds the microphone (more on that below). If nothing matches, it logs
  `no Zoom/Teams/Meet app detected — deferring` and stores a retry timer in
  `session.speakerPollingRetry`. The timer fires every 2s but rate-limits
  itself: one attempt every 2s for the first minute, then every 10s. It gives
  up after 90 attempts, or once polling becomes active. A late match logs
  `late start after gate retry`.
- **activate**: sets `speakerPollingActive = true` and sends
  `StartSpeakerPolling`.
- **restart**: clears the retry timer and the active flag, then starts again.
- **names-pref change**: re-sends `StartSpeakerPolling` with the new
  `collectSpeakerNames`, or `StopSpeakerPolling` when there is nothing left to
  observe.
- **stop**, at session end: clears the timer and the flag, and sends
  `StopSpeakerPolling` if a start was sent.

**Finding the meeting app.** Detection reads `GetMicrophoneHolders` and maps
each holder's `bundleIdOrExePath` to a platform. Windows matches the exe
name: `zoom.exe`, `ms-teams.exe`, `slack.exe`, `chrome.exe` and so on. Mac
matches the bundle id. The rules, in order:

1. A Zoom holder gives `{platform: "zoom", client: "native"}`.
2. A Teams holder gives `teams`/`native`.
3. A Slack holder gives `slack`/`native`.
4. A browser holder gives `google_meet` (or Zoom/Teams/Slack web). This is
   checked against the last app URL, the calendar's conference URL and the
   session's joinable URL.

The Linux helper doesn't implement `GetMicrophoneHolders`. It ACKs it, so
main falls back to `{holders: [], deviceInUse: false, detectionMethod:
"unsupported"}` and detection always returns nothing. The basename rule would
happen to map `/opt/google/chrome/chrome` to `chrome` (it appends `.exe`
before the lookup).

**Which features get turned on.** Activation computes four flags:

| Flag | True when |
|---|---|
| `collectSpeakerNames` | `session.speakerAttributionEnabled` (pref `notetakerAttributeNamesEnabled`, default true) **and** pref `notetakerAutoDetectParticipantNamesEnabled` (default true). No platform check of its own. |
| `observeZoomMuteState` | darwin, Zoom, native pid known |
| Teams native | Teams native client on win32, or darwin with pid |
| Meet (Mac) | darwin and `google_meet` |

If all four are false, main sends `StopSpeakerPolling` instead.

### `StartSpeakerPolling` (main → helper)

```json
{ "HelperAPIRequest": { "StartSpeakerPolling": { "payload": {
    "platform": "google_meet",
    "sessionId": "…",
    "anchoredDiscovery": true,
    "markerClasses": ["kssMZb"],
    "tileRootClasses": ["oZRSLe"],
    "emitBindReports": false,
    "collectSpeakerNames": true,
    "observeZoomMuteState": false,
    "targetProcessId": 1234
} }, "uuid": "…" } }
```

| Field | Notes |
|---|---|
| `platform` | `google_meet` \| `slack` \| `teams` \| `zoom`. The only required field. |
| `markerClasses` | Speaking-indicator classes. Teams: `vdi-frame-occlusion`. Slack: `p-huddle_peer_tile__overlay--active_speaker`. Meet and Zoom: `kssMZb`. |
| `tileRootClasses` | Participant-tile classes. Slack: `p-huddle_peer_tile`. Everything else: `oZRSLe`. |
| `observeZoomMuteState` | Sent only for Zoom. |
| `targetProcessId` | Native Zoom/Teams pid, or the browser pid behind the Mac-only `MeetPollerBoundBrowser` flag. |
| `emitBindReports` | Internal-tester gate. |

`StopSpeakerPolling` carries no payload: `{"StopSpeakerPolling": true, "uuid": …}`.
Both are fire-and-forget (`sendHelperRequest`), and main expects an ACK.

### Helper → main messages

These use the same framing as every helper event (`AppInfoUpdate`,
`KeypressEvent`):

- a `HelperAPIRequest` envelope, `{"HelperAPIRequest": {"MeetingSpeakerChange": {"payload": {…}}, "uuid": "…"}}`;
- pretty-printed JSON, escaped (`+` → `+1`, then `|` → `+2`) and terminated
  by `|`;
- written to fd 3;
- main replies with an ACK.

See [`docs/reference/ipc-contract.md`](../reference/ipc-contract.md) and
`src/proto.rs` in the helper.

**`MeetingSpeakerChange`**

| Field | Type | Meaning |
|---|---|---|
| `timestamp` | number, required | Wall-clock epoch ms, the same clock as `Date.now()`. Main compares it to the wall-clock time of each transcribed word. |
| `attributionState` | `matched` \| `ambiguous` \| `unknown`, required | Only `matched` puts a name on speech. Unknown strings become `unknown`. |
| `discoveryTier` | `anchored` \| `broad` \| `cached`, required | |
| `speakerName` | string? | The name main uses when the state is `matched`. |
| `speakingNames` / `mutedNames` | string[] \| null? | `null` means "not observed". |
| `participantNames` | string[]? | |
| `selfName` | string \| null? | |
| `reason` | string? | One of `source_missing`, `read_failed`, `partial_tree`, `indicator_unavailable`, `label_unrecognized`, `conflicting_labels`, `source_hidden`, `source_occluded`, `partial_coverage`. |
| `source` | string? | One of `zoom_main`, `zoom_compact`, `zoom_compact_tile`, `meet_tab`, `meet_side`, `teams_main`, `teams_compact`, `teams_combined`, `slack_window`, `unknown`. |
| `evidenceKind` | string? | Read and stripped before validation. Some values null out `speakingNames`. |

Main turns tabs and newlines in names into spaces, trims them, drops empty
names and caps them at 200 characters.

**`MeetingSpeakerSourceReport`**

- `availableSources[]`, from `application_tree`, `compact_monitor`,
  `main_window`, `meeting_and_compact`, `meeting_window`, `none`,
  `side_window`, `single_window`;
- `platform`;
- `readStatus`: `readable`, `terminal` or `unreadable`;
- `source`;
- `timestamp`.

Main drops the report if it's inconsistent, for example if `source` isn't
listed in `availableSources`.

**`MeetingWindowBindReport`**

- `candidates[]`, each with `appName`, `bundleId`, `namedTiles`, `nodes`,
  `pid`, `selected`, `tiles`, `title` and `titleMatch`;
- `cause`, `outcome`, `platform`, `timestamp` and `truncatedCandidateCount`.

It's only used for diagnostics, and only when `emitBindReports` is set.

### How a name lands on a transcript line

The `MeetingSpeakerChange` handler goes through these steps:

1. It drops the event if there's no active session, or if
   `notetakerAutoDetectParticipantNamesEnabled` is false.
2. If the event has neither `speakingNames` nor `mutedNames` but does carry
   `reason`, `source` or `participantNames`, it's treated as a status-only
   event. Main logs it and doesn't record it.
3. Otherwise it calls
   `activeMeetingSession.getActiveAxSpeakerTracker().recordSpeakerChange(…)`.
   The tracker keeps the last 10,000 events.
4. Every event also goes to `recordSpeakerObservation`, which writes the
   session's `speakers.observations.ndjson`.

In `handleTokens`, each **final** token from the **system** stream (only while
`speakerAttributionEnabled` is on) is matched to a speaker event like this:

```
c = session.startedAt + token.startMs - offset + lostAudioMs   // wall clock
d = tracker.eventAtOrBefore(c)
if (d && c - d.timestamp > 1500)  → "stale_ttl": name kept only as an alias hint
else if (d.attributionState === "matched") → stamp d.speakerName
```

The stamped name and the diarization speaker id then go through
`systemSpeakerIdentityMap.resolve`, which decides the label that's shown.
**That 1.5s TTL is the main design constraint:** the helper has to repeat the
current speaker at least every ~1s while someone is talking. Sending only
when the speaker changes isn't enough, because a long monologue would go stale
after 1.5s.

Mic tokens are always "You". With no events at all, every system token stays
unnamed, which is "Them": exactly Linux today.

The meeting AX inspector window reports `capabilities.speaker = darwin ||
win32`, so it shows nothing on Linux either.

## What Linux can read (measured 2026-12-08)

Test machine: Ubuntu 26.04, GNOME 50 Wayland, Google Chrome stable, Wispr
1.6.1710. All reads were made from outside the compositor, by AT-SPI clients
on the session's a11y bus. Nothing ran in GNOME Shell.

### AT-SPI on the live desktop

`toolkit-accessibility` is true and the a11y bus is up (`IsEnabled=true`,
`ScreenReaderEnabled=false`).

| App | What's on the bus |
|---|---|
| Google Chrome | The browser UI: about 330 nodes (tabs, toolbar, omnibox), every one with a `class` attribute (`BrowserView`, `OmniboxViewViews`, …). The page itself is one `document web` with **0 children** and an empty URI. |
| Slack, Wispr Flow, 1Password, other Electron apps | Top-level `frame`s only. No page content. |
| Zoom | Not installed. Its Linux client is Qt, which can't be measured here. |
| Teams | Microsoft retired the native Linux client. Teams on Linux runs in the browser, so it falls under Chrome. |

So **on the desktop as it is, there's nothing to read**: Chrome doesn't put
Meet's (or Teams web's) participant tiles on the bus.

### Turning Chrome's page accessibility on

I tested this in a throwaway Chrome, with a fresh profile, inside a headless
GNOME Shell on a private D-Bus session:
[`scripts/maint/chrome-a11y-sandbox.sh`](../../scripts/maint/chrome-a11y-sandbox.sh).

| Mode | Page exposed? |
|---|---|
| plain | no |
| `ScreenReaderEnabled=true` on the a11y bus | no |
| `ACCESSIBILITY_ENABLED=1` | no |
| `--force-renderer-accessibility` | **yes**: `section`/`static`/`button` nodes with `tag` and `class` attributes, and the document's `URI` |

What's exposed with the flag, from fixture pages:

- A `<div>` with text children is exposed, with its `class` attribute. So
  are `aria-label`led and role'd divs and buttons. Text is exposed as
  `static` nodes.
- An **empty** `<div>`, even a visible styled one, and anything
  `aria-hidden`, is **dropped**. That's usually what a speaking indicator is:
  animated bars or a ring.
- A `<div>` holding only other `<div>`s can be dropped, with its children
  **lifted** to its parent. In one fixture, the tile holding the marker
  disappeared and the marker became the tile's sibling. So "the marker sits
  inside its tile", which is what `tileRootClasses` + `markerClasses` assume,
  doesn't always hold in the AT-SPI tree.

Windows reads the same Blink accessibility tree through UIA, so real Meet's
markers are probably not empty or hidden there. But I couldn't check that, or
check how real names are laid out inside tiles, without joining a real call.

### Window titles

A Meet tab's title is `Meet - abc-defg-hij`. Teams web titles and Zoom's
`Zoom Meeting` don't carry the speaker either. Titles can show that a meeting
is on, but not who is talking.

### PipeWire / PulseAudio stream levels

Each app or browser plays a call through **one** output stream: WebRTC mixes
every remote participant into it before playback. Per-stream levels can tell
"someone remote is talking" apart from silence, and the Notetaker's
system-audio capture already does that. They can't tell remote people apart.
No stream carries a name.

## Verdict, and what it would take

There's no reliable source on a stock Linux desktop, so the fork implements
nothing. Making it work would take all of these:

1. **A readable source.** Chrome (or Slack) must be started with
   `--force-renderer-accessibility`, for example in a local `.desktop`
   override. This has a real CPU cost on heavy pages, and it's the user's
   choice to make.
2. **Evidence from a real call.** Run
   `scripts/maint/probe-meeting-a11y.py --watch 1` during a Meet call with at
   least two other people. Check three things:
   - do `kssMZb` / `oZRSLe` (or the Teams/Slack classes) show up?
   - does the marker stay inside its tile?
   - where is the name: the tile's name, or a `static` child?

   Names are redacted by default, so the output is safe to share.
3. **Main-side patches.**
   - Add `linux` to the `I` platform set.
   - Make detection work on Linux. Either implement `GetMicrophoneHolders`
     from PipeWire `Stream/Input/Audio` nodes, or patch detection to ask the
     helper instead. Be careful: other code paths also consume
     `GetMicrophoneHolders` (meeting auto-detect and auto-stop), so a real
     answer changes more than speaker names. Grep every consumer before you
     ship it (see [patching-minified-js](patching-minified-js.md)).
4. **A helper poller.** It answers `StartSpeakerPolling` and
   `StopSpeakerPolling`. While polling, it finds the browser's `document web`
   whose URI is the meeting and walks it for the classes main sent. It emits
   `MeetingSpeakerChange` at least once a second. It sends `matched` only
   for exactly one speaking tile with a name, and `unknown` with
   `reason: "source_missing"` when the page isn't exposed. That way main
   falls back to "Them" exactly as today.
