"""RUDR9 long-task alert — Hermes shell hook handler (stdlib only).

Replaces the original handler that relied on a non-existent ``agent:step``
event and a directory-based hook convention Hermes never loads. Hermes
v0.17 fires shell hooks by running the configured command with a JSON
payload on stdin (see agent/shell_hooks.py "Wire protocol"):

    {"hook_event_name": "...", "tool_name": "...", "session_id": "...",
     "cwd": "...", "extra": {...}}

Counts tool calls per session in a small state file (each event spawns a
fresh subprocess, so in-memory counters do not survive), fires ONE Telegram
alert when a session crosses RUDR9_HOOK_THRESHOLD (default 15) tool calls,
then disarms itself for that session. Cleans up the counter on
on_session_end. No-op unless TELEGRAM_BOT_TOKEN and TELEGRAM_HOME_CHANNEL
are set.
"""

import hashlib
import json
import os
import sys
import urllib.request

THRESHOLD = int(os.getenv("RUDR9_HOOK_THRESHOLD", "15"))
BOT_TOKEN = os.getenv("TELEGRAM_BOT_TOKEN", "")
CHAT_ID = os.getenv("TELEGRAM_HOME_CHANNEL", "")
STATE_DIR = os.getenv(
    "RUDR9_HOOK_STATE", os.path.join(os.path.expanduser("~"), ".cache", "rudr9-hooks")
)


def _state_file(session_id: str) -> str:
    os.makedirs(STATE_DIR, exist_ok=True)
    digest = hashlib.sha1(session_id.encode("utf-8", "replace")).hexdigest()
    return os.path.join(STATE_DIR, digest + ".count")


def _send_alert(session_id: str, count: int) -> None:
    text = (
        "\u26a0\ufe0f RUDR9: agent session {sid} hit {n} tool calls. "
        "Check the Kanban board for a possible stuck loop."
    ).format(sid=session_id, n=count)
    payload = json.dumps({"chat_id": CHAT_ID, "text": text}).encode("utf-8")
    req = urllib.request.Request(
        "https://api.telegram.org/bot{token}/sendMessage".format(token=BOT_TOKEN),
        data=payload,
        headers={"Content-Type": "application/json"},
    )
    try:
        urllib.request.urlopen(req, timeout=10)
    except Exception:
        pass  # alerts are best-effort; never crash the agent


def main() -> int:
    if not (BOT_TOKEN and CHAT_ID):
        return 0
    try:
        payload = json.load(sys.stdin)
    except Exception:
        return 0

    event = payload.get("hook_event_name", "")
    session_id = payload.get("session_id") or "unknown"
    state = _state_file(session_id)

    if event == "post_tool_call":
        try:
            count = int(open(state, "r").read().strip() or "0")
        except Exception:
            count = 0
        count += 1
        if count == THRESHOLD:
            _send_alert(session_id, count)
            count += 1_000_000  # disarm: alert exactly once per session
        with open(state, "w") as f:
            f.write(str(count))
    elif event == "on_session_end":
        try:
            os.remove(state)
        except OSError:
            pass
    return 0


if __name__ == "__main__":
    sys.exit(main())
