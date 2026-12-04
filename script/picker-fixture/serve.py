import contextlib
import fcntl
import json
import os
import re
import secrets
import socket
import sys
import threading
import time
import uuid
from datetime import datetime, timezone

NAMESPACE = uuid.UUID("e0aaba76-1ff7-5558-a034-b585db29a50a")
USAGE = "usage: serve.py <fixture.json> <run dir> [--no-context] [--no-handled] [--walkthroughs=<Scout walkthroughs folder>]\n       serve.py --mark <run dir> <received|working|handled|dismissed> [dropId|last]\n       serve.py --refuse <run dir> <kind:id> <code> <message>\n       serve.py --refuse <run dir> <kind:id> --lift"
ENTRY = "walkthrough.json"
TEXT = "walkthrough.md"
MAX_ENTRY_BYTES = 4 * 1024 * 1024
MAX_FILES = 1024
MAX_DEPTH = 4
ID_RE = re.compile(r"^wt_[0-9A-HJKMNP-TV-Z]{26}$")
CONTROL = re.compile(r"[\u0000-\u001f\u007f]")


class BundleError(Exception):
    def __init__(self, message, reason=None):
        super().__init__(message)
        self.reason = reason

    @property
    def code(self):
        return {"notFound": "bundleNotFound", "outsideRoot": "outsideRoot"}.get(self.reason, "bundleInvalid")


def walk(folder, depth, count):
    if depth > MAX_DEPTH:
        raise BundleError("the bundle is nested too deeply")
    for entry in os.scandir(folder):
        if entry.is_symlink():
            raise BundleError("the bundle contains a symbolic link")
        count[0] += 1
        if count[0] > MAX_FILES:
            raise BundleError("the bundle holds too many files")
        if entry.is_dir(follow_symlinks=False):
            walk(entry.path, depth + 1, count)
        elif not entry.is_file(follow_symlinks=False):
            raise BundleError("the bundle contains something that is not a file")


def bounded(path):
    try:
        info = os.lstat(path)
    except OSError:
        info = None
    if info is None or not os.path.isfile(path) or os.path.islink(path):
        raise BundleError(f"{os.path.basename(path)} is missing")
    if info.st_size > MAX_ENTRY_BYTES:
        raise BundleError(f"{os.path.basename(path)} is too large")
    return open(path, encoding="utf-8").read()


def inside(root, path):
    relative = os.path.relpath(path, root)
    return relative != "." and not relative.startswith("..") and not os.path.isabs(relative)


def listed(value, field):
    if not isinstance(value, list):
        raise BundleError(f"{field} is not a list")
    return value


