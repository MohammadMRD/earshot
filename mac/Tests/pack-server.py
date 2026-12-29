"""Local deterministic HTTP failures for the pack installer."""
import http.server
import pathlib
import sys
import time


class Packs(http.server.BaseHTTPRequestHandler):
    def log_message(self, *_):
        pass

    def do_GET(self):
        slow = self.path.endswith("/slow.tzf.gz")
        data = bytes(65536) if slow else b"far too long" if "long" in self.path else b"damaged"
        self.send_response(200)
        self.send_header("Content-Length", str(len(data) * (128 if slow else 1)))
        self.end_headers()
        try:
            for _ in range(128 if slow else 1):
                self.wfile.write(data)
                self.wfile.flush()
                if slow:
                    time.sleep(0.03)
        except (BrokenPipeError, ConnectionResetError):
            pass


with http.server.ThreadingHTTPServer(("127.0.0.1", 0), Packs) as httpd:
    pathlib.Path(sys.argv[1]).write_text(str(httpd.server_port))
    httpd.serve_forever()
