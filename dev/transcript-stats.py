#!/usr/bin/env python3
"""Measure how the second-brain protocol is really used, from Claude Code transcripts.

Dev-only: never installed. Metrics, frame and thresholds are preregistered in the vault
(prereg-transcript-measurement-2026-12); this file implements them and decides nothing.

Modes, in the order the preregistration requires:
  dev     event trace of the excluded polygon project, to debug the classifier on
  sample  N random Bash commands of the frame WITHOUT labels; the labels go to --out
  report  aggregates per project; no message text is ever printed

The transcript format is internal to Claude Code and may change, so a tool call that is in
the file and was not parsed is a hard error: an empty count must never read as "not used".
"""
import argparse, collections, glob, json, multiprocessing, os, random, re

HOME = os.path.expanduser("~")
POLYGON = "second-brain-setup"
BIG = "goprofi-voronka"
KEYS = ("search", "vault_write", "conn_read", "conn_write", "map_read", "code_edit", "vault_commit")
MUTATORS = {"stamp-field", "connections-add"}
MUTATORS_APPLY = {"archive", "sweep-closed", "backfill-dates", "rename", "rename-project"}


# ── shell ────────────────────────────────────────────────────────────────────
def split_shell(cmd):
    """Simple commands of a shell line, quote-aware; heredoc bodies are attached apart.
    Returns [(text, heredoc_body)]."""
    out, buf, q, i, pending = [], "", None, 0, []

    def flush():
        nonlocal buf
        if buf.strip():
            out.append([buf.strip(), ""])
        buf = ""

    while i < len(cmd):
        c = cmd[i]
        if q:
            buf += c
            if c == "\\" and q == '"' and i + 1 < len(cmd):
                buf += cmd[i + 1]
                i += 1
            elif c == q:
                q = None
        elif c == "\\" and i + 1 < len(cmd):
            buf += " " if cmd[i + 1] == "\n" else cmd[i:i + 2]
            i += 1
        elif c in "'\"":
            q = c
            buf += c
        elif cmd.startswith("<<<", i):
            buf += "<<<"
            i += 2
        elif cmd.startswith("<<", i) and re.match(r"<<-?\s*['\"]?\w+", cmd[i:]):
            m = re.match(r"<<-?\s*(['\"]?)(\w+)\1", cmd[i:])
            if not m:
                buf += c
            else:
                pending.append((m.group(2), len(out)))
                i += m.end() - 1
        elif c == "\n":
            flush()
            for tag, idx in pending:
                m = re.search(r"^\s*" + re.escape(tag) + r"\s*$", cmd[i + 1:], re.M)
                end = m.start() if m else len(cmd) - i - 1
                if idx < len(out):
                    out[idx][1] = cmd[i + 1:i + 1 + end]
                i = i + 1 + (m.end() if m else end)
            pending = []
        elif c == "#" and (not buf or buf[-1].isspace()):
            j = cmd.find("\n", i)
            i = (len(cmd) if j < 0 else j) - 1
        elif c in ";|&" and not (c == "&" and (buf.endswith(">") or cmd[i + 1:i + 2] == ">")):
            flush()
        else:
            buf += c
        i += 1
    flush()
    return [tuple(x) for x in out]


def expand(s, env):
    s = re.sub(r"\$\{(\w+)\}|\$(\w+)", lambda m: env.get(m.group(1) or m.group(2), m.group(0)), s)
    return re.sub(r"(^|[\s\"'=])~(?=/|\s|$)", lambda m: m.group(1) + HOME, s)


def words(s):
    return [w.strip("\"'") for w in re.findall(r"(?:[^\s\"']|\"(?:\\.|[^\"])*\"|'[^']*')+", s)]


def absolute(p, cwd):
    return os.path.normpath(p if p.startswith("/") else os.path.join(cwd, p))


class Paths:
    def __init__(self, vault):
        self.vault = vault

    def in_vault(self, p):
        return p == self.vault or p.startswith(self.vault + "/")

    def is_code(self, p):
        """A project file that is not prose: outside the vault, ~/.claude and temp dirs."""
        if self.in_vault(p) or not p.startswith(HOME + "/") or p.startswith(HOME + "/.claude"):
            return False
        if "/scratchpad/" in p or "/tmp/" in p:
            return False
        return not p.lower().endswith((".md", ".txt", ".log", ".jsonl"))


