#!/usr/bin/env python3
"""
Antigravity IDE Companion Bridge for NOVA by Arpit.
Receives live workflow runs over local Wi-Fi from your Android phone, writes readable
Markdown + JSON traces into `workflows/live_runs/` for viewing right inside Antigravity IDE,
and serves a Tahoe Liquid Glass live workflow dashboard at http://localhost:8765.
"""

from __future__ import annotations

import datetime
import html
import json
import os
import socket
import threading
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path

ROOT_DIR = Path(__file__).resolve().parent.parent
LIVE_DIR = ROOT_DIR / "workflows" / "live_runs"
LIVE_DIR.mkdir(parents=True, exist_ok=True)
LATEST_JSON = LIVE_DIR / "latest_workflow.json"
LATEST_MD = LIVE_DIR / "latest_workflow.md"
HISTORY_JSON = LIVE_DIR / "history.json"

_LOCK = threading.Lock()


def get_lan_ip() -> str:
    try:
        with socket.socket(socket.AF_INET, socket.SOCK_DGRAM) as s:
            s.connect(("8.8.8.8", 80))
            return s.getsockname()[0]
    except Exception:
        return "127.0.0.1"


def load_history() -> list[dict]:
    if not HISTORY_JSON.exists():
        return []
    try:
        data = json.loads(HISTORY_JSON.read_text(encoding="utf-8"))
        return data if isinstance(data, list) else []
    except Exception:
        return []


def save_workflow_run(payload: dict) -> None:
    with _LOCK:
        LATEST_JSON.write_text(json.dumps(payload, indent=2), encoding="utf-8")

        history = load_history()
        run_id = payload.get("runId", "")
        updated = False
        for idx, item in enumerate(history):
            if item.get("runId") == run_id and run_id:
                history[idx] = payload
                updated = True
                break
        if not updated:
            history.append(payload)
        history = history[-25:]
        HISTORY_JSON.write_text(json.dumps(history, indent=2), encoding="utf-8")

        ts = datetime.datetime.now().strftime("%Y-%m-%d %H:%M:%S")
        goal = payload.get("goal", "Voice Workflow")
        mode = payload.get("mode", "agent")
        status = payload.get("status", "running")
        steps = payload.get("steps", [])

        lines = [
            f"# NOVA Live Workflow — {goal}",
            "",
            f"- **Run ID:** `{run_id}`",
            f"- **Mode:** `{mode}`",
            f"- **Status:** `{status}`",
            f"- **Updated:** `{ts}`",
            "",
            "## Steps",
        ]
        for i, step in enumerate(steps, start=1):
            st = step.get("status", "pending")
            mark = {"done": "[x]", "in_progress": "[~]", "failed": "[!]"}.get(st, "[ ]")
            detail = f" — {step['detail']}" if step.get("detail") else ""
            lines.append(f"{i}. {mark} **{step.get('title', '')}** (`{st}`){detail}")

        LATEST_MD.write_text("\n".join(lines) + "\n", encoding="utf-8")


