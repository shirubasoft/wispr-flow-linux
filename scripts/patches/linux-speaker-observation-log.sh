#!/usr/bin/env bash
#===============================================================================
# linux-speaker-observation-log.sh -- let live speaker names from Google Meet
# reach the Notetaker's speaker naming on Linux, in the Wispr Flow main bundle
# (.webpack/main/index.js).
#
# WHY THIS PATCH EXISTS
# ---------------------
# On Windows and Mac, Wispr's native helper reads the meeting app and sends
# MeetingSpeakerChange events: who is speaking, and the participant names.
# Main uses them twice:
#
#   1. axSpeakerTracker stamps the speaker's name on each remote transcript
#      line (live.ndjson);
#   2. the session's speaker observation log records every event. After the
#      call that log is what turns the refined "Speaker 1" / "Speaker 2" into
#      real names.
#
# Since helper v0.1.9 the Linux helper sends MeetingSpeakerChange too, from a
# Google Meet browser extension (see the helper's src/meet/). (1) works as is:
# the handler has no platform check. (2) never happens, because the log is
# opened only by the speaker poller's onStarted callback
# (initSpeakerObservationLog), and the poller starts only on darwin/win32
# (I=new Set(["darwin","win32"])) after it finds the meeting app among the
# microphone holders, which the Linux helper cannot list.
#
# THE PATCH
# ---------
# In the MeetingSpeakerChange handler, right after its own
# notetakerAutoDetectParticipantNamesEnabled check, open the log on Linux if
# the session doesn't have one yet:
#
#   /*WISPR_LINUX_SPEAKER_OBSERVATION_LOG*/try{const W=<sessions>,S=W.session;
#     "linux"===process.platform&&S&&S.speakerAttributionEnabled&&
#     !S.speakerObservationLog&&W.initSpeakerObservationLog(S,"google_meet",
#     "chrome")}catch(e){}
#
# That is exactly what onStarted does for a Meet tab in Chrome, minus the
# consent-chat side effects (no message is posted into the meeting). The
# helper's only source is Google Meet, hence the fixed platform. The anchor is
# the handler's own log string ("Dropping MeetingSpeakerChange") and the pref
# check that follows it; the session manager's minified name is captured from
# the getActiveAxSpeakerTracker() call in the same handler.
#
# Usage: linux-speaker-observation-log.sh <path-to-.webpack/main/index.js>
#===============================================================================
set -euo pipefail

# shellcheck source=scripts/patches/_lib.sh
source "$(dirname "${BASH_SOURCE[0]}")/_lib.sh"
patch_begin "WISPR_LINUX_SPEAKER_OBSERVATION_LOG" "${1:-}"

python3 - "$BUNDLE" "$MARKER" <<'PY'
import io, re, sys

path, marker = sys.argv[1], sys.argv[2]
with io.open(path, "r", encoding="utf-8", errors="surrogateescape") as f:
	src = f.read()

ID = r'[A-Za-z_$][\w$]*'
pat = re.compile(
	r'const (' + ID + r')=(' + ID + r')\.activeMeetingSession'
	r'\.getActiveAxSpeakerTracker\(\);'
	r'if\(!\1\)return ' + ID + r'\(\)\.sensitive\('
	r'"Dropping MeetingSpeakerChange[^"]*"\),' + ID + r'\(' + ID + r'\.uuid\);'
	r'const ' + ID + r'=' + ID + r'\.payload;'
	r'if\(!\([^;]*?notetakerAutoDetectParticipantNamesEnabled\?\?1\)\)'
	r'return ' + ID + r'\(' + ID + r'\.uuid\);'
)
hits = list(pat.finditer(src))
if len(hits) != 1:
	sys.exit(f"ERROR: expected 1 MeetingSpeakerChange handler, found {len(hits)}")
m = hits[0]
mgr = m.group(2)
inject = (
	'/*' + marker + '*/'
	'try{const __wisprSpkW=' + mgr + '.activeMeetingSession,'
	'__wisprSpkS=__wisprSpkW.session;'
	'"linux"===process.platform&&__wisprSpkS'
	'&&__wisprSpkS.speakerAttributionEnabled'
	'&&!__wisprSpkS.speakerObservationLog'
	'&&__wisprSpkW.initSpeakerObservationLog(__wisprSpkS,"google_meet","chrome")'
	'}catch(__wisprSpkErr){}'
)
src = src[:m.end()] + inject + src[m.end():]

with io.open(path, "w", encoding="utf-8", errors="surrogateescape") as f:
	f.write(src)
print("Patched: MeetingSpeakerChange opens the speaker observation log on Linux.")
PY

# --- Verify the result --------------------------------------------------------
patch_verify_marker
patch_expect_shape -qF \
	'initSpeakerObservationLog(__wisprSpkS,"google_meet","chrome")' \
	-- 'observation-log opener not in expected form.'
if [[ "$(grep -cF -- "$MARKER" "$BUNDLE")" -ne 1 ]]; then
	echo "ERROR: marker present more than once. Restoring backup." >&2
	patch_restore
	exit 1
fi

patch_finish "MeetingSpeakerChange opens the speaker observation log on Linux in $BUNDLE"
