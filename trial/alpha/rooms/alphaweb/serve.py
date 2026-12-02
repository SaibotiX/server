# serve.py — the made-up program of a trial room (trial/trial.sh): it answers
# every request under its base path with its own name, and nothing else.
#   serve.py <port> <name>
# Standard library only; it listens on every address of its namespace, as a
# room's program must, and logs nothing.
import http.server
import sys

PORT = int(sys.argv[1])
NAME = sys.argv[2]


class Room(http.server.BaseHTTPRequestHandler):
    def answer(self):
        inside = self.path == "/" + NAME or self.path.startswith("/" + NAME + "/")
        body = (NAME + "\n").encode() if inside else b"no such path\n"
        self.send_response(200 if inside else 404)
        self.send_header("Content-Type", "text/plain")
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        if self.command != "HEAD":
            self.wfile.write(body)

    do_GET = do_POST = do_HEAD = answer

    def log_message(self, *args):
        pass


http.server.ThreadingHTTPServer(("0.0.0.0", PORT), Room).serve_forever()
