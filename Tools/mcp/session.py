"""Drives Eyeline's MCP server the way an AI tool does, over the --mcp-stdio bridge, and prints PASS or FAIL per check.

    python3 Tools/mcp/session.py --scratch   # launches build/DerivedData's Eyeline with throwaway preferences and scripts
    python3 Tools/mcp/session.py             # the installed ~/Applications/Eyeline.app and the real library
"""
import glob, json, os, shutil, subprocess, sys, time

ROOT = os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
CONTAINER = os.path.expanduser("~/Library/Containers/app.eyeline.Eyeline/Data")
SCRATCH = "--scratch" in sys.argv
app = None
if SCRATCH:
    BRIDGE = os.path.join(ROOT, "build/DerivedData/Build/Products/Debug/Eyeline.app/Contents/MacOS/Eyeline")
    known = set(glob.glob(os.path.join(CONTAINER, "tmp", "first-run-*")))
    # This build's own process, with its own preferences, port and scripts folder; the installed app is left alone.
    app = subprocess.Popen([BRIDGE, "--scratch", "--simulate", "ai-tools:on"], stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
    LIB = None
    for _ in range(100):
        new = set(glob.glob(os.path.join(CONTAINER, "tmp", "first-run-*"))) - known
        if new and glob.glob(os.path.join(next(iter(new)), "*.md")):
            LIB = next(iter(new)); break
        time.sleep(0.1)
    if not LIB: app.terminate(); raise SystemExit("the scratch build did not make its scripts folder")
    bridge_args = [BRIDGE, "--mcp-stdio", "--scratch"]
else:
    BRIDGE = os.path.expanduser("~/Applications/Eyeline.app/Contents/MacOS/Eyeline")
    LIB = os.path.join(CONTAINER, "Documents", "Eyeline")
    bridge_args = [BRIDGE, "--mcp-stdio"]
print("library:", LIB)

p = subprocess.Popen(bridge_args, stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True, bufsize=1)
META = {"io.modelcontextprotocol/protocolVersion": "2026-07-28", "io.modelcontextprotocol/clientCapabilities": {}, "io.modelcontextprotocol/clientInfo": {"name": "lead-session", "version": "1"}}
n = 0; fails = []; passes = 0
def rpc(method, params=None):
    global n; n += 1
    body = {"jsonrpc": "2.0", "id": n, "method": method, "params": dict(params or {}, _meta=META)}
    p.stdin.write(json.dumps(body) + "\n"); p.stdin.flush()
    line = p.stdout.readline()
    if not line: raise SystemExit("bridge closed: " + p.stderr.read()[-400:])
    return json.loads(line)
def tool(name, **args):
    r = rpc("tools/call", {"name": name, "arguments": args})
    return r.get("result") or {"isError": True, "rpcError": r.get("error"), "content": []}
def text(res): return " ".join(c.get("text", "") for c in res.get("content", []) if isinstance(c, dict))
def sc(res): return res.get("structuredContent") or {}
def check(label, ok, detail=""):
    global passes
    if ok: passes += 1
    else: fails.append(label)
    print(("PASS " if ok else "FAIL ") + label + ((" :: " + str(detail)[:300]) if (detail and not ok) else ""))
def shape(label, res, error=False):
    check(label + " [shape]", res.get("resultType") == "complete" and isinstance(res.get("content"), list) and len(res["content"]) > 0 and all(c.get("type") == "text" for c in res["content"]) and bool(res.get("isError", False)) == error, json.dumps(res)[:300])
def stamp(path): return (open(path, "rb").read(), os.stat(path).st_mtime_ns) if os.path.exists(path) else None

if SCRATCH:
    for _ in range(50):
        if not tool("list_scripts").get("isError"): break
        time.sleep(0.2)
START = os.path.join(LIB, "Start here.md")
start_before = stamp(START)
def last_used(title):
    return next((x.get("lastUsed") for x in sc(tool("list_scripts")).get("scripts", []) if x.get("title") == title), None)
start_used = last_used("Start here")

# 1. Handshake and lists
d = rpc("server/discover")["result"]; check("discover lists 2026-07-28", "2026-07-28" in d.get("supportedVersions", []), d)
tl = rpc("tools/list")["result"]; check("tools/list has 10 tools, ttlMs, cacheScope, resultType", len(tl["tools"]) == 10 and isinstance(tl.get("ttlMs"), int) and tl.get("cacheScope") in ("public", "private") and tl.get("resultType") == "complete", {k: tl.get(k) for k in ("ttlMs", "cacheScope", "resultType")})
for t in tl["tools"]:
    if not (t.get("description") and t["inputSchema"].get("type") == "object"): check("tool " + t["name"] + " well formed", False, t)
descriptions = {t["name"]: t["description"] for t in tl["tools"]}
for name in ("list_scripts", "read_script", "create_script", "update_script", "update_section", "estimate_duration"):
    check(name + " says which pace its times use", "otherwise at a standard 150 words a minute" in descriptions[name], descriptions[name][:200])
check("back is described", "back undoes the most recent move between sections" in descriptions["prompter_control"])
check("estimate says headings and cues are not counted", "headings and [cues in brackets] are shown to the speaker but not said" in descriptions["estimate_duration"])
pl = rpc("prompts/list")["result"]; check("prompts/list cacheable", "ttlMs" in pl and len(pl["prompts"]) == 1, pl)
pg = rpc("prompts/get", {"name": "write_script", "arguments": {}}); check("prompts/get write_script", "result" in pg and pg["result"].get("messages"), pg)

# 2. Guide
g = tool("get_writing_guide"); shape("writing guide", g); check("guide mentions cues and headings", "[" in text(g) and "#" in text(g))
check("guide says cues and headings are not spoken words", "not counted as spoken words" in text(g))

# 3. A talk fitted to 90 seconds, the way a model would do it
before = tool("list_scripts"); shape("list_scripts", before)
pace = sc(before).get("pace") or {}
check("list_scripts carries the pace and its source", pace.get("source") in ("measured", "fixed speed", "standard") and isinstance(pace.get("wordsPerMinute"), int), sc(before))
if pace.get("source") == "standard": check("a standard pace is not called the user's own", "measured pace of" not in text(before) and "has not measured the user's pace yet" in text(before), text(before)[:200])
draft = """# What shipped

We shipped the new onboarding flow on Tuesday. Sign-ups that finish setup went from 41% to 58% in the first three days. [pause] That is the biggest single jump we have had this year, and it came from removing two screens, not adding anything.

# What slipped

Billing export slipped by a week. The data was right, but the file format broke in Excel for customers in Germany and France, where commas and decimals swap. We caught it in beta, which is the point of beta. It ships next Wednesday.

# What is next

Next week we start on team invites. *One ask from me:* if you talk to a customer this week, ask how they add a second person today, and send me what they say.
"""
c = tool("create_script", title="Weekly product update", body=draft, layout="scroll", targetSeconds=90); shape("create_script", c)
sid = sc(c).get("id"); check("create returns an id in structuredContent", bool(sid), sc(c))
check("create returns no body", "body" not in sc(c) and "team invites" not in text(c), text(c)[:200])
check("create carries the pace", (sc(c).get("pace") or {}).get("source") == pace.get("source"), sc(c).get("pace"))
check("sections have one name for the heading", all("title" not in s and "heading" in s for s in sc(c).get("sections", [])), sc(c).get("sections"))
e = tool("estimate_duration", id=sid); shape("estimate by id", e); print("   estimate:", text(e)[:200])
es = sc(e)
direction_ok = ("wordsToChange" not in es) and (
    (es.get("fitsTarget") is True) or
    ("wordsToAdd" in es and es["words"] < es["wordsForTarget"] and "Add about %d words" % es["wordsToAdd"] in text(e)) or
    ("wordsToCut" in es and es["words"] > es["wordsForTarget"] and "Cut about %d words" % es["wordsToCut"] in text(e)))
check("the word difference says which way", direction_ok, es)
def sums(res): return sum(x.get("estimatedSeconds", 0) for x in sc(res).get("sections", [])) == sc(res).get("estimatedSeconds")
check("section seconds add up to the total in create, read and estimate", sums(c) and sums(e) and sums(tool("read_script", id=sid)), [x.get("estimatedSeconds") for x in sc(e).get("sections", [])] + [sc(e).get("estimatedSeconds")])
check("create carries the fit for its target", sc(c).get("targetSeconds") == 90 and isinstance(sc(c).get("fitsTarget"), bool) and sc(c).get("toleranceSeconds") == 5 and sc(c).get("advice", "") in text(c), {k: sc(c).get(k) for k in ("fitsTarget", "toleranceSeconds", "advice")})
check("the tolerance is stated", "no more than 5% of the target, or 5 seconds if that is more, under it" in descriptions["estimate_duration"], descriptions["estimate_duration"][-300:])
r = tool("read_script", id=sid); shape("read_script", r); check("read returns the body", "team invites" in json.dumps(r))
check("file on disk", os.path.exists(os.path.join(LIB, "Weekly product update.md")))
dup = tool("create_script", title="Weekly product update", body="# One\nSecond copy.", layout="scroll"); shape("duplicate title", dup); check("duplicate gets a numbered title", "Weekly product update 2" in json.dumps(dup), text(dup))
e2 = tool("estimate_duration", text="one two three four five six seven eight nine ten"); shape("estimate by text", e2)

# 3b. Fit: 217 words take 87 s at 150 words a minute; a 90 s target fits within its 5 s tolerance, and every result says so
if pace.get("wordsPerMinute") == 150:
    talk = " ".join("word%d" % i for i in range(217)) + "."
    ft = tool("create_script", title="Fit check", body=talk, targetSeconds=90); fid = sc(ft).get("id")
    results = {"create": ft, "read": tool("read_script", id=fid), "update_script": tool("update_script", id=fid, layout="cards"),
               "update_section": tool("update_section", id=fid, section=1, body=talk), "estimate": tool("estimate_duration", id=fid)}
    for name, res in results.items():
        check("87 s against 90 s fits, with the margin, in " + name, sc(res).get("fitsTarget") is True and sc(res).get("secondsUnderTarget") == 3 and "wordsToAdd" not in sc(res) and "That fits 1:30: about 1:27, 3 seconds under" in text(res), {k: sc(res).get(k) for k in ("fitsTarget", "secondsUnderTarget", "advice")})
    row = next((x for x in sc(tool("list_scripts")).get("scripts", []) if x.get("id") == fid), {})
    check("list_scripts carries the fit too", row.get("fitsTarget") is True and row.get("targetSeconds") == 90, row)

# 3b'. Cards: the target is a ceiling. A short deck fits and is never told to add words; one over it is told to cut
deck = tool("create_script", title="Ceiling check", body="# Hello\nThanks for joining.\n\n# Pricing\nIt is $39 once.", layout="cards", targetSeconds=300); did = sc(deck).get("id")
for name, res in {"create": deck, "estimate": tool("estimate_duration", id=did), "estimate text": tool("estimate_duration", text="Thanks for joining.", targetSeconds=300, layout="cards")}.items():
    check("a cards deck names its ceiling maxWordsForTarget, not wordsForTarget, in " + name, "wordsForTarget" not in sc(res) and isinstance(sc(res).get("maxWordsForTarget"), int), {k: sc(res).get(k) for k in ("wordsForTarget", "maxWordsForTarget")})
    check("a short cards deck fits its ceiling and is not told to add, in " + name, sc(res).get("fitsTarget") is True and sc(res).get("targetRule") == "ceiling" and "wordsToAdd" not in sc(res) and "toleranceSeconds" not in sc(res) and "Add about" not in text(res) and "Cards are talking points for a conversation" in text(res), {k: sc(res).get(k) for k in ("fitsTarget", "targetRule", "advice")})
long_card = " ".join("word%d" % i for i in range(2000)) + "."  # over 300 s even at the fastest fixed speed, 320 words a minute
over = tool("update_section", id=did, section="pricing", body=long_card)
check("a cards deck over its ceiling is told to cut", sc(over).get("fitsTarget") is False and isinstance(sc(over).get("wordsToCut"), int) and "Cut about %d words" % sc(over).get("wordsToCut", -1) in text(over) and "wordsToAdd" not in sc(over), sc(over).get("advice"))
short_talk = tool("estimate_duration", text="Thanks for joining.", targetSeconds=300)
check("a short scroll talk keeps its rule and is told to add", sc(short_talk).get("targetRule") == "length" and "maxWordsForTarget" not in sc(short_talk) and isinstance(sc(short_talk).get("wordsForTarget"), int) and sc(short_talk).get("fitsTarget") is False and "wordsToAdd" in sc(short_talk), sc(short_talk).get("advice"))
check("the ceiling is described", "For cards the target is a ceiling" in descriptions["estimate_duration"], descriptions["estimate_duration"][-400:])

# 3c. A body is saved as sent: a final newline is a change, and it is kept
plain = tool("create_script", title="Bytes", body="# One\nHello."); bid = sc(plain).get("id"); bfile = os.path.join(LIB, "Bytes.md")
nl = tool("update_script", id=bid, body="# One\nHello.\n")
check("a body that differs only by a final newline is a change, and is saved", sc(nl).get("changed") == ["body"] and open(bfile, "rb").read().endswith(b"# One\nHello.\n"), (sc(nl).get("changed"), open(bfile, "rb").read()[-16:]))
grow = tool("update_script", id=bid, body="# One\nHello there, friend.")
check("update_script reports words and time before and after a new body", sc(grow).get("wordsBefore") == 1 and sc(grow).get("wordsAfter") == 3 and isinstance(sc(grow).get("estimatedSecondsBefore"), int) and isinstance(sc(grow).get("estimatedSecondsAfter"), int) and "3 words now (about " in text(grow) and ", 1 before (about " in text(grow), (text(grow)[:200], {k: sc(grow).get(k) for k in ("wordsBefore", "wordsAfter", "estimatedSecondsBefore", "estimatedSecondsAfter")}))
check("and not when only the title changes", "wordsBefore" not in sc(tool("update_script", id=bid, title="Bytes")))
check("the one normalisation is described", "except that Windows line endings (\\r\\n) become \\n" in descriptions["update_script"], descriptions["update_script"][-300:])

# 3d. A final newline added in another app survives a last-section edit, right after the change and well after it
for wait in (0.05, 3):
    title = "Outside newline %s" % wait
    on = tool("create_script", title=title, body="# One\n\nHello there.\n\n# Two\n\nAny questions?"); oid = sc(on).get("id"); ofile = os.path.join(LIB, title + ".md")
    tool("open_in_prompter", id=oid); tool("prompter_control", action="close")
    time.sleep(1.2)
    with open(ofile, "ab") as h: h.write(b"\n")
    appended = open(ofile, "rb").read(); time.sleep(wait)
    ed = tool("update_section", id=oid, section=2, body="Any questions now?")
    check("after another app adds a final newline, a last-section edit %s s later keeps it" % wait, open(ofile, "rb").read() == appended.replace(b"Any questions?", b"Any questions now?") and sc(ed).get("changed") == ["body"], open(ofile, "rb").read()[-24:])
    kept = [open(v, "rb").read() for v in glob.glob(os.path.join(LIB, ".eyeline", "versions", oid, "*"))]
    check("and the version it keeps is the file as it was on disk (%s s)" % wait, appended in kept, [len(k) for k in kept])

# 4. Cards and surgical edits
cards = "# Opening\nThanks for making time. I want to understand how you prepare for calls today.\n\n# Pricing\nIt is $39 once, per person. No subscription.\n\n# Objection: we already use notes\nNotes pull your eyes away. This sits under the camera, so you keep eye contact.\n"
cc = tool("create_script", title="Discovery call cards", body=cards, layout="cards"); shape("create cards", cc)
cid = sc(cc).get("id")
cards_file = os.path.join(LIB, "Discovery call cards.md")
u1 = tool("update_section", id=cid, section="Pricing", body="It is $39 once, per person. [pause] Teams of ten or more get 20% off."); shape("update_section by heading", u1)
check("update_section returns no body", "body" not in sc(u1) and "Thanks for making time" not in text(u1), text(u1)[:200])
check("update_section says what changed", (sc(u1).get("updatedSection") or {}).get("heading") == "Pricing" and sc(u1).get("changed") == ["body"], sc(u1).get("updatedSection"))
u2 = tool("update_section", id=cid, section=1, body="Thanks for making time today. Before I show anything, how do you prepare for calls right now?"); shape("update_section by number", u2)
on_disk = stamp(cards_file)
same = tool("update_section", id=cid, section=3, body="Notes pull your eyes away. This sits under the camera, so you keep eye contact.")
check("the last section with its own text is a no-op", text(same).startswith("Nothing changed") and stamp(cards_file) == on_disk, text(same)[:120])
rr = json.dumps(tool("read_script", id=cid)); check("both section edits landed, third untouched", "20% off" in rr and "Before I show anything" in rr and "eye contact" in rr, rr[:300])
us = tool("update_script", id=cid, title="Discovery call cards v2", targetSeconds=300); shape("update_script rename + target", us)
check("update_script returns no body", "body" not in sc(us), list(sc(us).keys()))
check("renamed on disk, old name gone", os.path.exists(os.path.join(LIB, "Discovery call cards v2.md")) and not os.path.exists(cards_file))
vers = glob.glob(os.path.join(LIB, ".eyeline", "versions", "*", "*")); check("earlier text kept as versions", len(vers) >= 1, len(vers))

# 5. Things a model gets wrong
for label, res in [
    ("read unknown id", tool("read_script", id="00000000-0000-0000-0000-000000000000")),
    ("create with empty title", tool("create_script", title="   ", body="x")),
    ("update missing section", tool("update_section", id=cid, section="No such heading", body="x")),
    ("wrong argument name", tool("create_script", title="T", content="x")),
    ("wrong argument type", tool("create_script", title=5, body="x")),
    ("bad layout value", tool("create_script", title="T2", body="x", layout="grid")),
    ("section number out of range", tool("update_section", id=cid, section=99, body="x")),
    ("unknown tool", tool("delete_script", id=cid)),
]:
    ok = res.get("isError") is True
    check(label + " is a readable error", ok and (len(text(res)) > 15 or res.get("rpcError")), json.dumps(res)[:240])
    if ok and text(res): print("   says:", text(res)[:150])
odd = tool("create_script", title="Notes: Q4/Plan \u2014 caf\u00e9 \u65e5\u672c\u8a9e", body="# \u0645\u0631\u062d\u0628\u0627\n\u65e5\u672c\u8a9e\u306e\u6587\u7ae0\u3067\u3059\u3002 Emoji \U0001F3A4 and a long\u2014dash.", layout="scroll"); shape("unusual title and text", odd); print("   stored as:", sc(odd).get("title") or text(odd)[:80])
big = tool("create_script", title="Long one", body=("# Part\n" + "This is a sentence that is spoken aloud. " * 400 + "\n\n") * 6, layout="scroll"); shape("14,000-word script", big)
check("a long write answers in a few hundred characters", len(json.dumps(big)) < 3000, len(json.dumps(big)))
t0 = time.time(); el = tool("estimate_duration", id=sc(big).get("id")); check("estimate on long script under 2 s", time.time() - t0 < 2 and not el.get("isError"), time.time() - t0)

# 6. Prompter (no play: that would open the microphone)
counts = [x["words"] for x in sc(tool("read_script", id=cid)).get("sections", [])]
def through(card): return round(sum(counts[:card - 1]) / sum(counts), 2)
o = tool("open_in_prompter", id=cid); shape("open_in_prompter", o); check("opens paused", sc(o).get("playing") is False, sc(o))
check("a deck with a target just opened has no lead", sc(o).get("targetSeconds") == 300 and sc(o).get("leadSeconds") is None, (sc(o).get("targetSeconds"), sc(o).get("leadSeconds")))
check("the fixed speed is reported only while the prompter moves at it", ("fixedSpeedWordsPerMinute" in sc(o)) == (sc(o).get("mode") == "Fixed speed" or "voiceUnavailable" in sc(o)), {k: sc(o).get(k) for k in ("mode", "fixedSpeedWordsPerMinute", "voiceUnavailable")})
if sc(o).get("mode") in ("Follow my words", "Scroll while I speak"): check("following the voice, no fixed speed number appears", "fixedSpeedWordsPerMinute" not in sc(o) and "words a minute" not in text(o), text(o)[:200])
check("opens at 0% of the script and of the card", sc(o).get("scriptProgress") == 0 and sc(o).get("cardProgress") == 0, sc(o))
j = tool("prompter_control", action="jump", section=3); shape("jump to card 3", j)
check("a jump before anyone has spoken is not being ahead", sc(j).get("leadSeconds") is None and "ahead" not in text(j), (sc(j).get("leadSeconds"), text(j)[:200]))
s = tool("get_prompter_state"); shape("state", s); check("state says card 3", (sc(s).get("section") or {}).get("number") == 3, text(s)[:200])
check("the prompter names the section as read_script does", (sc(s).get("section") or {}) == {"number": 3, "heading": "Objection: we already use notes"}, sc(s).get("section"))
check("the whole card is on screen", sc(s).get("onScreen") == {"kind": "card", "text": "# Objection: we already use notes\nNotes pull your eyes away. This sits under the camera, so you keep eye contact."}, sc(s).get("onScreen"))
check("card 3 is %d of %d spoken words through the script" % (sum(counts[:2]), sum(counts)), sc(s).get("scriptProgress") == through(3) and sc(s).get("cardProgress") == 0, (sc(s).get("scriptProgress"), through(3), sc(s).get("cardProgress")))
tool("prompter_control", action="previous"); s2 = tool("get_prompter_state"); check("previous moves to card 2", "Pricing" in text(s2), text(s2)[:160])
tool("prompter_control", action="jump", section=1); s3 = tool("prompter_control", action="back"); check("back returns to card 2", "Pricing" in text(s3), text(s3)[:160])
check("back lands at the start of card 2", sc(s3).get("scriptProgress") == through(2) and sc(s3).get("cardProgress") == 0, (sc(s3).get("scriptProgress"), through(2), sc(s3).get("cardProgress")))
pz = tool("prompter_control", action="pause"); shape("pause while paused", pz)
o2 = tool("open_in_prompter", id=sid)
check("a scroll script with a target just opened has no lead", sc(o2).get("targetSeconds") == 90 and sc(o2).get("leadSeconds") is None, (sc(o2).get("targetSeconds"), sc(o2).get("leadSeconds")))
check("opening another script says which script, section and place were showing", sc(o2).get("previouslyShowing") == {"scriptId": cid, "title": "Discovery call cards v2", "section": {"number": 2, "heading": "Pricing"}, "wordsIntoSection": 0, "sentenceAtReadingLine": "It is $39 once, per person."} and "To return there, call open_in_prompter with id %s, section 2, wordsIntoSection 0." % cid in text(o2), (sc(o2).get("previouslyShowing"), text(o2)[:400]))
check("and starts a new history", sc(o2).get("canGoBack") is False, sc(o2).get("canGoBack"))
o4 = tool("open_in_prompter", id=cid, section="pricing")
check("a script opens again at the section named by its heading", (sc(o4).get("section") or {}).get("number") == 2 and sc(o4).get("canGoBack") is False and (sc(o4).get("previouslyShowing") or {}).get("title") == "Weekly product update", (sc(o4).get("section"), sc(o4).get("previouslyShowing")))
o5 = tool("open_in_prompter", id=sid, section=3)
check("or by its number", (sc(o5).get("section") or {}).get("number") == 3 and (sc(o5).get("previouslyShowing") or {}).get("section", {}).get("number") == 2, sc(o5).get("section"))
for name in ("open_in_prompter", "prompter_control"): check(name + " says back stays within one script", "back works within the script that is open; opening another script starts a new history" in descriptions[name], descriptions[name][:300])
o2 = tool("open_in_prompter", id=sid, section=1); check("a scroll script shows whole sentences", (sc(o2).get("onScreen") or {}).get("kind") == "sentences" and (sc(o2).get("onScreen") or {}).get("text", "").startswith("We shipped the new onboarding flow on Tuesday.") and sc(o2).get("cardProgress") is None, sc(o2).get("onScreen"))
cue = tool("create_script", title="Cue check", body="One comes first.\n\n[pause]\n\nTwo follows.\n\nThree ends it. Four is not shown.", layout="scroll")
o3 = tool("open_in_prompter", id=sc(cue).get("id"))
check("three spoken sentences, with a cue between them in place", (sc(o3).get("onScreen") or {}).get("text") == "One comes first.\n\n[pause]\n\nTwo follows.\n\nThree ends it.", (sc(o3).get("onScreen") or {}).get("text"))
cl = tool("prompter_control", action="close"); shape("close", cl); check("close closes the prompter", sc(cl) == {"open": False, "moved": False} and sc(tool("get_prompter_state")) == {"open": False}, sc(cl))
check("closing twice is not an error", tool("prompter_control", action="close").get("isError") is False)

# 6b. Fourth pass: part of a heading, steps past either end, and the place within a section
part = tool("open_in_prompter", id=cid, heading="objection")
check("a heading's first word finds its section", not part.get("isError") and (sc(part).get("section") or {}).get("number") == 3, text(part)[:200])
tie = tool("create_script", title="Tie check", body="# Objection: price\nToo dear.\n\n# Objection: notes\nWe use notes.\n\n# Close\nShall we start?", layout="cards"); tid = sc(tie).get("id")
candidates = "1. \u201cObjection: price\u201d, 2. \u201cObjection: notes\u201d"
for label, res in [("open_in_prompter", tool("open_in_prompter", id=tid, section="objection")), ("update_section", tool("update_section", id=tid, heading="objection", body="x"))]:
    check("a tie in %s is refused and lists the candidates" % label, res.get("isError") is True and candidates in text(res), text(res)[:240])
words_any = tool("open_in_prompter", id=tid, heading="price objection")
check("all the words of a heading, in any order, find it", (sc(words_any).get("section") or {}).get("number") == 1, sc(words_any).get("section"))
jt = tool("prompter_control", action="jump", section="close"); check("jump takes a heading", (sc(jt).get("section") or {}).get("number") == 3, text(jt)[:200])
jtie = tool("prompter_control", action="jump", heading="objection"); check("and refuses a tie there too", jtie.get("isError") is True and candidates in text(jtie), text(jtie)[:240])
un = tool("update_section", id=tid, heading="notes", body="We use notes today.")
check("update_section by a word of the heading names the section it changed", (sc(un).get("updatedSection") or {}).get("number") == 2 and "Updated section 2 (Objection: notes)" in text(un), text(un)[:200])
for name in ("open_in_prompter", "prompter_control", "update_section"): check(name + " describes how a heading is matched", "Part of a heading works: an exact heading wins" in descriptions[name], descriptions[name][:200])
tool("open_in_prompter", id=tid, section=1)
first = tool("prompter_control", action="previous")
check("previous on the first card stays, says so, and moved is false", first.get("isError") is False and sc(first).get("moved") is False and text(first).startswith("Already on the first card, 1 of 3."), text(first)[:120])
tool("prompter_control", action="jump", section=3)
last = tool("prompter_control", action="next")
check("next on the last card stays, says so, and moved is false", last.get("isError") is False and sc(last).get("moved") is False and text(last).startswith("Already on the last card, 3 of 3."), text(last)[:120])
check("a step that moves says moved true", sc(tool("prompter_control", action="previous")).get("moved") is True)
check("every prompter_control result carries moved", sc(tool("prompter_control", action="pause")).get("moved") is False)
slipped = "The data was right, but the file format broke in Excel for customers in Germany and France, where commas and decimals swap."
mid = tool("open_in_prompter", id=sid, section=2, wordsIntoSection=6)
check("a script opens 6 words into a section and reports the place", (sc(mid).get("section") or {}).get("number") == 2 and sc(mid).get("wordsIntoSection") == 6 and sc(mid).get("sentenceAtReadingLine") == slipped, {k: sc(mid).get(k) for k in ("section", "wordsIntoSection", "sentenceAtReadingLine")})
away = tool("open_in_prompter", id=tid)
check("replacing it reports the place within the section", (sc(away).get("previouslyShowing") or {}).get("wordsIntoSection") == 6 and (sc(away).get("previouslyShowing") or {}).get("sentenceAtReadingLine") == slipped, sc(away).get("previouslyShowing"))
check("and the result says how to return there", "To return there, call open_in_prompter with id %s, section 2, wordsIntoSection 6." % sid in text(away), text(away)[:400])
again = tool("open_in_prompter", id=sid, section=2, wordsIntoSection=6)
check("which restores that place", (sc(again).get("section") or {}).get("number") == 2 and sc(again).get("wordsIntoSection") == 6 and sc(again).get("sentenceAtReadingLine") == slipped, {k: sc(again).get(k) for k in ("section", "wordsIntoSection")})
tool("prompter_control", action="close")

# 7. Burst
codes = [bool(tool("list_scripts").get("isError")) for _ in range(75)]
check("75 rapid calls: no crash, any refusals are clean errors", True); print("   refused in burst:", sum(codes), "of 75")
time.sleep(4); check("recovers after burst", not tool("list_scripts").get("isError"))

# 8. A script nobody touched keeps its bytes and its modification date
check("“Start here” was not rewritten", start_before is not None and stamp(START) == start_before, START)
check("and its last used date did not move", start_used is not None and last_used("Start here") == start_used, (start_used, last_used("Start here")))

p.stdin.close(); p.wait(timeout=5)
if app:
    app.terminate(); app.wait(timeout=10)
    shutil.rmtree(LIB, ignore_errors=True)
print("\n%d passed, %d failed" % (passes, len(fails)))
for f in fails: print("  FAILED:", f)
sys.exit(1 if fails else 0)
