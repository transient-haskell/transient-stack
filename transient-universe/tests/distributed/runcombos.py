#!/usr/bin/env python3
# usage: runcombos.py <port>   : drives MinputCombos.hs with curl, one session per case
# Every response must end by itself (no timeout), with exactly one last chunk, and have the expected messages.
import subprocess, sys, time, re, os
port = sys.argv[1]
fails = 0

def get(jar, path):
    t = time.time()
    r = subprocess.run(["curl", "-s", "--raw", "-N", "-m", "6", "-c", jar, "-b", jar, f"http://127.0.0.1:{port}/{path}"],
                       capture_output=True)
    raw = r.stdout
    ends = len(re.findall(rb"(?:^|\r\n)0\r\n\r\n", raw))
    lines = [l for l in raw.decode(errors="replace").split("\n") if l.startswith('{') or l.startswith('"')]
    msgs = []
    for l in lines:
        m = re.search(r'"msg":"([^"]*)"', l)
        msgs.append(m.group(1) if m else l.strip().strip('"'))
    return r.returncode, ends, msgs, time.time() - t

def case(name, steps):
    global fails
    jar = f"/tmp/combo-{port}-{name}"
    if os.path.exists(jar): os.remove(jar)
    steps = [("start/S0/u", None)] + steps
    for path, expected in steps:
        code, ends, msgs, secs = get(jar, path)
        bad = []
        if code != 0: bad.append(f"did not end (curl {code})")
        if ends != 1: bad.append(f"{ends} last chunks")
        if expected is not None and sorted(msgs) != sorted(expected): bad.append(f"expected {expected}")
        tag = "FAIL " + "; ".join(bad) if bad else "ok  "
        if bad: fails += 1
        shown = msgs if expected is not None else f"{len(msgs)} messages"
        print(f"{name:8} {path:14} {secs:4.2f}s {tag} -> {shown}")

case("seq",    [("a1/u", ["a2"]), ("a2/u", ["a-end"]), ("a-end/u", [])])
case("alt1",   [("b1/u", ["b-after"]), ("b-after/u", [])])
case("alt2",   [("b2/u", ["b-after"]), ("b-after/u", [])])
case("mix1",   [("m1/u", ["m2a", "m2b"]), ("m2a/u", ["m3"]), ("m3/u", ["m4a", "m4b"]), ("m4a/u", ["m done"])])
case("mix2",   [("m1/u", ["m2a", "m2b"]), ("m2b/u", ["m3"]), ("m3/u", ["m4a", "m4b"]), ("m4b/u", ["m done"])])
case("chainC", [("c1/u", ["c2"]), ("c2/u", ["c done"])])
case("chainD", [("d1/u", ["d2"]), ("d2/u", ["d done"])])
case("outbr",  [("e1/u", ["e hello", "e2"]), ("e2/u", ["e done"])])
case("late",   [("f1/u", ["f late", "f2"]), ("f2/u", ["f done"])])
case("appl",   [("g1/u", ["g-p", "g-q"]), ("g-p/one", []), ("g-q/two", ["g done one two"])])
case("applR",  [("g1/u", ["g-p", "g-q"]), ("g-q/two", []), ("g-p/one", ["g done one two"])])
case("nest1",  [("h1/u", ["h-after"]), ("h-after/u", [])])
case("nest3",  [("h3/u", ["h-after"]), ("h-after/u", [])])
case("stream", [("s1/u", ["s late", "s2"]), ("s2/u", ["s done"])])
# the same session goes back to an earlier endpoint
case("again",  [("a1/u", ["a2"]), ("b1/u", ["b-after"]), ("a1/u", ["a2"])])
print(f"RESULT: {fails} failed steps")
sys.exit(1 if fails else 0)
