"""RUDR9 Guard Plugin — enforces role boundaries at the tool-call level.

Belt + suspenders on top of per-profile toolset restrictions. Even if a
toolset is misconfigured, this plugin catches the violation.

BLOCKING CONTRACT (load-bearing — do not change the return shape):
Hermes core (``hermes_cli/plugins.py::get_pre_tool_call_block_message``)
only honors a pre_tool_call return of ``{"action": "block", "message": str}``.
Any other dict (e.g. ``{"block": True, "reason": ...}``) is silently
ignored so observer-only hooks keep working. See plugins/security-guidance
for the canonical in-tree example.

PROFILE DETECTION:
The kanban dispatcher sets ``HERMES_PROFILE`` when spawning workers; plain
``hermes -p <role>`` sessions set ``HERMES_HOME`` to the profile home
(``.../profiles/<name>``). We check both so the guard works in CLI and
gateway-dispatched sessions alike.
"""

import logging
import os

from .rules import is_allowed

logger = logging.getLogger(__name__)


def _get_profile() -> str:
    """Identify the active profile: HERMES_PROFILE env (dispatcher-spawned
    workers) > HERMES_HOME path (CLI ``-p`` sessions) > default."""
    env_profile = os.environ.get("HERMES_PROFILE")
    if env_profile:
        return env_profile
    home = os.environ.get("HERMES_HOME", "")
    parts = home.rstrip("/").split("/")
    if len(parts) >= 2 and parts[-2] == "profiles":
        return parts[-1]
    return "default"


def on_pre_tool_call(tool_name: str = "", args: object = None, **kwargs):
    """Run before any tool executes in this profile's session.

    Returns a block directive when the profile is not allowed to call the
    tool, otherwise None (allow). Unknown profiles are not blocked here —
    per-profile toolset restrictions are the first layer for those.
    """
    profile = _get_profile()
    if not is_allowed(profile, tool_name):
        logger.warning("RUDR9 guard blocked %s for profile %s", tool_name, profile)
        return {
            "action": "block",
            "message": (
                "RUDR9: role '{profile}' cannot use '{tool_name}' "
                "(not in its authority matrix). Escalate via a kanban task "
                "comment to the CTO if this capability is genuinely required."
            ).format(profile=profile, tool_name=tool_name),
        }
    return None


def register(ctx):
    ctx.register_hook("pre_tool_call", on_pre_tool_call)
