#!/usr/bin/env python3
"""Capture-only stand-in for the Claude API: record each /v1/messages request body, answer 529.

usage: fm-claude-request-capture.py <port-file> <capture-file> [<reads-file>]

Binds an ephemeral loopback port, writes it to <port-file>, appends one JSON request body per
line to <capture-file>, and never contacts a model, so a run costs no tokens.
With <reads-file> it answers a scripted turn instead of 529: one Read call for each path
listed there, then the text FM-TURN-DONE once the request carries the tool results.
"""
import http.server
import json
import sys

port_file, capture_file = sys.argv[1], sys.argv[2]
reads_file = sys.argv[3] if len(sys.argv) > 3 else None


def scripted_blocks(request):
    answered = any(
        block.get("type") == "tool_result"
        for message in request.get("messages", [])
        if isinstance(message.get("content"), list)
        for block in message["content"]
    )
    if answered or all(tool.get("name") != "Read" for tool in request.get("tools", [])):
        return [{"type": "text", "text": "FM-TURN-DONE"}]
    with open(reads_file) as handle:
        paths = handle.read().splitlines()
    return [
        {"type": "tool_use", "id": f"toolu_{index}", "name": "Read", "input": {"file_path": path}}
        for index, path in enumerate(paths)
    ]


def scripted_events(model, blocks):
    message = {"id": "msg_1", "type": "message", "role": "assistant", "model": model, "content": [],
               "stop_reason": None, "usage": {"input_tokens": 1, "output_tokens": 1}}
    yield {"type": "message_start", "message": message}
    for index, block in enumerate(blocks):
        if block["type"] == "tool_use":
            start = {**block, "input": {}}
            delta = {"type": "input_json_delta", "partial_json": json.dumps(block["input"])}
        else:
            start = {**block, "text": ""}
            delta = {"type": "text_delta", "text": block["text"]}
        yield {"type": "content_block_start", "index": index, "content_block": start}
        yield {"type": "content_block_delta", "index": index, "delta": delta}
        yield {"type": "content_block_stop", "index": index}
    stop = "tool_use" if blocks[0]["type"] == "tool_use" else "end_turn"
    yield {"type": "message_delta", "delta": {"stop_reason": stop}, "usage": {"output_tokens": 1}}
    yield {"type": "message_stop"}


def scripted_stream(request):
    events = scripted_events(request["model"], scripted_blocks(request))
    return "".join(f"event: {event['type']}\ndata: {json.dumps(event)}\n\n" for event in events).encode()


class Handler(http.server.BaseHTTPRequestHandler):
    def log_message(self, *args):
        pass

    def send(self, status, content_type, reply):
        self.send_response(status)
        self.send_header("content-type", content_type)
        self.send_header("content-length", str(len(reply)))
        self.end_headers()
        self.wfile.write(reply)

    def do_POST(self):
        body = self.rfile.read(int(self.headers.get("content-length", 0)))
        is_turn = "/v1/messages" in self.path and "count_tokens" not in self.path
        if is_turn:
            with open(capture_file, "ab") as out:
                out.write(body.replace(b"\n", b" ") + b"\n")
        if is_turn and reads_file:
            self.send(200, "text/event-stream", scripted_stream(json.loads(body)))
            return
        reply = b'{"type":"error","error":{"type":"overloaded_error","message":"capture only"}}'
        self.send(529, "application/json", reply)

    do_GET = do_POST


server = http.server.ThreadingHTTPServer(("127.0.0.1", 0), Handler)
with open(port_file, "w") as out:
    out.write(str(server.server_address[1]))
server.serve_forever()