STRING = r"[rf]*(?P<q>'{3}|\"{3}|'|\")(?P<s>.*?)(?P=q)|sys\.argv\[(?P<i>\d+)\]|(?P<n>[A-Za-z_]\w*)(?!\s*\()"


def python_writes(code, argv, cwd):
    """Files a Python script writes. A path is usually built from pieces (V + "/x.md"), so names
    are resolved through their assignments; a path that arrives as a function parameter falls
    back to every path-like string of the script, each tried under every known folder."""
    vals = collections.defaultdict(list)

    def value(expr):
        """All readings of an expression made of strings, names, argv, joins and Path()."""
        outs = [""]
        for m in re.finditer(STRING, expr, re.S):
            if m.group("q"):
                piece = [m.group("s")]
            elif m.group("i"):
                i = int(m.group("i"))
                piece = [argv[i - 1]] if 0 < i <= len(argv) else []
            else:
                piece = vals.get(m.group("n"), [])
            if piece:
                sep = "/" if re.search(r"/\s*$|join\([^()]*,\s*$", expr[:m.start()]) else ""
                outs = [o + (sep if o else "") + q for o in outs for q in piece][:40]
        return [re.sub(r"^~", HOME, o) for o in outs if o]

    for m in re.finditer(r"(?:^|[;\n])[ \t]*(\w+)\s*=\s*([^=\n;][^\n;]*)", code):
        if not re.search(r"\bread|\.replace\(|json\.load", m.group(2)):
            vals[m.group(1)] += [v for v in value(m.group(2)) if len(v) < 300 and "\n" not in v]
    targets = re.findall(r"open\(((?:[^()]|\([^()]*\))*?),\s*(?:mode=)?['\"][wa]b?\+?['\"]", code)
    targets += re.findall(r"([\w.]+|Path\([^()]*\))\.write_text\(", code)
    found, loose = [], False
    for x in targets:
        got = value(x)
        loose |= not got
        found += got
    if loose:
        folders = {v.rstrip("/") for vs in vals.values() for v in vs
                   if v.startswith("/") and not re.search(r"\.\w{1,5}$", v)}
        for q in re.findall(r"['\"]([\w@~./ -]+\.\w{1,5})['\"]", code):
            q = re.sub(r"^~", HOME, q)
            found += [q] if q.startswith(HOME) else [f + "/" + q.lstrip("/") for f in folders] or [q]
        found += [x for x in argv if re.search(r"\.\w{1,5}$", x)]
    return [absolute(x, cwd) for x in found if re.search(r"\w$", x) and "{" not in x]


