#!/usr/bin/env python3
import argparse, glob, json, os, sys, importlib.util

spec = importlib.util.spec_from_file_location("score", os.path.join(os.path.dirname(os.path.abspath(__file__)), "score.py"))
score = importlib.util.module_from_spec(spec); spec.loader.exec_module(score)

def text_of(path):
    with open(path) as f:
        d = json.load(f)
    return d.get("text") or " ".join(s["text"] for s in d.get("segments", []))

def distance(a, b):
    ra, rb = score.normalize(a), score.normalize(b)
    ops = score.align(ra, rb)
    errors = sum(1 for op, _, _ in ops if op != "match")
    return errors, len(ra)

def consensus(a, b):
    import difflib
    ra, rb = score.normalize(a), score.normalize(b)
    m = difflib.SequenceMatcher(a=ra, b=rb, autojunk=False)
    agreed = [ra[i1:i2] for op, i1, i2, j1, j2 in m.get_opcodes() if op == "equal"]
    return [w for span in agreed for w in span], len(ra), len(rb)

def main():
    p = argparse.ArgumentParser(description="agreement between transcription variants when no corrected reference exists")
    p.add_argument("--hyps", required=True, help="directory with <name>.<variant>.json")
    p.add_argument("--extra", action="append", default=[], help="extra directory of <name>.<variant>.json (e.g. in-app live/secondpass)")
    p.add_argument("--variants", required=True, help="comma list; the first two define the consensus (words both agree on)")
    args = p.parse_args()
    variants = args.variants.split(",")
    dirs = [args.hyps] + args.extra
    names = sorted({os.path.basename(f).split(".")[0] for d in dirs for f in glob.glob(os.path.join(d, "*.json"))})
    def find(name, v):
        for d in dirs:
            f = os.path.join(d, f"{name}.{v}.json")
            if os.path.exists(f): return f
        return None
    pair = {(x, y): [0, 0] for x in variants for y in variants}
    cons_total = {v: [0, 0] for v in variants}
    cons_words = 0; cons_ref_words = 0; sessions = 0
    for name in names:
        texts = {v: text_of(find(name, v)) for v in variants if find(name, v)}
        if variants[0] not in texts or variants[1] not in texts: continue
        sessions += 1
        agreed, na, nb = consensus(texts[variants[0]], texts[variants[1]])
        cons_words += len(agreed); cons_ref_words += na
        agreed_text = " ".join(agreed)
        for v, t in texts.items():
            ra = score.normalize(agreed_text); rb = score.normalize(t)
            ops = score.align(ra, rb)
            missed = sum(1 for op, _, _ in ops if op in ("sub", "del"))
            cons_total[v][0] += missed; cons_total[v][1] += len(ra)
        for x in texts:
            for y in texts:
                e, n = distance(texts[x], texts[y])
                pair[(x, y)][0] += e; pair[(x, y)][1] += n
    print(f"sessions: {sessions}; consensus = words where {variants[0]} and {variants[1]} agree: {cons_words} of {cons_ref_words} {variants[0]} words ({cons_words / cons_ref_words:.0%})")
    print()
    print("| variant | consensus words missed (sub+del) | share |")
    print("|---|---:|---:|")
    for v, (m, n) in cons_total.items():
        if n: print(f"| {v} | {m} | {m / n:.1%} |")
    print()
    print("pairwise word distance (errors / words of row variant):")
    print("| | " + " | ".join(variants) + " |")
    print("|---|" + "---:|" * len(variants))
    for x in variants:
        cells = []
        for y in variants:
            e, n = pair[(x, y)]
            cells.append("-" if x == y or not n else f"{e / n:.1%}")
        print(f"| {x} | " + " | ".join(cells) + " |")

if __name__ == "__main__":
    main()
