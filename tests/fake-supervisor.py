"""Just enough of the Supervisor API for the add-on to start outside Home Assistant.

The add-on options are re-read from /options.json on every request.
"""

import json
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer


class Handler(BaseHTTPRequestHandler):
    def reply(self, data):
        body = json.dumps({"result": "ok", "data": data}).encode()
        self.send_response(200)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)

    def do_GET(self):
        if self.path == "/addons/self/options/config":
            with open("/options.json", encoding="utf-8") as options:
                self.reply(json.load(options))
        elif self.path == "/supervisor/info":
            self.reply({"addons": [{"slug": "test_grafana"}]})
        else:
            self.reply({"slug": "test_teslamate", "ingress_entry": "/api/hassio_ingress/test"})

    def do_POST(self):
        self.reply({})


ThreadingHTTPServer(("0.0.0.0", 80), Handler).serve_forever()
