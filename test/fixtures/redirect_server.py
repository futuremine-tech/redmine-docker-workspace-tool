#!/usr/bin/env python3
# test/fixtures/redirect_server.py
# RDC-REQ-F0402/F0403 302リダイレクト追跡テスト用の最小HTTPサーバー。
# GET / には 302 (Location: /after-redirect) を返し、
# GET /after-redirect には引数で指定した本文を200で返す。
# 起動直後に実際にbindしたポート番号を1行で標準出力へ出す。

import http.server
import sys


def make_handler(body: bytes):
    class Handler(http.server.BaseHTTPRequestHandler):
        def do_GET(self):
            if self.path == "/":
                self.send_response(302)
                self.send_header("Location", "/after-redirect")
                self.end_headers()
            else:
                self.send_response(200)
                self.send_header("Content-Length", str(len(body)))
                self.end_headers()
                self.wfile.write(body)

        def log_message(self, *args):
            pass

    return Handler


def main():
    body_path = sys.argv[1]
    with open(body_path, "rb") as f:
        body = f.read()
    httpd = http.server.HTTPServer(("127.0.0.1", 0), make_handler(body))
    print(httpd.server_address[1], flush=True)
    httpd.serve_forever()


if __name__ == "__main__":
    main()