def classify_bash(cmd, cwd, P, env=None, scripts=None):
    """Labels of one Bash call: a dict of booleans, the brain.sh subcommands, edited files.
    `scripts` carries files written by heredoc, so a script saved first and run later is seen."""
    scripts = {} if scripts is None else scripts
    r = {k: False for k in KEYS}
    subs, edited = [], []
    env = dict(env or {}, HOME=HOME)
    for raw, body in split_shell(cmd):
        raw = re.sub(r"^(?:[({!]\s*|(?:then|do|else|if|while|time)\s+)+", "", raw)
        while True:                                    # leading VAR=value words
            m = re.match(r"(?:export\s+)?(\w+)=((?:\"[^\"]*\"|'[^']*'|[^\s\"'])*)\s*", raw)
            if not m:
                break
            env[m.group(1)] = expand(m.group(2), env).strip("\"'")
            raw = raw[m.end():]
        s = expand(raw, env)
        w = [x for x in words(re.sub(r"\d?&?>{1,2}&?\s*(?:/dev/null|\d\b)", " ", s)) if x]
        if not w:
            continue
        while w and (w[0] in ("command", "sudo", "nohup") or w[0].startswith("LC_ALL=")):
            w = w[1:]
        if w and w[0] == "timeout":
            w = w[2:]
        if not w:
            continue
        name = os.path.basename(w[0])
        # `bash -c '…'` is a wrapper, not a command: classify what it runs
        c_at = next((i for i, x in enumerate(w[1:4], 1) if re.fullmatch(r"-[a-z]*c", x)), None)
        if name in ("bash", "sh", "zsh") and c_at and c_at + 1 < len(w):
            inner = {**env, **{str(i): v for i, v in enumerate(w[c_at + 2:])}}
            sub_r, sub_s, sub_e = classify_bash(w[c_at + 1].replace('\\"', '"').replace("\\$", "$"), cwd, P, inner, scripts)
            r = {k: r[k] or sub_r[k] for k in KEYS}
            subs += sub_s
            edited += sub_e
            continue
        args = [x for x in w[1:] if not x.startswith("-")]
        flags = [x for x in w[1:] if x.startswith("-")]
        if name == "cd":
            if args:
                cwd = absolute(args[0], cwd)
            continue
        paths = [absolute(a, cwd) for a in args if a and not a.startswith("$")]
        writes = [absolute(t.strip("\"'"), cwd)
                  for t in re.findall(r"(?<![0-9&<=-])>{1,2}\s*(\"[^\"]+\"|'[^']+'|[^\s;&|()<>]+)", re.sub(
                      r"'[^']*'", lambda m: m.group(0) if m.group(0)[1:2] in "/." else "''", s))]

        if name == "cat" and body and writes:
            scripts[writes[0]] = body
        # a script saved earlier and run now; not `bash -n`, and not `python3 - FILE <<EOF`
        ran = None if body or "-" in w or "-n" in flags else next((x for x in paths[:1] if x in scripts), None)
        if name in ("bash", "sh", "zsh") and ran:
            inner = {**env, **{str(i): v for i, v in enumerate(args)}}
            rest = {k: v for k, v in scripts.items() if k != ran}
            sub_r, sub_s, sub_e = classify_bash(scripts[ran], cwd, P, inner, rest)
            r = {k: r[k] or sub_r[k] for k in KEYS}
            subs += sub_s
            edited += sub_e
            continue
        # brain.sh, by path or through a variable already expanded
        for i, a in enumerate(w):
            if a.endswith("brain.sh") and i + 1 < len(w) and re.fullmatch(r"[a-z][a-z-]+", w[i + 1]):
                sub = w[i + 1]
                subs.append(sub)
                if sub in MUTATORS or (sub in MUTATORS_APPLY and "--apply" in w):
                    r["vault_write"] = True
                if sub == "connections-add":
                    r["conn_write"] = True
                break

        if name in ("grep", "egrep", "fgrep", "rg", "ugrep"):
            short = "".join(f[1:] for f in flags if not f.startswith("--"))
            recursive = name == "rg" or "r" in short or "R" in short or "--recursive" in flags
            targets = paths if "-e" in flags or "-f" in flags else paths[1:]
            # -r over named notes is reading them, not searching the vault
            if targets and all(t.endswith(".md") and "*" not in t for t in targets):
                recursive = False
            if recursive and (any(P.in_vault(p) for p in targets) or (len(targets) == 0 and P.in_vault(cwd))):
                r["search"] = True
        if name in ("grep", "egrep", "fgrep", "rg", "ugrep", "cat", "sed", "head", "tail", "awk", "less", "bat"):
            inplace = name == "sed" and any(f.startswith("-i") for f in flags)
            for p in paths:
                if p.endswith("/connections.md") and not inplace:
                    r["conn_read"] = True
                # a grep takes one line out of the map; only a reader reads it
                if p.endswith("/architecture-map.md") and P.in_vault(p) and not inplace and "grep" not in name:
                    r["map_read"] = True
        if name == "sed" and any(f.startswith("-i") for f in flags):
            writes += paths[-1:]
        if name == "tee":
            writes += paths
        if name in ("cp", "mv", "rm") and paths:
            writes += paths[-1:]
        if name in ("python", "python3"):
            code = body or scripts.get(ran, "") or s
            argv = [absolute(x, cwd) if "/" in x or "." in x else x for x in args if x != "-" and absolute(x, cwd) != ran]
            writes += python_writes(expand(code, env), argv, cwd)
        if name in ("perl", "ruby") and any("i" in f for f in flags):
            writes += [p for p in paths if re.search(r"\.\w{1,5}$", p)]
        if name == "git":
            gdir = cwd
            if "-C" in w[1:-1]:
                gdir = absolute(w[w.index("-C") + 1], cwd)
            if "commit" in w and P.in_vault(gdir):
                r["vault_commit"] = True
        for p in writes:
            if p == cwd or ("$" in p and not P.in_vault(p)):
                continue                               # a target this parser could not resolve
            if P.in_vault(p):
                r["vault_write"] = True
                if p.endswith("/connections.md"):
                    r["conn_write"] = True
            elif P.is_code(p):
                r["code_edit"] = True
                edited.append(p)
    return r, subs, edited


