import json
import os
import socket
import sys
import threading
import uuid

if len(sys.argv) != 2:
    sys.exit("usage: fake-hive.py <run dir>")
run = os.path.abspath(sys.argv[1])
os.makedirs(run, exist_ok=True)
path = os.path.join(run, "hived.sock")
spawns = os.path.join(run, "spawns.jsonl")
calls = open(os.path.join(run, "calls.log"), "a", buffering=1)
lock = threading.Lock()
bees = {}
if os.path.exists(spawns):
    for line in open(spawns):
        record = json.loads(line)
        if record.get("idempotencyKey") and not record["deduped"]:
            bees[record["idempotencyKey"]] = record["beeId"]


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


def spawn(params):
    key = params.get("idempotencyKey")
    with lock:
        deduped = key is not None and key in bees
        bee = bees[key] if deduped else str(uuid.uuid4())
        if key and not deduped:
            bees[key] = bee
        count = sum(1 for _ in open(spawns)) if os.path.exists(spawns) else 0
        prompt_file = os.path.join(run, "prompt-%d.txt" % (count + 1))
        open(prompt_file, "w").write(params.get("prompt", ""))
        record = {
            "n": count + 1,
            "beeId": bee,
            "deduped": deduped,
            "idempotencyKey": key,
            "name": params.get("name"),
            "agent": params.get("agent"),
            "cwd": params.get("cwd"),
            "title": params.get("title"),
            "promptFile": os.path.basename(prompt_file),
        }
        with open(spawns, "a") as out:
            out.write(json.dumps(record) + "\n")
    return {"beeId": bee, "deduped": deduped}


def serve(conn):
    send(conn, {"protocol": "v2/2"})
    for request in lines(conn):
        if "verb" not in request:
            continue
        verb = request["verb"]
        calls.write(verb + "\n")
        if verb == "list":
            send(conn, {"id": request["id"], "ok": True, "result": {"views": []}})
        elif verb == "spawn":
            send(conn, {"id": request["id"], "ok": True, "result": spawn(request.get("params", {}))})
        else:
            send(conn, {"id": request["id"], "ok": False, "error": {"message": "fake hive does not handle " + verb}})


if os.path.exists(path):
    os.unlink(path)
server = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
server.bind(path)
server.listen(8)
print(json.dumps({"hive": path}), flush=True)
while True:
    conn, _ = server.accept()
    threading.Thread(target=lambda c=conn: (serve(c), c.close()), daemon=True).start()