def read_bundle(given_path, root):
    if not isinstance(given_path, str) or not os.path.isabs(given_path) or CONTROL.search(given_path):
        raise BundleError("not an absolute path")
    found = os.path.exists(given_path)
    if not found and not os.path.lexists(given_path):
        raise BundleError("no walkthrough at that path", "notFound")
    directory = found and os.path.isdir(given_path)
    if not directory and os.path.basename(given_path) != ENTRY:
        raise BundleError(f"pick the bundle folder or its {ENTRY}")
    given = re.sub(r"/+$", "", given_path) if directory else os.path.dirname(given_path)
    if given.endswith(".partial"):
        raise BundleError("the walkthrough is still being written")
    if directory and not os.path.lexists(os.path.join(given, ENTRY)):
        raise BundleError(f"no {ENTRY} in that folder")
    if not os.path.lexists(given):
        raise BundleError("no walkthrough at that path")
    if os.path.islink(given):
        raise BundleError("the bundle is a symbolic link")
    if not os.path.isdir(given):
        raise BundleError(f"pick the bundle folder or its {ENTRY}")
    real = os.path.realpath(given)
    if not inside(os.path.realpath(root) if os.path.exists(root) else root, real):
        raise BundleError(f"the bundle is outside Scout\u2019s folder ({root})", "outsideRoot")
    walk(given, 1, [0])
    try:
        doc = json.loads(bounded(os.path.join(given, ENTRY)))
    except BundleError:
        raise
    except (ValueError, UnicodeDecodeError):
        raise BundleError(f"{ENTRY} is not JSON")
    if not isinstance(doc, dict) or doc.get("schema") != "walkthrough.v1":
        raise BundleError("not a walkthrough.v1 bundle")
    walkthrough_id = doc.get("id")
    if not isinstance(walkthrough_id, str) or not ID_RE.match(walkthrough_id):
        raise BundleError("the walkthrough id is invalid")
    if doc.get("status") not in ("ready", "partial"):
        raise BundleError("the walkthrough is not finished")
    duration = doc.get("duration")
    if isinstance(duration, bool) or not isinstance(duration, int) or duration < 0 or duration > 2**53 - 1:
        raise BundleError("the walkthrough has no duration")
    listed((doc.get("transcript") if isinstance(doc.get("transcript"), dict) else {}).get("segments"), "transcript.segments")
    listed(doc.get("frames"), "frames")
    listed(doc.get("pointers"), "pointers")
    listed(doc.get("drawings"), "drawings")
    listed((doc.get("asks") if isinstance(doc.get("asks"), dict) else {}).get("items"), "asks.items")
    text = bounded(os.path.join(given, TEXT))
    header = re.match(r"^\[Attached walkthrough: (.+)\]$", text.split("\n", 1)[0])
    if not header or header.group(1) not in (os.path.join(given, ENTRY), os.path.join(real, ENTRY)):
        raise BundleError(f"{TEXT} names another folder")
    if f'<walkthrough id="{walkthrough_id}"' not in text or "</walkthrough>" not in text:
        raise BundleError(f"{TEXT} is not the walkthrough text form")
    return {"id": walkthrough_id, "bundle": given}


@contextlib.contextmanager
def ledger(folder):
    with open(os.path.join(folder, "drops.lock"), "a") as lock:
        fcntl.flock(lock, fcntl.LOCK_EX)
        path = os.path.join(folder, "drops.json")
        drops = json.load(open(path)) if os.path.exists(path) else {}
        before = json.dumps(drops, sort_keys=True)
        yield drops
        if json.dumps(drops, sort_keys=True) != before:
            temporary = f"{path}.{os.getpid()}.{threading.get_ident()}.tmp"
            with open(temporary, "w") as out:
                json.dump(drops, out, indent=1)
            os.replace(temporary, path)


if len(sys.argv) >= 2 and sys.argv[1] == "--refuse":
    if len(sys.argv) not in (5, 6) or (len(sys.argv) == 5 and sys.argv[4] != "--lift"):
        sys.exit(USAGE)
    path = os.path.join(os.path.abspath(sys.argv[2]), "refuse.json")
    refusals = json.load(open(path)) if os.path.exists(path) else {}
    if sys.argv[4] == "--lift":
        refusals.pop(sys.argv[3], None)
    else:
        refusals[sys.argv[3]] = {"code": sys.argv[4], "message": sys.argv[5]}
    with open(path + ".tmp", "w") as out:
        json.dump(refusals, out)
    os.replace(path + ".tmp", path)
    print(json.dumps(refusals))
    sys.exit(0)

if len(sys.argv) >= 2 and sys.argv[1] == "--mark":
    if len(sys.argv) not in (4, 5) or sys.argv[3] not in ("received", "working", "handled", "dismissed"):
        sys.exit(USAGE)
    folder = os.path.abspath(sys.argv[2])
    with ledger(folder) as drops:
        which = sys.argv[4] if len(sys.argv) == 5 else "last"
        if which == "last":
            which = max(drops.values(), key=lambda drop: drop["updatedAt"])["dropId"] if drops else ""
        if which not in drops:
            sys.exit(f"no drop {which or '(none yet)'} in {folder}")
        drops[which].update(state=sys.argv[3], updatedAt=round(time.time() * 1000), by={"kind": "human"})
        print(json.dumps(drops[which]))
    sys.exit(0)