# ── transcripts ──────────────────────────────────────────────────────────────
def text_of(content):
    if isinstance(content, str):
        return content
    return "\n".join(b.get("text", "") if isinstance(b, dict) and b.get("type") == "text" else "" for b in content or [])


def load(job):
    """Ordered events of one transcript. Raises if a tool call in the file was not parsed.
    Runs in a worker process, so tool output is reduced to the two facts the metrics need."""
    path, vault = job
    P = Paths(vault)
    events, results, scripts, raw_calls, parsed, cwd0 = [], {}, {}, 0, 0, None
    for line in open(path, encoding="utf-8", errors="replace"):
        # most of the bytes are snapshots and attachments: skip them before parsing
        if '"type":"user"' not in line and '"type":"assistant"' not in line:
            continue
        try:
            d = json.loads(line)
        except ValueError:
            if '"type":"tool_use"' in line:
                raise ValueError(f"{path}: a line with a tool call does not parse")
            continue
        if d.get("type") not in ("user", "assistant"):
            continue
        content = (d.get("message") or {}).get("content")
        blocks = content if isinstance(content, list) else []
        if d["type"] == "assistant":
            raw_calls += line.count('"type":"tool_use","id"')
        cwd0 = cwd0 or d.get("cwd")
        calls = [b for b in blocks if b.get("type") == "tool_use"]
        parsed += len(calls)
        base = {"ts": d.get("timestamp", ""), "uuid": d.get("uuid")}
        cwd = d.get("cwd") or HOME
        for b in calls:
            e = dict(base, kind="tool", name=b["name"], id=b["id"], inp=b.get("input") or {}, cwd=cwd,
                     labels={k: False for k in KEYS}, subs=[], edited=[])
            i = e["inp"]
            if b["name"] == "Bash":
                e["labels"], e["subs"], e["edited"] = classify_bash(i.get("command", ""), cwd, P, None, scripts)
            elif b["name"] in ("Edit", "Write", "NotebookEdit", "MultiEdit"):
                p = i.get("file_path") or i.get("notebook_path") or ""
                if b["name"] == "Write":
                    scripts[p] = i.get("content", "")
                if P.in_vault(p):
                    e["labels"]["vault_write"] = True
                    e["labels"]["conn_write"] = p.endswith("/connections.md")
                elif P.is_code(p):
                    e["labels"]["code_edit"] = True
                    e["edited"] = [p]
            elif b["name"] == "Read":
                p = i.get("file_path", "")
                e["labels"]["conn_read"] = p.endswith("/connections.md")
                e["labels"]["map_read"] = P.in_vault(p) and p.endswith("/architecture-map.md")
            elif b["name"] == "Grep":
                p = absolute(i.get("path") or ".", cwd)
                e["labels"]["search"] = P.in_vault(p) and not re.search(r"\.md$", p)
                e["labels"]["conn_read"] = p.endswith("/connections.md")
            events.append(e)
            if b["name"] == "Skill" and str(i.get("skill", "")).startswith("brain-"):
                events.append(dict(base, kind="command", name=i["skill"]))
        if d["type"] == "user":
            for b in blocks:
                if b.get("type") == "tool_result":
                    c = b.get("content")
                    results[b.get("tool_use_id")] = c if isinstance(c, str) else text_of(c)
            t = text_of(content)
            m = re.search(r"<command-name>/?(brain-[a-z]+)</command-name>", t)
            if m:
                events.append(dict(base, kind="command", name=m.group(1)))
            elif (d.get("origin") or {}).get("kind") == "human" and not d.get("isMeta") and t.strip():
                events.append(dict(base, kind="human"))
    if parsed < raw_calls:
        raise ValueError(f"{path}: {raw_calls} tool calls in the file, {parsed} parsed — the format changed")
    for e in events:
        if e["kind"] == "tool":
            out = results.get(e["id"], "")
            e["missing"] = [x for x in out.split("\n") if re.search(r"\bMISSING\b", x)] if "save-report" in e["subs"] else []
            e["conn_in_out"] = "connections.md" in out
    return events, cwd0