DASHBOARD_HTML = """<!doctype html>
<html lang="en">
<head>
  <meta charset="utf-8" />
  <meta name="viewport" content="width=device-width, initial-scale=1" />
  <title>NOVA Workflow Viewer — Antigravity IDE</title>
  <style>
    :root {
      --bg: #07090e;
      --glass: rgba(255,255,255,0.06);
      --border: rgba(255,255,255,0.16);
      --text: #f3f6fc;
      --muted: #8c97aa;
      --ice: #96c7f8;
      --amber: #e5b980;
      --sage: #83d9ba;
      --coral: #ee8b94;
    }
    body {
      margin: 0; font-family: -apple-system, BlinkMacSystemFont, "SF Pro Display", Inter, sans-serif;
      background: radial-gradient(circle at top left, #101724, var(--bg) 60%);
      color: var(--text); min-height: 100vh; padding: 28px 20px;
    }
    .wrap { max-width: 860px; margin: 0 auto; }
    .card {
      background: var(--glass); border: 1px solid var(--border);
      backdrop-filter: blur(26px); border-radius: 22px; padding: 22px; margin-bottom: 18px;
      box-shadow: inset 0 1px 0 rgba(255,255,255,0.2);
    }
    .badge {
      display: inline-block; padding: 3px 10px; border-radius: 999px; font-size: 12px; font-weight: 600;
      background: rgba(150,199,248,0.14); color: var(--ice); border: 1px solid rgba(150,199,248,0.28);
    }
    .step {
      display: flex; gap: 12px; align-items: flex-start; padding: 12px; border-radius: 14px;
      background: rgba(255,255,255,0.035); border: 1px solid rgba(255,255,255,0.08); margin-top: 10px;
    }
    .dot { width: 10px; height: 10px; border-radius: 50%; margin-top: 5px; flex-shrink: 0; }
    .done { background: var(--sage); } .in_progress { background: var(--amber); }
    .failed { background: var(--coral); } .pending { background: var(--muted); }
    small { color: var(--muted); }
  </style>
</head>
<body>
  <div class="wrap">
    <div class="card">
      <div style="display:flex; justify-content:space-between; align-items:center; gap:12px;">
        <div>
          <strong style="letter-spacing:0.1em; font-size:19px;">NOVA</strong>
          <span style="font-size:13px; color:#c2cbd9;">Workflow Mirror · Antigravity IDE</span>
        </div>
        <span class="badge" id="status-pill">Waiting for phone</span>
      </div>
      <p style="margin:10px 0 0; color:#8c97aa; font-size:13px;">
        Auto-refreshes every 1.5s and saves live traces to <code>workflows/live_runs/latest_workflow.md</code>.
      </p>
    </div>
    <div id="content" class="card"><small>Run a voice workflow on NOVA to see live steps here.</small></div>
  </div>
  <script>
    async function poll() {
      try {
        const res = await fetch('/api/history');
        const list = await res.json();
        const box = document.getElementById('content');
        const pill = document.getElementById('status-pill');
        if (!list.length) return;
        const latest = list[list.length - 1];
        pill.textContent = (latest.mode || 'agent').toUpperCase() + ' · ' + (latest.status || 'idle');
        box.innerHTML = list.slice().reverse().slice(0, 6).map(run => {
          const stepsHtml = (run.steps || []).map(s => `
            <div class="step">
              <div class="dot ${s.status || 'pending'}"></div>
              <div>
                <div style="font-weight:600; font-size:14px;">${s.title || ''}</div>
                ${s.detail ? `<small>${s.detail}</small>` : ''}
              </div>
            </div>`).join('');
          return `<div style="margin-bottom:20px;">
            <div style="font-weight:700; font-size:16px;">${run.goal || 'Workflow'}</div>
            <small>${run.runId || ''} · ${run.status || ''}</small>
            ${stepsHtml}
          </div>`;
        }).join('<hr style="border:none;border-top:1px solid rgba(255,255,255,0.1);margin:16px 0;"/>');
      } catch (e) {}
    }
    poll();
    setInterval(poll, 1500);
  </script>
</body>
</html>"""


class BridgeHandler(BaseHTTPRequestHandler):
    def log_message(self, format: str, *args) -> None:
        return

    def _send(self, code: int, body: bytes, content_type: str = "application/json") -> None:
        self.send_response(code)
        self.send_header("Content-Type", content_type)
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)

    def do_GET(self) -> None:
        if self.path == "/health":
            self._send(200, json.dumps({"ok": True, "service": "nova-ide-bridge"}).encode())
        elif self.path == "/api/history":
            with _LOCK:
                hist = load_history()
            self._send(200, json.dumps(hist).encode())
        else:
            self._send(200, DASHBOARD_HTML.encode("utf-8"), "text/html; charset=utf-8")

    def do_POST(self) -> None:
        if self.path != "/workflow":
            self._send(404, b'{"error":"not_found"}')
            return
        length = int(self.headers.get("Content-Length", "0"))
        raw = self.rfile.read(min(length, 256_000))
        try:
            payload = json.loads(raw.decode("utf-8"))
            save_workflow_run(payload)
            self._send(200, b'{"ok":true}')
        except Exception as exc:
            self._send(400, json.dumps({"ok": False, "error": str(exc)}).encode())


def main() -> None:
    port = int(os.environ.get("NOVA_IDE_BRIDGE_PORT", "8765"))
    lan_ip = get_lan_ip()
    hostname = socket.gethostname()
    print(f"NOVA Antigravity IDE Bridge listening on port {port}")
    print(f"  Local viewer:   http://localhost:{port}")
    print(f"  Phone Wi-Fi URL: http://{lan_ip}:{port}  (or http://{hostname}.local:{port})")
    print(f"  IDE trace file: {LATEST_MD}")
    server = ThreadingHTTPServer(("0.0.0.0", port), BridgeHandler)
    try:
        server.serve_forever()
    except KeyboardInterrupt:
        print("\nShutting down NOVA IDE Bridge.")
        server.server_close()


if __name__ == "__main__":
    main()