flags = sys.argv[3:]
if len(sys.argv) < 3 or any(flag not in ("--no-context", "--no-handled") and not flag.startswith("--walkthroughs=") for flag in flags):
    sys.exit(USAGE)
fixture = json.load(open(sys.argv[1]))
context = "--no-context" not in flags
handled = "--no-handled" not in flags
run = os.path.abspath(sys.argv[2])
scout_root = next((flag.split("=", 1)[1] for flag in flags if flag.startswith("--walkthroughs=")), os.path.join(os.path.dirname(run), "data", "walkthroughs"))
accepted = {}
os.makedirs(run, exist_ok=True)
apiary_path = os.path.join(run, "apiary.sock")
hive_path = os.path.join(run, "hived.sock")
token = secrets.token_hex(16)
instance = "fixture-" + secrets.token_hex(4)
log = open(os.path.join(run, "serve.log"), "a", buffering=1)
deliveries = open(os.path.join(run, "deliveries.log"), "a", buffering=1)
payloads = open(os.path.join(run, "payloads.jsonl"), "a", buffering=1)
payload_dir = os.path.join(run, "payloads")
os.makedirs(payload_dir, exist_ok=True)
now = time.time() * 1000


def stamp(value):
    if isinstance(value, str) and value.startswith("now-") and value[-1] in "mhd":
        at = now - float(value[4:-1]) * {"m": 60_000, "h": 3_600_000, "d": 86_400_000}[value[-1]]
        return datetime.fromtimestamp(at / 1000, timezone.utc).isoformat(timespec="milliseconds").replace("+00:00", "Z")
    return value


def millis(value):
    return round(datetime.fromisoformat(value.replace("Z", "+00:00")).timestamp() * 1000)


def row(target, include=True):
    shaped = {key: stamp(value) for key, value in target.items()}
    if "bio" in shaped:
        shaped["bio"] = shaped["bio"][:200]
    if not context or not include:
        shaped.pop("bio", None)
        shaped.pop("lastActiveAt", None)
    return shaped


targets = [row(target) for target in fixture.get("targets", [])]
hive_views = fixture.get("hive") or [
    {
        "bee": {"id": target["sessionId"], "lifecycle": "active", "name": target["title"], "title": target.get("sessionTitle"), "lastOutputAt": millis(stamp(target["lastActiveAt"])), "tags": []},
        "view": {},
        "runtime": {"state": "running"},
    }
    for target in fixture.get("targets", [])
    if target.get("sessionId") and target.get("lastActiveAt")
]
capabilities = ["focusedChat", "listTargets", "listTargets.look", "deliver", "pointAt"] + (["listTargets.context"] if context else []) + (["drops.handled"] if handled else [])


def payload(params, title):
    bundle = params.get("bundlePath") or ""
    files = []
    for folder, _, names in os.walk(bundle):
        for name in sorted(names):
            path = os.path.join(folder, name)
            files.append({"path": os.path.relpath(path, bundle), "bytes": os.path.getsize(path)})
    entry = {}
    text = ""
    try:
        entry = json.load(open(os.path.join(bundle, "walkthrough.json")))
        text = open(os.path.join(bundle, "walkthrough.md")).read()
    except OSError:
        pass
    count = len([name for name in os.listdir(payload_dir) if name.endswith(".json")]) + 1
    out = os.path.join(payload_dir, f"{count:04d}.json")
    shown = {key: value for key, value in params.items() if key != "envelope"}
    json.dump({"receivedEpochMs": round(time.time() * 1000), "targetTitle": title, "params": shown, "envelope": params.get("envelope"), "files": files, "markdown": text, "walkthrough": entry}, open(out, "w"), indent=2)
    return out


def lines(conn):
    buffer = b""
    while True:
        chunk = conn.recv(65536)
        if not chunk:
            return
        buffer += chunk
        while b"\n" in buffer:
            line, buffer = buffer.split(b"\n", 1)
            if line.strip():
                yield json.loads(line)