def project_of(cwd, vault, aliases=None):
    """The vault project of a working directory: its own name, else the nearest parent's,
    since one project may hold several repositories. A renamed project needs an alias."""
    d = (cwd or "").rstrip("/")
    while d.startswith(HOME + "/"):
        name = os.path.basename(d)
        name = (aliases or {}).get(name, name)
        for rel in (name, "_mac/" + name, "_arch/" + name):
            if os.path.isfile(os.path.join(vault, rel, "_PROJECT.md")):
                return rel
        d = os.path.dirname(d)
    return None


def segments(events):
    """[(command, start, end)]. A save ends at the next brain command, or at the first human
    message after a vault commit; a lint or an ingest at the next human message."""
    out = []
    for i, e in enumerate(events):
        if e["kind"] != "command" or e["name"] not in ("brain-save", "brain-lint", "brain-ingest"):
            continue
        committed, j = False, i + 1
        while j < len(events):
            x = events[j]
            if x["kind"] == "command":
                break
            if x["kind"] == "human" and (committed or e["name"] != "brain-save"):
                break
            committed |= x["kind"] == "tool" and x["labels"]["vault_commit"]
            j += 1
        out.append((e["name"], i, j))
    return out


def analyse_save(ev):
    tools = [e for e in ev if e["kind"] == "tool"]
    writes = [i for i, e in enumerate(tools) if e["labels"]["vault_write"]]
    syncs = [i for i, e in enumerate(tools) if "vault-sync" in e["subs"]]
    reports = [e for e in tools if "save-report" in e["subs"]]
    s = {"ts": ev[0]["ts"], "calls": len(tools), "subs": {x for e in tools for x in e["subs"]},
         "aborted": not writes and not any(e["labels"]["vault_commit"] for e in tools)}
    miss = [bool(e["missing"]) for e in reports]
    s["D1"] = not reports
    s["D2"] = bool(miss) and miss[-1]
    s["repaired"] = any(miss) and not miss[-1]
    s["D3"] = not syncs or (bool(writes) and writes[0] < syncs[0])
    s["minutes"] = minutes(ev[0]["ts"], tools[-1]["ts"]) if tools else 0
    return s


def minutes(a, b):
    from datetime import datetime
    f = lambda t: datetime.fromisoformat(t.replace("Z", "+00:00"))
    return (f(b) - f(a)).total_seconds() / 60 if a and b else 0


def analyse_session(events, project, vault):
    segs = segments(events)
    inside = {k for _, a, b in segs for k in range(a, b)}
    free = [e for k, e in enumerate(events) if k not in inside and e["kind"] == "tool"]

    def first(pred):
        return next((k for k, e in enumerate(free) if pred(e)), None)
    f_search = first(lambda e: e["labels"]["search"])
    f_cat = first(lambda e: "catalog" in e["subs"])
    f_nf = first(lambda e: "notes-for" in e["subs"])
    f_edit = first(lambda e: e["labels"]["code_edit"])
    f_map = first(lambda e: e["labels"]["map_read"])
    mp = os.path.join(vault, project, "architecture-map.md")
    has_map = os.path.isfile(mp)
    return {
        "saves": [analyse_save(events[a:b]) for n, a, b in segs if n == "brain-save"],
        "search": f_search is not None,
        "catalog": f_search is not None and f_cat is not None and f_cat < f_search,
        "edit": f_edit is not None,
        "notes_for": f_edit is not None and f_nf is not None and f_nf < f_edit,
        "map_start": has_map and f_map is not None and (f_edit is None or f_map < f_edit),
        "map_wasted": has_map and f_map is not None and f_edit is None,
        "map_bytes": os.path.getsize(mp) if has_map else 0,
        "conn_w": sum(e["labels"]["conn_write"] for e in events if e["kind"] == "tool"),
        "conn_r": sum(e["labels"]["conn_read"] for e in free),
        "conn_hits": [e for e in free if e["labels"]["search"] and not e["labels"]["conn_read"]
                      and e["conn_in_out"]],
        "searches": sum(e["labels"]["search"] for e in free),
    }


