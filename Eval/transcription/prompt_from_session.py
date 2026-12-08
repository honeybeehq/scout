#!/usr/bin/env python3
"""Rebuild the decoder prompt Scout's second pass built from a session's context terms (T4b's description).
usage: prompt_from_session.py signals.jsonl [out.txt]   prints counts; writes the prompt text to out.txt if given."""
import json, re, sys

SEPARATORS = [" — ", " – ", " - ", " | ", " · ", " • ", " / ", " :: ", ": ", "\t"]
TRIM = "-–—|·•:;,()[]{}\"' "

def clean(phrase):
    p = re.sub(r"\s+", " ", (phrase or "").strip()).strip(TRIM)
    if not (2 <= len(p) <= 48): return None
    if re.fullmatch(r"[\W\d_]+", p): return None
    return p

def split_title(title):
    parts = [title or ""]
    for sep in SEPARATORS:
        parts = [q for part in parts for q in part.split(sep)]
    return parts

def phrases_from(path):
    out, index = [], {}
    def add(p):
        c = clean(p)
        if not c: return
        key = c.lower()
        if key in index:
            out.remove(index[key])
        index[key] = c; out.append(c)
    with open(path) as f:
        for line in f:
            try: o = json.loads(line)
            except json.JSONDecodeError: continue
            t = o.get("type")
            if t == "context":
                ctx = o.get("context", {})
                add((ctx.get("app") or {}).get("name"))
                for part in split_title(ctx.get("windowTitle")): add(part)
                add((ctx.get("project") or {}).get("name"))
            elif t in ("focus", "mark"):
                target = o.get("target") or (o.get(t) or {}).get("target") or {}
                add(target.get("label")); add(target.get("component"))
    return out[-200:]

if __name__ == "__main__":
    phrases = phrases_from(sys.argv[1])
    prompt = ", ".join(phrases)[:600]
    print(f"phrases={len(phrases)} prompt_chars={len(prompt)}")
    if len(sys.argv) > 2:
        with open(sys.argv[2], "w") as f: f.write(prompt)
