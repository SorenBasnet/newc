#!/usr/bin/env python3
"""Mock model server for tests/ai. argv[1] = JSON-lines file recording every request.
Prints the chosen port on the first stdout line."""
import json, sys, time
from http.server import BaseHTTPRequestHandler, HTTPServer

LOG = sys.argv[1]

class H(BaseHTTPRequestHandler):
    protocol_version = "HTTP/1.1"

    def log_message(self, *a):
        pass

    def _reply(self, status, obj=None, headers=None, raw=None):
        body = raw if raw is not None else json.dumps(obj).encode()
        self.send_response(status)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(body)))
        for k, v in (headers or {}).items():
            self.send_header(k, v)
        self.end_headers()
        self.wfile.write(body)

    def _sse(self, events):
        """Streams events in 5-byte pieces, so multibyte characters split across writes."""
        payload = b"".join(events)
        self.send_response(200)
        self.send_header("Content-Type", "text/event-stream")
        self.send_header("Connection", "close")
        self.end_headers()
        self.close_connection = True
        for i in range(0, len(payload), 5):
            self.wfile.write(payload[i:i + 5])
            self.wfile.flush()
            time.sleep(0.001)

    @staticmethod
    def _ev(name, obj):
        return ("event: %s\ndata: %s\n\n" % (name, json.dumps(obj, ensure_ascii=False))).encode()

    def _handle(self):
        n = int(self.headers.get("Content-Length") or 0)
        raw = self.rfile.read(n) if n else b""
        try:
            body = json.loads(raw) if raw else None
        except ValueError:
            body = None
        path = self.path.split("?")[0]
        with open(LOG, "a") as f:
            f.write(json.dumps({"method": self.command, "path": path,
                                "headers": {k.lower(): v for k, v in self.headers.items()},
                                "body": body}) + "\n")
        key = self.headers.get("x-api-key") or self.headers.get("authorization") or ""
        if path in ("/v1/models", "/oa/models"):
            return self._reply(200, {"data": [{"id": "mock-a"}, {"id": "mock-b"}]})
        if path == "/v1/messages":
            if "bad" in key:
                # echoes the key back, to prove the client redacts it
                return self._reply(401, {"type": "error", "error": {"type": "authentication_error",
                                         "message": "invalid x-api-key: " + key}})
            if (body or {}).get("stream"):
                ev = self._ev
                return self._sse([
                    ev("message_start", {"type": "message_start", "message": {"id": "m"}}),
                    b": ping comment\n\n",
                    ev("content_block_start", {"type": "content_block_start", "index": 0, "content_block": {"type": "thinking"}}),
                    ev("content_block_delta", {"type": "content_block_delta", "index": 0, "delta": {"type": "thinking_delta", "thinking": "hm"}}),
                    ev("content_block_delta", {"type": "content_block_delta", "index": 1, "delta": {"type": "text_delta", "text": "H\u00e9llo "}}),
                    ev("content_block_delta", {"type": "content_block_delta", "index": 1, "delta": {"type": "text_delta", "text": "\U0001F30D world"}}),
                    ev("message_delta", {"type": "message_delta", "delta": {"stop_reason": "end_turn"}}),
                    ev("message_stop", {"type": "message_stop"}),
                ])
            return self._reply(200, {"type": "message", "model": (body or {}).get("model"),
                "stop_reason": "end_turn",
                "content": [{"type": "thinking", "thinking": "hmm"}, {"type": "text", "text": "Hello "},
                            {"type": "fallback", "x": 1}, {"type": "text", "text": "world"}],
                "usage": {"input_tokens": 11, "output_tokens": 7}})
        if path.startswith("/maxtokens"):
            return self._reply(200, {"stop_reason": "max_tokens", "content": [{"type": "text", "text": "x"}]})
        if path.startswith("/refusal"):
            return self._reply(200, {"stop_reason": "refusal", "content": []})
        if path == "/cut/v1/messages":
            return self._sse([self._ev("content_block_delta", {"type": "content_block_delta", "delta": {"type": "text_delta", "text": "part"}})])
        if path == "/oa/chat/completions" and (body or {}).get("stream"):
            def chunk(c, fin=None):
                return ("data: %s\n\n" % json.dumps({"choices": [{"delta": c, "finish_reason": fin}]}, ensure_ascii=False)).encode()
            return self._sse([chunk({"role": "assistant", "content": ""}), chunk({"content": "H\u00e9llo "}),
                              chunk({"content": "\U0001F30D world"}), chunk({}, "stop"), b"data: [DONE]\n\n"])
        if path == "/oalength/chat/completions" and (body or {}).get("stream"):
            c = ("data: %s\n\n" % json.dumps({"choices": [{"delta": {"content": "part"}, "finish_reason": None}]})).encode()
            d = ("data: %s\n\n" % json.dumps({"choices": [{"delta": {}, "finish_reason": "length"}]})).encode()
            return self._sse([c, d])
        if path == "/oa/chat/completions":
            return self._reply(200, {"model": "mock-a", "choices": [{"finish_reason": "stop",
                "message": {"role": "assistant", "content": "{\"answer\":\"hi\"}"}}],
                "usage": {"prompt_tokens": 5, "completion_tokens": 3}})
        if path == "/oarefusal/chat/completions":
            return self._reply(200, {"choices": [{"finish_reason": "stop",
                "message": {"role": "assistant", "content": None, "refusal": "I can't help with that."}}]})
        if path == "/oalength/chat/completions":
            return self._reply(200, {"choices": [{"finish_reason": "length", "message": {"content": "x"}}]})
        if path.startswith("/redirect"):
            return self._reply(302, {}, {"Location": "/v1/models"})
        if path == "/plainerr/models":
            return self._reply(500, raw=b"boom plain text")
        self._reply(404, {"error": {"message": "not found"}})

    do_GET = do_POST = _handle

srv = HTTPServer(("127.0.0.1", 0), H)
print(srv.server_address[1], flush=True)
srv.serve_forever()