def send(conn, value):
    conn.sendall(json.dumps(value).encode() + b"\n")


def apiary(conn):
    for request in lines(conn):
        verb = request.get("verb")
        log.write(f"apiary {verb}\n")
        if verb == "hello":
            if request.get("params", {}).get("token") != token:
                send(conn, {"id": request["id"], "ok": False, "error": {"code": "unauthorized", "message": "bad token"}})
                continue
            result = {"apiary": {"instanceId": instance}, "capabilities": capabilities, "windows": []}
        elif verb == "focusedChat":
            result = {"target": fixture["focused"]} if fixture.get("focused") else {}
        elif verb == "listTargets":
            wants = request.get("params", {}).get("context", True) is not False
            result = {"targets": targets if wants else [row(target, False) for target in fixture.get("targets", [])]}
        elif verb == "pointAt":
            stack = fixture.get("pointAt")
            result = {"hit": bool(stack), "stack": stack or [], "staleWindows": False}
        elif verb == "deliver":
            params = request.get("params", {})
            target = params.get("target", {}) if isinstance(params.get("target"), dict) else {}
            key = f"{target.get('kind')}:{target.get('id')}"
            title = next((row["title"] for row in targets if row["kind"] == target.get("kind") and row["id"] == target.get("id")), "")
            delivery_id = params.get("deliveryId")
            if not isinstance(delivery_id, str) or not 0 < len(delivery_id) <= 256 or CONTROL.search(delivery_id):
                send(conn, {"id": request["id"], "ok": False, "error": {"code": "badRequest", "message": "deliveryId must be a non-empty string of at most 256 characters"}})
                continue
            if delivery_id in accepted:
                log.write(f"apiary deliver {key} deduped {delivery_id}\n")
                deliveries.write(f"{round(time.time() * 1000)} DEDUPED {key} {params.get('mode')} {title} {delivery_id}\n")
                send(conn, {"id": request["id"], "ok": True, "result": accepted[delivery_id]})
                continue
            if params.get("mode") not in ("paste", "send"):
                send(conn, {"id": request["id"], "ok": False, "error": {"code": "badRequest", "message": "mode must be paste or send"}})
                continue
            try:
                read_bundle(params.get("bundlePath"), scout_root)
            except BundleError as refusal:
                log.write(f"apiary deliver {key} refused {refusal.code}: {refusal}\n")
                deliveries.write(f"{round(time.time() * 1000)} REFUSED {key} {params.get('mode')} {title} {refusal.code}: {refusal} ({params.get('bundlePath')})\n")
                send(conn, {"id": request["id"], "ok": False, "error": {"code": refusal.code, "message": str(refusal)}})
                continue
            if target.get("kind") not in ("session", "champion", "project", "proof"):
                send(conn, {"id": request["id"], "ok": False, "error": {"code": "badRequest", "message": f"target kind {target.get('kind')} is not supported"}})
                continue
            if target.get("kind") == "proof" and params.get("mode") != "paste":
                send(conn, {"id": request["id"], "ok": False, "error": {"code": "badRequest", "message": "a walkthrough reaches a proof review with mode paste; the review goes out with Accept or Request changes"}})
                continue
            if target.get("kind") != "proof" and not title:
                send(conn, {"id": request["id"], "ok": False, "error": {"code": "targetGone", "message": "That chat is gone."}})
                continue
            refusals_path = os.path.join(run, "refuse.json")
            forced = (json.load(open(refusals_path)) if os.path.exists(refusals_path) else {}).get(key)
            if forced:
                log.write(f"apiary deliver {key} forced refusal {forced['code']}\n")
                deliveries.write(f"{round(time.time() * 1000)} REFUSED {key} {params.get('mode')} {title} {forced['code']}: {forced['message']}\n")
                send(conn, {"id": request["id"], "ok": False, "error": forced})
                continue
            if key in fixture.get("failDeliver", []):
                log.write(f"apiary deliver {target.get('kind')}:{target.get('id')} {params.get('mode')} refused\n")
                deliveries.write(f"{round(time.time() * 1000)} REFUSED {target.get('kind')}:{target.get('id')} {params.get('mode')} {title}\n")
                send(conn, {"id": request["id"], "ok": False, "error": {"code": "deliveryFailed", "message": f"Apiary couldn't deliver to {title} right now."}})
                continue
            log.write(f"apiary deliver {target.get('kind')}:{target.get('id')} {params.get('mode')} {title}\n")
            payloads.write(json.dumps({"verb": "deliver", "at": round(time.time() * 1000), "params": params}) + "\n")
            saved = payload(params, title)
            deliveries.write(f"{round(time.time() * 1000)} {target.get('kind')}:{target.get('id')} {params.get('mode')} {title} {saved}\n")
            result = {"target": {"title": title}} if title else {}
            if handled and isinstance(params.get("deliveryId"), str):
                drop_id = str(uuid.uuid5(NAMESPACE, params["deliveryId"]))
                if params.get("dropId", drop_id) != drop_id:
                    send(conn, {"id": request["id"], "ok": False, "error": {"code": "badRequest", "message": "dropId must be UUIDv5(deliveryId)"}})
                    continue
                with ledger(run) as drops:
                    drops.setdefault(drop_id, {"dropId": drop_id, "state": "received", "updatedAt": round(time.time() * 1000), "by": {"kind": "apiary"}, "target": {"kind": target.get("kind"), "id": target.get("id"), "title": title}})
                result["dropId"] = drop_id
                log.write(f"apiary drop {drop_id} received\n")
            accepted[delivery_id] = result
        elif verb == "listDrops" and handled:
            ids = request.get("params", {}).get("ids")
            if not isinstance(ids, list) or not 1 <= len(ids) <= 200 or not all(isinstance(i, str) for i in ids):
                send(conn, {"id": request["id"], "ok": False, "error": {"code": "badRequest", "message": "ids must hold 1 to 200 drop ids"}})
                continue
            with ledger(run) as drops:
                pass
            result = {"drops": [drops[i] for i in ids if i in drops], "unknown": [i for i in ids if i not in drops]}
            log.write(f"apiary listDrops {len(ids)} ids, {sum(1 for row in result['drops'] if row['state'] in ('handled', 'dismissed'))} closed: {' '.join(ids)}\n")
        else:
            send(conn, {"id": request["id"], "ok": False, "error": {"code": "unknownVerb", "message": verb}})
            continue
        send(conn, {"id": request["id"], "ok": True, "result": result})


