# Target ranking eval

Measures how well a ranker picks the target a finished Scout recording should go to. It compares TypeSafe Jev with a recency and name/keyword heuristic. The ranking client lives in `Sources/ScoutRanking`. The picker uses it for the opt-in TypeSafe suggestion (`mac/Scout/Delivery/TargetSuggestions.swift`).

## Fixtures

- `Fixtures/targets.json` is a pool of 37 synthetic targets in the bridge's `listTargets` row shape: 12 Champions, 9 Projects and 16 sessions across three workspaces. Each row adds two proposed fields that the bridge does not send yet: `bio` (a Champion's or Project's one-line purpose; sessions fall back to `sessionTitle`) and `lastActiveAt`.
- `Fixtures/cases.json` holds 42 labelled cases. Each one has the feedback (transcript, page URL, page title, frontmost app), 6 to 15 candidates taken from the pool, minutes since each candidate was last active (3 days when not listed), and the correct target. Short aliases name the targets: `c:<champion id>`, `p:<project id>`, `s:<session title>`.
- Hard cases are tagged `similar-name` (Scout and Scout Site, Fjordbank Web and Fjordbank App, two Scout Projects), `recent-wrong` (the most recently active candidate is wrong), `no-name` (the feedback names no target), `named`, `context-mismatch` (it names a target other than the page it was recorded on), `decoy-word`, `large` (13 to 15 candidates) and `vague`.
- Labelling rule: a target the feedback names wins. Otherwise the Session or Project working on exactly that thing wins over the product's Champion, and the Champion wins over unrelated work.

## What Jev receives

One request per recording to `POST /v1/systemone`, with model `jev-1.14.0` pinned so thresholds stay valid. `state` holds the feedback (the first 500 characters of the transcript, the page title, the URL host only and the app name) and the targets (name, kind, bio, project, workspace and a recency bucket). It never sends ids, handles, full URLs, paths, screenshots or audio. The questions are one Choice over all candidates, one Noul per candidate and one any-fits Noul. Run `--sample-request FILE` to write the exact body for the first case.

## Run

```bash
swift build -c release --product scout-rank-eval
.build/release/scout-rank-eval --check
.build/release/scout-rank-eval
export TYPESAFE_API_KEY="$(hem get global/typesafe-api-key key)"
.build/release/scout-rank-eval --jev --repeat 3 --record /tmp/jev.json --report /tmp/jev.md
.build/release/scout-rank-eval --replay Eval/Results/jev-1.14.0.json
```

- `--check` validates the fixtures and the payload privacy rules, then runs the baseline.
- With no flags, the harness prints the baseline report.
- `--jev` calls TypeSafe sequentially and needs `TYPESAFE_API_KEY` in the environment. `--repeat N` runs N passes, which gives more latency samples and a stability measure. `TYPESAFE_ENDPOINT` overrides the URL for a local mock.
- `--replay` rebuilds the full report from a recorded run without a key.
- Accuracy uses the first pass. Latency uses every pass except one warm-up request.

The harness builds on macOS and on Linux with Swift 6.2 or later.

## Results

`Results/report.md` is the report from the live run on 2026-11-27 (`jev-1.14.0`, 3 passes on mini05), rebuilt from `Results/jev-1.14.0.json`. `Results/sample-request.json` is the exact body sent for the first case. On these fixtures, Jev's Choice got 42/42 top-1. The baseline tuned on the same set got 32/42, and the untuned one got 19/42. The p50 latency was 159 ms and the p95 was 210 ms. The gate then was a Choice probability of at least 0.8 and an any-fits Noul of at least 0.5. It kept 41 of the 42 labelled cases with none wrong and highlighted none of the 8 no-fit cases. The fixtures were written by the same author as the labels, so these numbers are an upper bound. The real recordings below set the gate that ships now.

## Real recordings

A replay set holds real recordings, labelled with the chat each belongs to, plus a snapshot of the Mac's chat directory (the bridge's `listTargets` rows and hived's active sessions). The layout is documented at the top of `Sources/scout-rank-eval/ReplaySet.swift`. The eval turns the snapshot into candidates the same way the app does: it merges the directory, applies the bio rules and the shortlist. Transcripts stay on the Mac that recorded them; the report and `--record` file hold only ids, keys and numbers.

```bash
TYPESAFE_API_KEY="$(hem get global/typesafe-api-key key)" .build/release/scout-rank-eval \
  --replay-set ~/ScoutEval/<set> --limits all,60 [--no-fits] --record runs.json --report report.md
python3 script/picker-fixture/large-directory.py /tmp/large.json --replay-set /tmp/synthetic-set   # synthetic set, safe anywhere
```

On 2026-12-15 we replayed 24 of Tormod's recordings on the Mac Studio. The directory had 61 Apiary rows and 458 active hive sessions. 20 recordings had a clear target: 2 named it, 6 had been sent there, and 12 older ones were labelled by judgement. 4 had no clear target.

- **Every chat** (458 candidates): all 24 requests failed with HTTP 422, because TypeSafe accepts at most 255.
- **Shortlist of 60**: no request failed, and the right chat was always in the request. Latency was 207 ms at p50 and 339 ms at p95, over 3 passes.
- **Bios**: only 20 of 61 Apiary rows had one. The Champions that mattered most had none (Super Exponential Game Director, Scout, Polish, Apiary). A Champion without a bio is now described by the titles of its own recent sessions (`Recent work: …`); 9 Champions got one.
- **Gate**, scored over 3 passes on the 20 labelled and 4 no-target recordings:

| Gate | Precision | Recall | Badges on no-target |
|---|---|---|---|
| Old: p ≥ 0.8 and any-fits ≥ 0.5 | 100% (1–3 shown) | 5–15% | 0/4 |
| p ≥ 0.7 | 80–100% | 20–25% | 0–1 of 4 |
| **Now: p ≥ 0.7 and the pick's own Noul ≥ 0.5** | 80–100% | 20–25% | 0/4 |

The any-fits Noul never went above 0.63 on real data, so the old bar hid almost every pick. Both recordings that name their target pass the new gate. The wrong badge comes from one recording: it was sent to Polish, but it is about Apiary's UI and Jev picks Apiary. Most misses are older notes about the game that name nothing and come from a window with no focused chat. On the synthetic fixtures the new gate keeps 41/42 with none wrong, and it highlights 1 of 8 no-fit cases.
