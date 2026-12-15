"""Write a picker fixture the size of a busy Mac: 84 Apiary rows plus 375 other active hive sessions.

usage: large-directory.py <fixture.json> [--replay-set DIR]

The Apiary rows are the eval pool (Eval/Fixtures/targets.json) plus generated Champions, Projects
and Sessions. Some Champions have no bio and a hive title from how their chat started, as on a real
Mac. The hive sessions are those rows' sessions plus generated agent sessions across many repos.
Output is deterministic. serve.py turns "now-<n>m" into times when it serves the fixture.

--replay-set also writes a scout-rank-eval replay set for the labelled eval cases against the same
directory (synthetic transcripts, safe to keep anywhere).
"""

import json
import os
import random
import sys
import time

ROOT = os.path.abspath(os.path.join(os.path.dirname(__file__), "..", ".."))
random.seed(20261215)

pool = json.load(open(os.path.join(ROOT, "Eval/Fixtures/targets.json")))["targets"]
cases = json.load(open(os.path.join(ROOT, "Eval/Fixtures/cases.json")))["cases"]

NOISY_TITLES = {
    "scout": "Scout Agent Setup Briefing",
    "apiary": "Champion Introduction Protocol",
    "honeybee": "Champion Introduction Protocol",
    "ledger": "Initial Champion Briefing",
}

REPOS = [
    ("scout", "Honeybee"), ("apiary", "Honeybee"), ("hive", "Honeybee"), ("pollinate", "Honeybee"), ("nectar", "Honeybee"),
    ("hem", "Honeybee"), ("foundation", "Honeybee"), ("scout-site", "Honeybee"), ("kit", "Honeybee"), ("bird", "Honeybee"),
    ("fjordbank-web", "Fjordbank (client)"), ("fjordbank-app", "Fjordbank (client)"), ("ledger", "Personal"), ("kokebok", "Personal"),
    ("trestle", "Trestle"), ("trestle-sync", "Trestle"), ("arbeidsark", "Arbeidsark"), ("arbeidsark-api", "Arbeidsark"),
    ("kontrol", "Kontrol"), ("kontrol-cms", "Kontrol"), ("game-director", "Super Exponential"), ("rig", "Honeybee"),
]
TASKS = [
    "Fix the flaky {thing} test on CI", "Bump dependencies and fix the build", "Investigate a memory leak in the {thing} daemon",
    "Review PR #{n}", "Rename {thing} to match the glossary", "Profile slow {thing} startup", "Write release notes for {n}",
    "Migrate {thing} settings to the new schema", "Add retries to the {thing} client", "Tidy logging in {thing}",
    "Port {thing} to Swift 6 strict concurrency", "Triage open issues for {thing}", "Delete the unused {thing} module",
    "Cache {thing} responses on disk", "Document the {thing} API", "Reproduce crash report {n}", "Simplify {thing} error handling",
    "Speed up the {thing} test suite", "Audit {thing} for secrets in logs", "Draft an RFC for {thing} v2",
]
THINGS = ["sync", "upload", "auth", "search", "export", "importer", "scheduler", "renderer", "parser", "webhook", "billing", "cache", "router", "queue"]
CHAMPIONS = [
    ("trestle", "Trestle", "Owns Trestle, the replicated local-first database and its sync server.", "Trestle"),
    ("arbeidsark", "Arbeidsark", "Owns Arbeidsark, the timesheet and invoicing web app for small firms.", "Arbeidsark"),
    ("kontrol", "Kontrol", "Owns Kontrol, the CMS and admin console for client sites.", "Kontrol"),
    ("game-director", "Super Exponential Game Director", None, "Super Exponential"),
    ("kit", "Kit", "Owns kit, the tool that syncs agent skills, instructions and tools across machines.", "Honeybee"),
    ("bird", "Bird", "Owns bird, the CLI that reads and searches X posts and threads.", "Honeybee"),
    ("rig", "Rig", "Owns the rig runner: release builds, signing and test machines.", "Honeybee"),
    ("figma-bridge", "Figma Bridge", "Owns the Figma CLI: designs, variables and screenshots.", "Honeybee"),
]
PROJECTS = [
    ("trestle-offline", "Trestle: offline conflict resolution", "Trestle"), ("arbeidsark-invoices", "Arbeidsark: PDF invoices v2", "Arbeidsark"),
    ("kontrol-media", "Kontrol: media library rewrite", "Kontrol"), ("game-levels", "Game Director: level generator", "Super Exponential"),
    ("kit-sync", "Kit: two-way skill sync", "Honeybee"), ("hive-cells", "Honeybee: cells on remote nodes", "Honeybee"),
    ("apiary-landing", "Apiary: landing queue retries", "Honeybee"), ("nectar-testpacks", "Nectar: iOS testpacks", "Honeybee"),
    ("ledger-budgets", "Ledger: monthly budgets", "Personal"), ("scout-canvas", "Scout: canvas mode polish", "Honeybee"),
]


def minutes():
    return random.choice([random.uniform(1, 60), random.uniform(60, 1440), random.uniform(1440, 20160), random.uniform(1440, 43200)])


def uid(group, n):
    return f"1a76e000-{group:04d}-4000-8000-{n:012d}"


apiary = []
hive = []