# ── frame ────────────────────────────────────────────────────────────────────
def frame(a, P, polygon=False):
    """Yield (path, project, events) for the main transcripts inside the date window."""
    seen, files = set(), []
    for d in sorted(os.listdir(a.transcripts)):
        if d.startswith(("-private-tmp-", "-private-var-")):
            continue
        for f in glob.glob(os.path.join(glob.escape(os.path.join(a.transcripts, d)), "*.jsonl")):
            files.append((os.path.getmtime(f), f))
    files = [f for _, f in sorted(files)]
    with multiprocessing.Pool(max(1, (os.cpu_count() or 2) // 2)) as pool:   # half: leave the machine usable
        loaded = pool.map(load, [(f, a.vault) for f in files], chunksize=1)
    for f, (ev, cwd) in zip(files, loaded):
        # a resumed session repeats old messages: the first file that holds one keeps it
        fresh = [e for e in ev if e["uuid"] not in seen]
        seen.update(e["uuid"] for e in ev)
        ev = fresh
        proj = project_of(cwd, a.vault, a.aliases)
        if (proj == POLYGON) != polygon:
            continue
        ev = [e for e in ev if a.since <= e["ts"][:10] <= a.until]
        if ev:
            yield f, proj, ev


def subagents(a):
    """Reading done by subagents of the frame, one row per project. Never part of a session
    denominator: a subagent works for the session that started it."""
    jobs = []
    for d in sorted(os.listdir(a.transcripts)):
        if not d.startswith(("-private-tmp-", "-private-var-")):
            jobs += [(f, a.vault) for f in glob.glob(os.path.join(
                glob.escape(os.path.join(a.transcripts, d)), "*", "subagents", "**", "*.jsonl"), recursive=True)]
    out = collections.defaultdict(collections.Counter)
    with multiprocessing.Pool(max(1, (os.cpu_count() or 2) // 2)) as pool:
        for ev, cwd in pool.map(load, jobs, chunksize=1):
            p = project_of(cwd, a.vault, a.aliases)
            ev = [e for e in ev if e["kind"] == "tool" and a.since <= e["ts"][:10] <= a.until]
            if not p or p == POLYGON or not ev:
                continue
            c = out[p]
            c["agents"] += 1
            for e in ev:
                c["searches"] += e["labels"]["search"]
                c["connections.md reads"] += e["labels"]["conn_read"]
                c["map reads"] += e["labels"]["map_read"]
                c["catalog"] += "catalog" in e["subs"]
                c["notes-for"] += "notes-for" in e["subs"]
    return out


def pct(n, d):
    return f"{n}/{d}" + (f" = {100 * n / d:.0f}%" if d else "")


def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("mode", choices=("dev", "sample", "report"))
    ap.add_argument("--transcripts", default=HOME + "/.claude/projects")
    ap.add_argument("--vault", default=HOME + "/Workspace/second-brain-vault")
    ap.add_argument("--since", default="2026-11-07")
    ap.add_argument("--until", default="2026-12-25")
    ap.add_argument("--seed", type=int, default=20261225)
    ap.add_argument("-n", type=int, default=30)
    ap.add_argument("--out", help="sample: labels; report: incidental hits, for the judge")
    ap.add_argument("--alias", action="append", default=[], metavar="OLD=NEW", help="a renamed project; repeatable")
    a = ap.parse_args()
    a.aliases = dict(x.split("=", 1) for x in a.alias)
    P = Paths(a.vault)

    if a.mode == "dev":
        for f, proj, ev in frame(a, P, polygon=True):
            print("=====", os.path.basename(f), proj)
            for e in ev:
                if e["kind"] != "tool":
                    print("  --", e["kind"], e.get("name", ""))
                    continue
                lab = [k for k, v in e["labels"].items() if v] + e["subs"]
                if lab:
                    print("    ", e["name"], ",".join(lab), "|",
                          (e["inp"].get("command") or e["inp"].get("file_path") or "")[:150].replace("\n", "⏎"))
            r = analyse_session(ev, proj, a.vault)
            print("  =>", {k: (v if k != "conn_hits" else len(v)) for k, v in r.items()})
        return

    sessions = [(f, p, ev) for f, p, ev in frame(a, P)]
    outside = sum(p is None for _, p, _ in sessions)
    sessions = [x for x in sessions if x[1]]
    if not sessions:
        raise SystemExit("the frame is empty — nothing was measured")

    if a.mode == "sample":
        if not a.out:
            raise SystemExit("--out is required: the labels must not be seen while marking by hand")
        cmds = [(e["inp"].get("command", ""), e["cwd"], e["labels"], e["subs"])
                for _, _, ev in sessions for e in ev if e["kind"] == "tool" and e["name"] == "Bash"]
        pick = random.Random(a.seed).sample(cmds, a.n)
        json.dump([{"labels": sorted(k for k, v in l.items() if v), "subs": s} for _, _, l, s in pick],
                  open(a.out, "w"))
        for i, (c, cwd, _, _) in enumerate(pick, 1):
            print(f"──── {i}  cwd={cwd}\n{c}")
        return

    rows = [(p, analyse_session(ev, p, a.vault)) for _, p, ev in sessions]
    print(f"frame {a.since}..{a.until}: {len(rows)} sessions in {len({p for p, _ in rows})} projects; "
          f"{outside} outside any vault project, skipped")
    groups = collections.OrderedDict([("ALL", rows), ("without " + BIG, [x for x in rows if x[0] != BIG])])
    for p in sorted({p for p, _ in rows}):
        groups[p] = [x for x in rows if x[0] == p]
    hits = []
    for g, rs in groups.items():
        R = [r for _, r in rs]
        allsaves = [s for r in R for s in r["saves"]]
        sv = [s for s in allsaves if not s["aborted"]]
        n = len(sv)
        print(f"\n## {g}: {len(R)} sessions")
        print(f"saves: {n} counted, {len(allsaves) - n} aborted before the first write")
        print(f"  p0 (D1 or D2): {pct(sum(s['D1'] or s['D2'] for s in sv), n)}   D1 no report: {sum(s['D1'] for s in sv)}"
              f"   D2 MISSING left: {sum(s['D2'] for s in sv)}   MISSING repaired: {sum(s['repaired'] for s in sv)}")
        print(f"  s0 (D3 sync late or absent): {pct(sum(s['D3'] for s in sv), n)}")
        for lbl, sub in (("before 12-14", [s for s in sv if s["ts"][:10] < "2026-12-14"]),
                         ("from 12-14", [s for s in sv if s["ts"][:10] >= "2026-12-14"])):
            print(f"  {lbl}: p0 {pct(sum(s['D1'] or s['D2'] for s in sub), len(sub))}, s0 {pct(sum(s['D3'] for s in sub), len(sub))}")
        if n:
            print("  steps: " + ", ".join(f"{k} {pct(sum(k in s['subs'] for s in sv), n)}" for k in
                  ("stamp-field", "local-conventions", "claude-md-audit", "prose-budget", "commit-scope")))
            med = lambda v: sorted(v)[len(v) // 2]
            print(f"  median: {med([s['calls'] for s in sv])} calls, {med([s['minutes'] for s in sv]):.1f} min")
        h = [e for r in R for e in r["conn_hits"]]
        if g == "ALL":
            hits = h
        w = sum(r["conn_w"] for r in R)
        print(f"connections.md: writes {w}, reads {pct(sum(r['conn_r'] for r in R), w)}, incidental hits {len(h)}")
        print(f"catalog before the first search: {pct(sum(r['catalog'] for r in R), sum(r['search'] for r in R))} sessions "
              f"({sum(r['searches'] for r in R)} searches)")
        print(f"notes-for before the first code edit: {pct(sum(r['notes_for'] for r in R), sum(r['edit'] for r in R))} sessions")
        ms = [r for r in R if r["map_start"]]
        print(f"map read, then no code edit: {pct(sum(r['map_wasted'] for r in ms), len(ms))} sessions"
              + (f", mean map {sum(r['map_bytes'] for r in ms) // len(ms) // 1024} KB" if ms else ""))
    print("\n## subagents (separate column, in no denominator above)")
    for p, c in sorted(subagents(a).items()):
        print(f"{p}: " + ", ".join(f"{k} {c[k]}" for k in
              ("agents", "searches", "catalog", "notes-for", "connections.md reads", "map reads")))
    if a.out:
        json.dump([{"uuid": e["uuid"], "command": e["inp"].get("command") or e["inp"]} for e in hits],
                  open(a.out, "w"), ensure_ascii=False, indent=1)


if __name__ == "__main__":
    main()
