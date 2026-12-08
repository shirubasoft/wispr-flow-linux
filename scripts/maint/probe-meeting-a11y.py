#!/usr/bin/env python3
"""probe-meeting-a11y.py -- what can AT-SPI read of a live meeting?

Read-only. Run it during a real Google Meet / Teams (web) / Slack huddle /
Zoom call to see whether the accessibility tree exposes what Wispr's
Windows/Mac helper reads for live speaker names: participant tiles and the
active-speaker marker. See docs/learnings/meeting-speaker-attribution.md.

    python3 -I scripts/maint/probe-meeting-a11y.py            # one sample
    python3 -I scripts/maint/probe-meeting-a11y.py --watch 2  # every 2s
    python3 -I scripts/maint/probe-meeting-a11y.py --dump     # whole meeting doc

Text is redacted by default (each name becomes "<n chars #hash>", so equal
names still look equal); pass --show-names to print it. Chrome and Electron
apps (Slack) only expose page content when started with
--force-renderer-accessibility; without it the meeting document shows
0 children.

It never clicks, focuses or changes anything: it only walks the tree.
Needs python3-gi with Atspi 2.0 (Ubuntu: gir1.2-atspi-2.0).
"""
import argparse
import hashlib
import re
import sys
import time
import warnings

import gi

gi.require_version("Atspi", "2.0")
from gi.repository import Atspi  # noqa: E402

warnings.filterwarnings("ignore", category=DeprecationWarning)

# Classes main/index.js passes to StartSpeakerPolling (Wispr 1.6.1710):
# markerClasses / tileRootClasses per platform.
WISPR_CLASSES = {
    "kssMZb": "meet/zoom speaking marker",
    "oZRSLe": "meet/teams/zoom tile root",
    "vdi-frame-occlusion": "teams speaking marker",
    "p-huddle_peer_tile__overlay--active_speaker": "slack speaking marker",
    "p-huddle_peer_tile": "slack tile root",
}
MEETING_URI = re.compile(
    r"^https://(meet\.google\.com|teams\.microsoft\.com|teams\.live\.com|app\.slack\.com)/"
)
NATIVE_APPS = re.compile(r"zoom|teams", re.I)


def redact(text, show):
    if show or not text:
        return text
    h = hashlib.sha1(text.encode()).hexdigest()[:6]
    return f"<{len(text)} chars #{h}>"


def attrs(o):
    try:
        return o.get_attributes() or {}
    except Exception:
        return {}


def doc_uri(o):
    try:
        # Deprecated in libatspi 2.52, but the replacement is not in its
        # Python binding yet.
        return (o.get_document_attributes() or {}).get("URI", "")
    except Exception:
        return ""


def walk(o, depth=0, max_depth=150):
    yield o, depth
    if depth >= max_depth:
        return
    try:
        n = o.get_child_count()
    except Exception:
        return
    for i in range(n):
        try:
            c = o.get_child_at_index(i)
        except Exception:
            continue
        if c is not None:
            yield from walk(c, depth + 1, max_depth)


def describe(o, depth, show, base=0):
    a = attrs(o)
    keep = {k: a[k] for k in ("tag", "class", "xml-roles") if k in a}
    name = redact((o.get_name() or "")[:80], show)
    return f"{'  ' * min(depth - base, 30)}{o.get_role_name()} {name!r} {keep}"


def probe_doc(doc, args):
    nodes = 0
    hits = []
    classes = 0
    for o, depth in walk(doc):
        nodes += 1
        cls = attrs(o).get("class", "")
        if cls:
            classes += 1
        for c in cls.split():
            if c in WISPR_CLASSES:
                hits.append((c, o, depth))
    print(f"    nodes={nodes} with-class={classes} children={doc.get_child_count()}")
    if doc.get_child_count() == 0:
        print("    page content not exposed: start the browser with --force-renderer-accessibility")
    for c, o, depth in hits:
        print(f"    HIT {c} ({WISPR_CLASSES[c]}) at depth {depth}:")
        for sub, d in walk(o, depth, depth + 6):
            print("      " + describe(sub, d, args.show_names, depth))
    if args.dump:
        for o, depth in walk(doc):
            print("    " + describe(o, depth, args.show_names))


def sample(args):
    desktop = Atspi.get_desktop(0)
    print(f"== {time.strftime('%H:%M:%S')}")
    for i in range(desktop.get_child_count()):
        app = desktop.get_child_at_index(i)
        if app is None:
            continue
        name = app.get_name() or ""
        docs = []
        frames = []
        for j in range(app.get_child_count()):
            w = app.get_child_at_index(j)
            if w is None:
                continue
            frames.append(redact(w.get_name() or "", args.show_names))
            for o, _ in walk(w, 0, 60):
                if o.get_role_name() == "document web":
                    docs.append(o)
        meeting_docs = [d for d in docs if args.uri.match(doc_uri(d))]
        hidden = [d for d in docs if d.get_child_count() == 0 and not doc_uri(d)]
        if hidden:
            print(f"app {name!r}: {len(hidden)} page(s) not exposed over AT-SPI"
                  " (start it with --force-renderer-accessibility)")
        if not meeting_docs and not NATIVE_APPS.search(name):
            continue
        print(f"app {name!r} pid={app.get_process_id()} frames={frames}")
        for d in meeting_docs:
            print(f"  document {doc_uri(d).split('?')[0]}")
            probe_doc(d, args)
        if NATIVE_APPS.search(name):
            for j in range(app.get_child_count()):
                w = app.get_child_at_index(j)
                if w is not None:
                    print(f"  native window {redact(w.get_name() or '', args.show_names)!r}")
                    probe_doc(w, args)


def main():
    p = argparse.ArgumentParser(description=__doc__.split("\n")[0])
    p.add_argument("--watch", type=float, metavar="SECS", help="sample repeatedly")
    p.add_argument("--dump", action="store_true", help="print every node of meeting documents")
    p.add_argument("--show-names", action="store_true", help="do not redact text")
    p.add_argument("--uri", type=re.compile, default=MEETING_URI,
                   help="regex for meeting document URIs (default: Meet, Teams, Slack)")
    args = p.parse_args()
    while True:
        sample(args)
        if not args.watch:
            return 0
        time.sleep(args.watch)


if __name__ == "__main__":
    sys.exit(main())