def hive(conn):
    send(conn, {"protocol": "v2/2"})
    for request in lines(conn):
        if "verb" not in request:
            continue
        log.write(f"hive {request['verb']}\n")
        if request["verb"] == "list":
            send(conn, {"id": request["id"], "ok": True, "result": {"views": hive_views}})
        elif request["verb"] == "send":
            payloads.write(json.dumps({"verb": "hive.send", "at": round(time.time() * 1000), "params": request.get("params", {})}) + "\n")
            send(conn, {"id": request["id"], "ok": True, "result": {"messageId": round(time.time() * 1000), "deduped": False}})
        else:
            send(conn, {"id": request["id"], "ok": False, "error": {"message": "fixture hive only lists"}})


def listen(path, handler):
    if os.path.exists(path):
        os.unlink(path)
    server = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
    server.bind(path)
    server.listen(8)

    def accept():
        while True:
            conn, _ = server.accept()
            threading.Thread(target=lambda: (handler(conn), conn.close()), daemon=True).start()

    threading.Thread(target=accept, daemon=True).start()


listen(apiary_path, apiary)
listen(hive_path, hive)
with open(os.path.join(run, "scout-bridge.json"), "w") as out:
    json.dump({"protocol": "apiary-scout/1", "socketPath": apiary_path, "token": token, "pid": os.getpid(), "instanceId": instance}, out)
print(json.dumps({"bridge": os.path.join(run, "scout-bridge.json"), "hive": hive_path}), flush=True)
threading.Event().wait()