def bee(session, name, title, ago, champion=False, cwd=None, workspace=None):
    tags = []
    if champion:
        tags.append("apiary:role=champion")
    if workspace:
        tags.append("apiary:workspace=" + workspace.lower().replace(" ", "-"))
    hive.append({
        "bee": {"id": session, "lifecycle": "active", "name": name, "title": title, "cwd": cwd, "lastOutputAt": f"now-{ago:.0f}m", "tags": tags},
        "view": {"working": ago < 5},
        "runtime": {"state": "running"},
    })


for row in pool:
    row = dict(row)
    ago = minutes()
    row["lastActiveAt"] = f"now-{ago:.0f}m"
    if row["kind"] == "champion" and row["id"] in NOISY_TITLES:
        row.pop("bio", None)
    apiary.append(row)
    if row.get("sessionId"):
        title = NOISY_TITLES.get(row["id"]) if row["kind"] == "champion" else row.get("sessionTitle") or row["title"]
        if row["kind"] == "project":
            title = "Project Lead kickoff"
        bee(row["sessionId"], row.get("championName") or row["title"], title, ago, champion=row["kind"] == "champion", cwd="/Users/me/Projects/" + (row.get("subtitle") or row["id"]))

for n, (cid, name, bio, workspace) in enumerate(CHAMPIONS, 1):
    ago = minutes()
    row = {"kind": "champion", "id": cid, "sessionId": uid(1, n), "title": name, "championName": name, "championId": cid, "subtitle": cid, "workspaceName": workspace, "lastActiveAt": f"now-{ago:.0f}m"}
    if bio:
        row["bio"] = bio
    apiary.append(row)
    bee(row["sessionId"], name, "Champion Introduction Protocol", ago, champion=True, cwd="/Users/me/Projects/" + cid)

for n, (pid, title, workspace) in enumerate(PROJECTS, 1):
    ago = minutes()
    row = {"kind": "project", "id": "project-" + pid, "sessionId": uid(2, n), "title": title, "workspaceName": workspace, "bio": title.split(": ", 1)[-1].capitalize() + ".", "lastActiveAt": f"now-{ago:.0f}m"}
    apiary.append(row)
    bee(row["sessionId"], pid, "Project Lead kickoff", ago)

n = 0
while len(apiary) < 84:
    n += 1
    repo, workspace = random.choice(REPOS)
    task = random.choice(TASKS).format(thing=random.choice(THINGS), n=random.randint(100, 999))
    ago = minutes()
    session = uid(3, n)
    apiary.append({"kind": "session", "id": session, "title": f"{repo}-{random.choice(THINGS)}", "sessionTitle": task, "subtitle": repo, "workspaceName": workspace, "lastActiveAt": f"now-{ago:.0f}m"})
    bee(session, f"{repo}-{random.choice(THINGS)}", task, ago, cwd="/Users/me/Projects/" + repo, workspace=workspace)

n = 0
linked = len(hive)
while len(hive) < linked + 375:
    n += 1
    repo, workspace = random.choice(REPOS)
    task = random.choice(TASKS).format(thing=random.choice(THINGS), n=random.randint(100, 999))
    bee(uid(4, n), f"{repo}-{random.choice(THINGS)}-{n}", task, minutes(), cwd=f"/Users/me/.hive/v2/cells/{repo}-{n}/{repo}", workspace=workspace if random.random() < 0.5 else None)

out = sys.argv[1] if len(sys.argv) > 1 and not sys.argv[1].startswith("--") else None
if not out:
    sys.exit(__doc__)
json.dump({"targets": apiary, "hive": hive}, open(out, "w"), indent=1)
print(f"{out}: {len(apiary)} Apiary rows, {len(hive)} hive sessions")

if "--replay-set" in sys.argv:
    folder = sys.argv[sys.argv.index("--replay-set") + 1]
    now = time.time() * 1000

    def stamp(value):
        return round(now - float(value[4:-1]) * 60_000) if isinstance(value, str) and value.startswith("now-") else value

    os.makedirs(os.path.join(folder, "walkthroughs"), exist_ok=True)
    json.dump({"targets": [{**row, "lastActiveAt": stamp(row["lastActiveAt"])} for row in apiary]}, open(os.path.join(folder, "apiary-targets.json"), "w"))
    json.dump({"views": [{**view, "bee": {**view["bee"], "lastOutputAt": stamp(view["bee"]["lastOutputAt"])}} for view in hive]}, open(os.path.join(folder, "hive-views.json"), "w"))
    json.dump({"at": now}, open(os.path.join(folder, "snapshot.json"), "w"))
    by_alias = {}
    for row in pool:
        alias = {"champion": "c:" + row["id"], "project": "p:" + row["id"]}.get(row["kind"], "s:" + row.get("title", row["id"]))
        by_alias[alias] = f"{row['kind']}:{row['id']}"
    listed = []
    for item in cases:
        bundle = os.path.join(os.path.abspath(folder), "walkthroughs", item["id"])
        os.makedirs(bundle, exist_ok=True)
        feedback = item["feedback"]
        json.dump({"transcript": {"segments": [{"text": feedback["transcript"]}]}, "context": {"apps": [{"name": feedback["app"], "url": feedback["url"] or None, "windowTitle": feedback["pageTitle"]}]}}, open(os.path.join(bundle, "walkthrough.json"), "w"))
        listed.append({"id": item["id"], "walkthrough": bundle, "gold": by_alias.get(item["gold"]) if item.get("gold") else None, "label": "named" if "named" in item["tags"] else "judged"})
    json.dump({"cases": listed}, open(os.path.join(folder, "cases.json"), "w"), indent=1)
    print(f"{folder}: {len(listed)} cases")
