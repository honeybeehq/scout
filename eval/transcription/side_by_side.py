#!/usr/bin/env python3
"""usage: side_by_side.py <data-dir> <session> [variant=e] [bin seconds=15]
Local side-by-side view of one session: Apple live | in-app Whisper second pass | one eval variant, aligned by time.
Output is written next to the data; it contains private transcript text and is never attached to a proof."""
import json, os, re, sys, html, difflib

ROOT = os.path.abspath(sys.argv[1])
session = sys.argv[2]
third = sys.argv[3] if len(sys.argv) > 3 else "e"
bin_seconds = float(sys.argv[4]) if len(sys.argv) > 4 else 15.0

def load(path):
    with open(path) as f: return json.load(f)

columns = [
    ("Apple live (in app, as recorded)", load(f"{ROOT}/live/{session}.live.json")),
    ("In-app second pass (WhisperKit, as recorded)", load(f"{ROOT}/live/{session}.secondpass.json")),
    ({"e": "Whisper large-v3-turbo full precision (eval, whole file)", "d": "Whisper large-v3-turbo 632MB (eval)", "p": "Parakeet TDT 0.6B v2 (eval)", "c": "Apple whole-file pass (eval)", "g": "Apple Dictation + context (eval)"}.get(third, third), load(f"{ROOT}/out/{session}.{third}.json")),
]

def norm(w): return re.sub(r"[^\w']", "", w.lower().replace("’", "'")).replace("'", "")

def words_of(doc):
    ws = doc.get("words") or []
    if ws: return [(w["text"], float(w["start"]), float(w["end"])) for w in ws if w.get("text")]
    out = []
    for s in doc.get("segments", []):
        toks = s["text"].split(); n = len(toks) or 1
        for i, t in enumerate(toks):
            a = s["start"] + (s["end"] - s["start"]) * i / n; b = s["start"] + (s["end"] - s["start"]) * (i + 1) / n
            out.append((t, a, b))
    return out

col_words = [words_of(doc) for _, doc in columns]
end = max([w[2] for ws in col_words for w in ws] + [0])
bins = int(end // bin_seconds) + 1

def mark(words, others):
    other_norm = set(norm(w) for ws in others for w, _, _ in ws)
    return [(w, norm(w) in other_norm or not norm(w)) for w, _, _ in words]

rows = []
disagree = [0, 0, 0]; total = [0, 0, 0]
for b in range(bins):
    lo, hi = b * bin_seconds, (b + 1) * bin_seconds
    cells = []
    per_bin = [[w for w in ws if lo <= w[1] < hi] for ws in col_words]
    for i in range(3):
        others = [per_bin[j] for j in range(3) if j != i]
        marked = mark(per_bin[i], others)
        total[i] += len(marked); disagree[i] += sum(1 for _, ok in marked if not ok)
        cells.append(" ".join(f'<mark>{html.escape(w)}</mark>' if not ok else html.escape(w) for w, ok in marked))
    if any(per_bin): rows.append((lo, hi, cells))

def mmss(t): return f"{int(t // 60):02d}:{int(t % 60):02d}"
page = ["<!doctype html><meta charset='utf-8'><title>Side by side: " + html.escape(session) + "</title>",
        "<style>body{font:14px/1.45 -apple-system,system-ui;margin:24px;color:#111}table{border-collapse:collapse;width:100%}th,td{vertical-align:top;padding:8px 10px;border-bottom:1px solid #ddd}th{text-align:left;background:#f4f4f4;position:sticky;top:0}td.t{white-space:nowrap;color:#666;width:6em}mark{background:#ffe08a;padding:0 2px;border-radius:2px}.sum{color:#444;margin-bottom:16px}</style>",
        f"<h1>{html.escape(session)}</h1>",
        "<p class='sum'>Highlighted words appear in neither of the other two columns within the same " + f"{bin_seconds:.0f}" + "-second window. Private: this file never leaves this Mac.</p>",
        "<p class='sum'>" + " · ".join(f"{html.escape(columns[i][0])}: {total[i]} words, {disagree[i]} highlighted ({(disagree[i] / total[i] if total[i] else 0):.0%})" for i in range(3)) + "</p>",
        "<table><tr><th>time</th>" + "".join(f"<th>{html.escape(name)}</th>" for name, _ in columns) + "</tr>"]
for lo, hi, cells in rows:
    page.append(f"<tr><td class='t'>{mmss(lo)}–{mmss(hi)}</td>" + "".join(f"<td>{c}</td>" for c in cells) + "</tr>")
page.append("</table>")
out = f"{ROOT}/side-by-side-{session}.html"
with open(out, "w") as f: f.write("\n".join(page))
print(out)
print("rows", len(rows), "words", total, "highlighted", disagree)
