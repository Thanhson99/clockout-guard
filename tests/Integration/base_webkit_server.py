import json
import re
import time
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path
from sys import argv
from urllib.parse import urlsplit


calendar = Path("tests/Fixtures/base-calendar-div.html").read_text()
empty = re.sub(r'<div class="checkin-info">.*(?=</div></div>\n)', '<span class="none"></span>', calendar)


class Handler(BaseHTTPRequestHandler):
    def log_message(self, *args):
        pass

    def do_GET(self):
        if urlsplit(self.path).path == "/login":
            mode = urlsplit(self.path).query
            if mode == "blocked":
                return self.reply(200, '<title>Fixture sign-in</title><a id="continue" href="https://example.invalid/">Continue</a>')
            action = {"wrong": "wrong", "hang": "hang", "cancel": "hang", "script": "submit", "popup": "submit"}.get(mode, "submit")
            target = ' target="_blank"' if mode == "popup" else ""
            script = ("<script>document.addEventListener('submit', event => { event.preventDefault();"
                      "throw new Error('fixture'); });</script>") if mode == "script" else ""
            return self.reply(200, f'<title>Fixture sign-in</title><form action="/{action}" method="post"{target}>'
                                   f'<input type="password" value="fixture"><button type="submit">Sign in</button></form>{script}')
        if self.path == "/auth" or "fixture_session=1" not in (self.headers.get("Cookie") or ""):
            return self.reply(401)
        if self.path == "/forbidden":
            return self.reply(403)
        if self.path == "/http-error":
            return self.reply(404)
        if self.path == "/offline":
            return self.reply(503)
        if self.path in ("/slow", "/process"):
            time.sleep(3)
        if self.path == "/loading":
            source = json.dumps(calendar.replace("</script", "<\\/script"))
            return self.reply(200, f'<main aria-busy="true"></main><script>setTimeout(() => {{'
                                  f'document.body.innerHTML = {source}; }}, 6500)</script>')
        if self.path == "/invalid":
            return self.reply(200, "<main>Fixture without calendar</main>")
        if self.path == "/empty":
            return self.reply(200, empty)
        if self.path == "/out":
            return self.reply(200, calendar.replace('08:17</div>',
                                                    '08:17</div><div class="to"><em>Ra</em>: 18:10</div>'))
        self.reply(200, calendar)

    def do_POST(self):
        # Ignore the synthetic form body and report only the transport outcome.
        self.rfile.read(int(self.headers.get("Content-Length", "0")))
        if self.path == "/wrong":
            return self.reply(401, "<title>Fixture rejected</title>")
        if self.path == "/hang":
            time.sleep(2)
            return self.reply(200)
        if self.path != "/submit":
            return self.reply(404)
        self.send_response(303)
        self.send_header("Location", "/me")
        self.send_header("Set-Cookie", "fixture_session=1; HttpOnly; Max-Age=900; Path=/")
        self.end_headers()

    def reply(self, status, body="", cookie=False):
        self.send_response(status)
        self.send_header("Content-Type", "text/html; charset=utf-8")
        if cookie:
            self.send_header("Set-Cookie", "fixture_session=1; HttpOnly; Max-Age=900; Path=/")
        self.end_headers()
        try:
            self.wfile.write(body.encode())
        except (BrokenPipeError, ConnectionResetError):
            pass


with ThreadingHTTPServer(("127.0.0.1", 0), Handler) as server:
    Path(argv[1]).write_text(str(server.server_port))
    server.serve_forever()
