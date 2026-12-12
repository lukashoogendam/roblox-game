#!/usr/bin/env python3
"""Native Linux replacement for Roblox Studio's StudioMCP.exe proxy.

Roblox Studio's built-in MCP server ("Enable Studio as MCP server") connects as a WebSocket
client to ws://localhost:13469/studio and speaks plain MCP JSON-RPC over it. StudioMCP.exe
normally hosts that port and relays to an MCP client over stdio, but under Wine (Vinegar) it never
accepts the connection. This script does the same job natively:

    Claude Code  <-- stdio (newline-delimited JSON-RPC) -->  this bridge  <-- WebSocket -->  Studio

Usage (Claude Code):  claude mcp add --scope user roblox-studio-builtin -- python3 /path/studio_mcp_bridge.py
Stdlib only. Logs go to stderr.
"""

import base64
import hashlib
import itertools
import json
import os
import socket
import struct
import sys
import threading
import time

HOST, PORT = "127.0.0.1", 13469
WS_GUID = b"258EAFA5-E914-47DA-95CA-C5AB0DC85B11"
TOKEN_FILE = os.path.expanduser(
    "~/.var/app/org.vinegarhq.Vinegar/data/vinegar/appdata/Roblox/StudioMCP/auth.token"
)
STUDIO_WAIT_S = 20  # how long tools/list waits for a Studio to connect
CALL_TIMEOUT_S = 900

out_lock = threading.Lock()


def log(*a):
    print("[studio-bridge]", *a, file=sys.stderr, flush=True)


def emit(msg):
    """Write one JSON-RPC message to the MCP client (stdout)."""
    with out_lock:
        sys.stdout.write(json.dumps(msg, separators=(",", ":")) + "\n")
        sys.stdout.flush()


# ── WebSocket plumbing ────────────────────────────────────────────────────


def recv_exact(sock, n):
    buf = b""
    while len(buf) < n:
        chunk = sock.recv(n - len(buf))
        if not chunk:
            raise EOFError
        buf += chunk
    return buf


class Studio:
    """One connected Studio instance."""

    def __init__(self, sock):
        self.sock = sock
        self.send_lock = threading.Lock()
        self.ids = itertools.count(1)
        self.pending = {}  # our id -> [event, response]
        self.session_id = None
        self.alive = True

    def send(self, msg, op=1):
        data = json.dumps(msg, separators=(",", ":")).encode() if op == 1 else msg
        n = len(data)
        hdr = bytes([0x80 | op])
        if n < 126:
            hdr += bytes([n])
        elif n < 65536:
            hdr += bytes([126]) + struct.pack(">H", n)
        else:
            hdr += bytes([127]) + struct.pack(">Q", n)
        with self.send_lock:
            self.sock.sendall(hdr + data)

    def read_message(self):
        parts = []
        while True:
            h = recv_exact(self.sock, 2)
            fin, op = h[0] & 0x80, h[0] & 0x0F
            ln, masked = h[1] & 0x7F, h[1] & 0x80
            if ln == 126:
                ln = struct.unpack(">H", recv_exact(self.sock, 2))[0]
            elif ln == 127:
                ln = struct.unpack(">Q", recv_exact(self.sock, 8))[0]
            mask = recv_exact(self.sock, 4) if masked else None
            payload = recv_exact(self.sock, ln)
            if mask:
                payload = bytes(b ^ mask[i % 4] for i, b in enumerate(payload))
            if op == 8:
                raise EOFError
            if op == 9:
                self.send(payload, op=10)
                continue
            if op == 10:
                continue
            parts.append(payload)
            if fin:
                return b"".join(parts)

    def request(self, method, params=None, timeout=CALL_TIMEOUT_S):
        rid = next(self.ids)
        ev = threading.Event()
        self.pending[rid] = [ev, None]
        msg = {"jsonrpc": "2.0", "id": rid, "method": method}
        if params is not None:
            msg["params"] = params
        self.send(msg)
        if not ev.wait(timeout):
            self.pending.pop(rid, None)
            raise TimeoutError(f"Studio did not answer {method} within {timeout}s")
        return self.pending.pop(rid)[1]

    def reader(self):
        try:
            while True:
                msg = json.loads(self.read_message())
                if "id" in msg and "method" not in msg:  # response to us
                    slot = self.pending.get(msg["id"])
                    if slot:
                        slot[1] = msg
                        slot[0].set()
                elif "method" in msg and "id" in msg:  # request from Studio
                    if msg["method"] == "ping":
                        self.send({"jsonrpc": "2.0", "id": msg["id"], "result": {}})
                    else:
                        self.send({"jsonrpc": "2.0", "id": msg["id"],
                                   "error": {"code": -32601, "message": "not supported by bridge"}})
                elif msg.get("method") == "notifications/tools/list_changed":
                    emit({"jsonrpc": "2.0", "method": "notifications/tools/list_changed"})
        except (EOFError, OSError, ValueError) as e:
            log("studio disconnected:", repr(e))
        finally:
            self.alive = False
            for slot in list(self.pending.values()):
                slot[1] = {"error": {"code": -32000, "message": "Studio disconnected"}}
                slot[0].set()
            with studios_lock:
                if self in studios:
                    studios.remove(self)
            try:
                self.sock.close()
            except OSError:
                pass


