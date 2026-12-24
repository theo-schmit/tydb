"""Local redirect server for TyDBSiteTests: /old/* answers 302 to http://localhost:<port>/new/*,
/new/* echoes the method and body as JSON. Run: python3 Tests/redirect_server.py 8765"""
import json, sys
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

class H(BaseHTTPRequestHandler):
    def _go(self):
        n = int(self.headers.get("Content-Length") or 0)
        body = self.rfile.read(n).decode() if n else ""
        if self.path.startswith("/old/"):
            self.send_response(302); self.send_header("Location", f"http://localhost:{PORT}/new/" + self.path[5:])
            self.send_header("Content-Length", "0"); self.end_headers(); return
        out = json.dumps({"method": self.command, "path": self.path, "body": body,
                          "type": self.headers.get("Content-Type", "")}).encode()
        self.send_response(200); self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(out))); self.end_headers(); self.wfile.write(out)
    do_GET = do_POST = _go
    def log_message(self, *a): pass

PORT = int(sys.argv[1]) if len(sys.argv) > 1 else 8765
ThreadingHTTPServer(("127.0.0.1", PORT), H).serve_forever()
