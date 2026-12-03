import contextlib
import fcntl
import json
import os
import secrets
import socket
import sys
import threading
import time
import uuid
from datetime import datetime, timezone

NAMESPACE = uuid.UUID("e0aaba76-1ff7-5558-a034-b585db29a50a")
USAGE = "usage: serve.py <fixture.json> <run dir> [--no-context] [--no-handled]\n       serve.py --mark <run dir> <received|working|handled|dismissed> [dropId|last]"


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
if len(sys.argv) < 3 or any(flag not in ("--no-context", "--no-handled") for flag in flags):
    sys.exit(USAGE)
fixture = json.load(open(sys.argv[1]))
context = "--no-context" not in flags
handled = "--no-handled" not in flags
run = os.path.abspath(sys.argv[2])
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
            target = params.get("target", {})
            title = next((row["title"] for row in targets if row["kind"] == target.get("kind") and row["id"] == target.get("id")), "")
            if f"{target.get('kind')}:{target.get('id')}" in fixture.get("failDeliver", []):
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
