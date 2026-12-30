"""A stand-in for Firebase App Distribution, so distribute.sh is tested without an account.

    python3 tests/fake_firebase.py <port file> <log file> [refuse]

Writes the port it listens on to <port file> and one JSON line per request to <log file>.
With "refuse" it answers every request with 403, as Firebase does for a wrong token.
"""

import json
import sys
from http.server import BaseHTTPRequestHandler, HTTPServer

PORT_FILE, LOG_FILE = sys.argv[1], sys.argv[2]
REFUSE = len(sys.argv) > 3 and sys.argv[3] == "refuse"
TOKEN = "test-token"
polls = {"count": 0}


class Handler(BaseHTTPRequestHandler):
    def log_message(self, *args):
        pass

    def answer(self, status, body):
        data = json.dumps(body).encode()
        self.send_response(status)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(data)))
        self.end_headers()
        self.wfile.write(data)

    def handle_any(self):
        length = int(self.headers.get("Content-Length") or 0)
        body = self.rfile.read(length) if length else b""
        entry = {"method": self.command, "path": self.path, "bytes": len(body)}
        if self.headers.get("Content-Type") == "application/json":
            entry["json"] = json.loads(body)
        with open(LOG_FILE, "a") as log:
            log.write(json.dumps(entry) + "\n")

        if REFUSE or self.headers.get("Authorization") != f"Bearer {TOKEN}":
            return self.answer(403, {"error": {"code": 403, "status": "PERMISSION_DENIED"}})

        app = "projects/123/apps/1:123:android:abc"
        release = f"{app}/releases/r1"
        if self.command == "POST" and self.path == f"/upload/v1/{app}/releases:upload":
            # Firebase answers at once and finishes looking into the app later.
            return self.answer(200, {"name": f"{app}/releases/-/operations/op1"})
        if self.command == "GET" and self.path == f"/v1/{app}/releases/-/operations/op1":
            polls["count"] += 1
            if polls["count"] < 2:
                return self.answer(200, {"name": f"{app}/releases/-/operations/op1", "done": False})
            return self.answer(200, {
                "name": f"{app}/releases/-/operations/op1",
                "done": True,
                "response": {"release": {
                    "name": release,
                    "displayVersion": "1.0.0",
                    "buildVersion": "7",
                    "firebaseConsoleUri": "https://console.firebase.google.com/fake",
                }},
            })
        if self.command == "PATCH" and self.path.startswith(f"/v1/{release}?updateMask="):
            return self.answer(200, {"name": release})
        if self.command == "POST" and self.path == f"/v1/{release}:distribute":
            return self.answer(200, {})
        return self.answer(404, {"error": {"code": 404, "path": self.path}})

    do_GET = do_POST = do_PATCH = handle_any


server = HTTPServer(("127.0.0.1", 0), Handler)
with open(PORT_FILE, "w") as f:
    f.write(str(server.server_address[1]))
server.serve_forever()