studios = []
studios_lock = threading.Lock()
studio_connected = threading.Event()


def expected_token():
    try:
        return open(TOKEN_FILE).read().strip()
    except OSError:
        return None


def handle_connection(sock):
    try:
        req = b""
        while b"\r\n\r\n" not in req:
            chunk = sock.recv(4096)
            if not chunk:
                return
            req += chunk
        headers = {}
        for line in req.split(b"\r\n")[1:]:
            if b":" in line:
                k, v = line.split(b":", 1)
                headers[k.strip().lower()] = v.strip()
        token = expected_token()
        auth = headers.get(b"authorization", b"").decode()
        if token and auth != f"Bearer {token}":
            log("rejected connection with wrong token")
            sock.sendall(b"HTTP/1.1 401 Unauthorized\r\nContent-Length: 0\r\n\r\n")
            sock.close()
            return
        accept = base64.b64encode(hashlib.sha1(headers[b"sec-websocket-key"] + WS_GUID).digest())
        sock.sendall(b"HTTP/1.1 101 Switching Protocols\r\nUpgrade: websocket\r\nConnection: Upgrade\r\n"
                     b"Sec-WebSocket-Accept: " + accept + b"\r\n\r\n")
        st = Studio(sock)
        threading.Thread(target=st.reader, daemon=True).start()
        init = st.request("initialize", {
            "protocolVersion": "2025-06-18",
            "capabilities": {},
            "clientInfo": {"name": "studio-mcp-linux-bridge", "version": "0.1"},
        }, timeout=30)
        st.session_id = init.get("result", {}).get("_meta", {}).get("studioSessionId")
        st.send({"jsonrpc": "2.0", "method": "notifications/initialized"})
        with studios_lock:
            studios.append(st)
        studio_connected.set()
        log("studio connected, session", st.session_id)
        emit({"jsonrpc": "2.0", "method": "notifications/tools/list_changed"})
    except Exception as e:  # noqa: BLE001 - keep the server alive
        log("handshake failed:", repr(e))
        try:
            sock.close()
        except OSError:
            pass


def ws_server():
    srv = socket.socket()
    srv.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
    try:
        srv.bind((HOST, PORT))
    except OSError as e:
        log(f"cannot bind {HOST}:{PORT} ({e}); is another bridge or StudioMCP running?")
        return
    srv.listen(8)
    log(f"waiting for Roblox Studio on ws://{HOST}:{PORT}/studio")
    while True:
        conn, _ = srv.accept()
        threading.Thread(target=handle_connection, args=(conn,), daemon=True).start()


# ── MCP side (stdio) ──────────────────────────────────────────────────────

LIST_STUDIOS_TOOL = {
    "name": "list_roblox_studios",
    "description": "List connected Roblox Studio instances (studio_id values). studio_id may be omitted "
                   "on other tools; it then defaults to the first connected Studio.",
    "inputSchema": {"type": "object", "properties": {}},
    "annotations": {"readOnlyHint": True},
}


def current_studio(wait=0):
    if wait and not studios:
        studio_connected.wait(wait)
    with studios_lock:
        live = [s for s in studios if s.alive]
    return live[0] if live else None


def make_optional_studio_id(tool):
    schema = tool.get("inputSchema") or {}
    req = schema.get("required")
    if isinstance(req, list) and "studio_id" in req:
        schema["required"] = [r for r in req if r != "studio_id"]
    return tool


def handle_client(msg):
    method, mid = msg.get("method"), msg.get("id")
    if method == "initialize":
        emit({"jsonrpc": "2.0", "id": mid, "result": {
            "protocolVersion": msg.get("params", {}).get("protocolVersion", "2025-06-18"),
            "capabilities": {"tools": {"listChanged": True}},
            "serverInfo": {"name": "RobloxStudio (linux bridge)", "version": "0.1"},
            "instructions": "Roblox Studio's built-in MCP tools, relayed natively from Linux. Much of Roblox is "
                            "newer than your training: look things up instead of relying on memory. Before any "
                            "Roblox task, call list_roblox_skills and load each skill that fits with get_roblox_skill.",
        }})
    elif method == "ping":
        emit({"jsonrpc": "2.0", "id": mid, "result": {}})
    elif method == "tools/list":
        st = current_studio(wait=STUDIO_WAIT_S)
        tools = []
        if st:
            resp = st.request("tools/list", msg.get("params"), timeout=60)
            tools = [make_optional_studio_id(t) for t in resp.get("result", {}).get("tools", [])]
        if not any(t.get("name") == "list_roblox_studios" for t in tools):
            tools.insert(0, LIST_STUDIOS_TOOL)  # fallback when Studio isn't connected yet
        emit({"jsonrpc": "2.0", "id": mid, "result": {"tools": tools}})
    elif method == "tools/call":
        params = dict(msg.get("params") or {})
        if params.get("name") == "list_roblox_studios" and not current_studio():
            with studios_lock:
                info = [{"studio_id": s.session_id} for s in studios if s.alive]
            emit({"jsonrpc": "2.0", "id": mid, "result": {
                "content": [{"type": "text", "text": json.dumps(info)}]}})
            return
        args = dict(params.get("arguments") or {})
        with studios_lock:
            st = next((s for s in studios if s.alive and s.session_id == args.get("studio_id")), None)
        st = st or current_studio(wait=5)
        if not st:
            emit({"jsonrpc": "2.0", "id": mid, "result": {"isError": True, "content": [{
                "type": "text", "text": "No Roblox Studio connected. In Studio: Assistant > ... > Manage MCP "
                                        "Servers > Enable Studio as MCP server."}]}})
            return
        args.setdefault("studio_id", st.session_id)
        params["arguments"] = args
        try:
            resp = st.request("tools/call", params)
        except TimeoutError as e:
            resp = {"error": {"code": -32000, "message": str(e)}}
        out = {"jsonrpc": "2.0", "id": mid}
        out.update({k: v for k, v in resp.items() if k in ("result", "error")})
        emit(out)
    elif mid is not None:
        emit({"jsonrpc": "2.0", "id": mid, "error": {"code": -32601, "message": f"unsupported: {method}"}})


def main():
    threading.Thread(target=ws_server, daemon=True).start()
    for line in sys.stdin:
        line = line.strip()
        if not line:
            continue
        try:
            msg = json.loads(line)
        except ValueError:
            continue
        # tool calls can be slow: handle each request on its own thread
        threading.Thread(target=handle_client, args=(msg,), daemon=True).start()
    time.sleep(0.2)


if __name__ == "__main__":
    main()
