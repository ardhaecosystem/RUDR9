#!/bin/bash
# ============================================================================
# RUDR9 Installer
# ============================================================================
# Transforms a fresh Hermes Agent installation into a 9-role AI engineering
# organization. One command → full dev team operational.
#
# Usage:
#   ./install.sh                 # full install
#   ./install.sh --with-project  # also init .rudr9/ in current dir
#   ./install.sh --uninstall     # remove all RUDR9 profiles + artifacts
#   ./install.sh --dry-run       # show what would happen, change nothing
#
# ============================================================================

set -euo pipefail

# --- Colors ---
RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[0;33m'
CYAN='\033[0;36m'
BOLD='\033[1m'
NC='\033[0m'

# --- Config ---
HERMES_HOME="${HERMES_HOME:-$HOME/.hermes}"
ASSETS_DIR=""  # resolved below
DRY_RUN=false
WITH_PROJECT=false
UNINSTALL=false

# Profile descriptions (used by Kanban auto-decomposer for routing)
declare -A DESCRIPTIONS=(
  [planner]="Transforms requirements into engineering specifications with BDD acceptance criteria. Cannot write code."
  [architect]="Designs technical solutions, API contracts, system structure. Cannot implement or commit code."
  [vcm]="Owns Git workflow, branches, PRs, merges. Follows open-source GitHub Flow. Cannot write application logic."
  [builder]="Implements approved specifications and runs inline validation. Cannot change requirements or merge PRs."
  [security]="Reviews PRs for security vulnerabilities and secure coding practices. Cannot modify implementation."
  [performance]="Evaluates runtime efficiency, scalability, and resource utilization. Cannot rewrite implementation."
  [reviewer]="Final engineering quality gate before merge. Reviews spec, architecture, implementation, security, performance. Cannot edit code."
)

PROFILES=(planner architect vcm builder security performance reviewer)

# Profile path helper
profile_path() {
  if [ "$1" = "default" ]; then
    echo "$HERMES_HOME"
  else
    echo "$HERMES_HOME/profiles/$1"
  fi
}

# Resolve assets dir (directory containing this script)
resolve_assets() {
  local script_dir
  script_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
  # If running from repo, assets are alongside the script
  if [ -d "$script_dir/assets" ]; then
    ASSETS_DIR="$script_dir/assets"
  elif [ -d "$script_dir/../assets" ]; then
    ASSETS_DIR="$script_dir/../assets"
  else
    echo -e "${RED}Cannot find assets directory. Expected at $script_dir/assets or $script_dir/../assets${NC}"
    exit 1
  fi
}

# ============================================================================
# Preflight
# ============================================================================

# ============================================================================
# YAML merge helper (safe config edits)
# ============================================================================
# Merge a YAML block into a profile config.yaml. If any top-level key in the
# block already exists, merge via python+yaml instead of appending (appending
# a duplicate top-level key silently overrides -- or breaks -- existing
# config). Falls back to append when PyYAML is unavailable.
merge_config_block() {
  local cfg="$1" block="$2"

  if [ ! -f "$cfg" ]; then
    echo "$block" > "$cfg"
    return 0
  fi

  # Prefer a python with PyYAML: the hermes venv python has it guaranteed
  # (hermes itself depends on it) even when system python3 does not.
  local py=""
  local hermes_bin hermes_py
  if command -v hermes >/dev/null 2>&1; then
    hermes_bin="$(command -v hermes)"
    if [ -x "$hermes_bin" ]; then
      hermes_py="$(head -1 "$hermes_bin" 2>/dev/null | sed 's/^#!//')"
      case "$hermes_py" in
        *python*) [ -x "$hermes_py" ] && py="$hermes_py" ;;
      esac
    fi
  fi
  [ -z "$py" ] && py="$(command -v python3 || true)"
  if [ -z "$py" ]; then
    echo "⚠ no python found; config NOT modified: $cfg" >&2
    return 1
  fi

  local helper="$ASSETS_DIR/scripts/merge_config.py"
  if [ ! -f "$helper" ]; then
    echo "⚠ merge helper missing: $helper" >&2
    return 1
  fi

  # No-PyYAML fallback: append only when none of the block's top-level keys
  # already exist — otherwise appending would create duplicate YAML keys.
  if ! "$py" -c "import yaml" >/dev/null 2>&1; then
    local keys dup k
    keys="$(echo "$block" | sed -n 's/^\([a-zA-Z_][a-zA-Z0-9_]*\):.*/\1/p')"
    dup=0
    for k in $keys; do
      grep -qE "^${k}:" "$cfg" && dup=1
    done
    if [ "$dup" = 1 ]; then
      echo "⚠ PyYAML unavailable and config already has $keys — config NOT modified: $cfg" >&2
      return 1
    fi
    printf '%s\n' "$block" >> "$cfg"
    return 0
  fi

  "$py" "$helper" "$cfg" "$block"
}

# Also stop swallowing merge failures in Phase 7's hooks loop.

preflight() {
  echo -e "${CYAN}${BOLD}RUDR9 Installer — Preflight Checks${NC}"
  echo ""

  local errors=0

  # Hermes installed?
  if ! command -v hermes &>/dev/null; then
    echo -e "  ${RED}✗ Hermes Agent not found. Install it first:${NC}"
    echo -e "    curl -fsSL https://hermes-agent.nousresearch.com/install.sh | bash"
    errors=$((errors + 1))
  else
    echo -e "  ${GREEN}✓ Hermes Agent: $(hermes --version 2>/dev/null || echo 'installed')${NC}"
  fi

  # Git available?
  if ! command -v git &>/dev/null; then
    echo -e "  ${YELLOW}⚠ Git not found (VCM role needs it)${NC}"
    errors=$((errors + 1))
  else
    echo -e "  ${GREEN}✓ Git: $(git --version)${NC}"
  fi

  # Node available? (for MCP servers)
  if ! command -v node &>/dev/null; then
    echo -e "  ${YELLOW}⚠ Node.js not found (Context7 MCP needs it)${NC}"
    errors=$((errors + 1))
  else
    echo -e "  ${GREEN}✓ Node.js: $(node --version)${NC}"
  fi

  # npx available? (MCP servers run via npx)
  if ! command -v npx &>/dev/null; then
    echo -e "  ${YELLOW}⚠ npx not found (MCP servers need it)${NC}"
  else
    echo -e "  ${GREEN}✓ npx available${NC}"
  fi

  # GitHub auth? (optional but recommended for VCM)
  if command -v gh &>/dev/null && gh auth status &>/dev/null 2>&1; then
    echo -e "  ${GREEN}✓ GitHub CLI authenticated${NC}"
  else
    echo -e "  ${YELLOW}⚠ GitHub CLI not authenticated (VCM will need a PAT in .env)${NC}"
  fi

  echo ""

  if [ $errors -gt 0 ]; then
    echo -e "${RED}Preflight failed with $errors error(s). Fix above issues and re-run.${NC}"
    exit 1
  fi

  echo -e "${GREEN}Preflight passed.${NC}"
  echo ""
}

# ============================================================================
# Phase 0.5: Seed default profile (before cloning so clones inherit skills)
# ============================================================================

seed_default() {
  echo -e "${CYAN}${BOLD}Phase 0.5: Seeding default profile${NC}"

  if [ "$DRY_RUN" = true ]; then
    echo "  [dry-run] Would install ponytail to default (inherited by clones)"
    return
  fi

  # Install ponytail ONCE on default. Clones created in Phase 1 inherit
  # all skills from default. This avoids per-profile downloads + scans.
  local ponytail_url="https://raw.githubusercontent.com/DietrichGebert/ponytail/main/skills/ponytail/SKILL.md"
  local ponytail_dir="$HERMES_HOME/skills/ponytail"

  if [ -f "$ponytail_dir/SKILL.md" ]; then
    echo -e "  ${YELLOW}⊘ default: ponytail already installed${NC}"
  else
    hermes skills install "$ponytail_url" --yes 2>/dev/null && \
      echo -e "  ${GREEN}✓ default: ponytail installed (clones will inherit)${NC}" || \
      echo -e "  ${YELLOW}⚠ default: ponytail install failed${NC}"
  fi

  echo ""
}

# ============================================================================
# Phase 1: Profile Creation
# ============================================================================

create_profiles() {
  echo -e "${CYAN}${BOLD}Phase 1: Creating profiles${NC}"

  if [ "$DRY_RUN" = true ]; then
    echo "  [dry-run] Would create ${#PROFILES[@]} profiles"
    return
  fi

  for role in "${PROFILES[@]}"; do
    if hermes profile list 2>/dev/null | grep -qw "$role"; then
      echo -e "  ${YELLOW}⊘ $role already exists, skipping${NC}"
    else
      hermes profile create "$role" --clone --description "${DESCRIPTIONS[$role]}" 2>/dev/null || true
      echo -e "  ${GREEN}✓ Created profile: $role${NC}"
    fi
  done

  echo -e "  ${GREEN}✓ Default profile becomes CTO (modified in-place)${NC}"
  echo ""
}

# ============================================================================
# Phase 2: SOUL.md Installation
# ============================================================================

install_souls() {
  echo -e "${CYAN}${BOLD}Phase 2: Installing SOUL.md files${NC}"

  if [ "$DRY_RUN" = true ]; then
    echo "  [dry-run] Would write SOUL.md to 8 profiles"
    return
  fi

  for role in default "${PROFILES[@]}"; do
    local soul_src="$ASSETS_DIR/souls/SOUL-$role.md"
    local soul_dst="$(profile_path "$role")/SOUL.md"

    if [ ! -f "$soul_src" ]; then
      echo -e "  ${RED}✗ Missing SOUL template: $soul_src${NC}"
      continue
    fi

    # Back up existing SOUL.md before overwriting (non-destructive)
    if [ -f "$soul_dst" ] && [ ! -f "${soul_dst}.rudr9-backup" ]; then
      cp "$soul_dst" "${soul_dst}.rudr9-backup"
    fi

    cp "$soul_src" "$soul_dst"
    echo -e "  ${GREEN}✓ SOUL.md → $role${NC}"
  done

  echo ""
}

# ============================================================================
# Phase 3: Toolset Configuration
# ============================================================================

configure_toolsets() {
  echo -e "${CYAN}${BOLD}Phase 3: Configuring per-profile toolsets${NC}"

  if [ "$DRY_RUN" = true ]; then
    echo "  [dry-run] Would restrict toolsets per profile"
    return
  fi

  # Default (CTO): no file write, no terminal — router only
  hermes -p default tools disable file 2>/dev/null && echo -e "  ${GREEN}✓ default: file disabled${NC}" || true
  hermes -p default tools disable terminal 2>/dev/null && echo -e "  ${GREEN}✓ default: terminal disabled${NC}" || true

  # Read-only roles keep the `file` toolset ENABLED so they can actually
  # read the repo, specs, and diffs. The rudr9-guard plugin (Phase 7)
  # blocks write_file / patch / code_execution at the tool-call layer
  # instead — disabling the whole `file` toolset would also remove
  # read_file/search_files and leave these roles blind.
  for role in planner architect security reviewer; do
    hermes -p "$role" tools disable terminal 2>/dev/null && echo -e "  ${GREEN}✓ $role: terminal disabled${NC}" || true
    hermes -p "$role" tools disable code_execution 2>/dev/null || true
  done

  # Performance keeps code_execution for benchmarks, terminal removed.
  hermes -p performance tools disable terminal 2>/dev/null && echo -e "  ${GREEN}✓ performance: terminal disabled${NC}" || true

  # VCM: terminal enabled (git ops); file enabled read-only (guard blocks writes).
  echo -e "  ${GREEN}✓ vcm: git via terminal, read-only file${NC}"

  # Builder: terminal + file + code_execution enabled (no restrictions beyond defaults)
  echo -e "  ${GREEN}✓ builder: full implementation tools${NC}"

  echo ""
}

# ============================================================================
# Phase 4: Skill Installation
# ============================================================================

install_skills() {
  echo -e "${CYAN}${BOLD}Phase 4: Reconciling skills${NC}"

  if [ "$DRY_RUN" = true ]; then
    echo "  [dry-run] Would reconcile ponytail to any missing profiles"
    return
  fi

  # Ponytail was seeded on default in Phase 0.5. Clones created in Phase 1
  # inherited it. For re-runs where profiles already existed (pre-seed),
  # copy the skill dir directly — no download, no scan.
  local ponytail_src="$HERMES_HOME/skills/ponytail"

  if [ ! -d "$ponytail_src" ]; then
    echo -e "  ${YELLOW}⚠ ponytail not found on default — skipping reconcile${NC}"
    echo ""
    return
  fi

  for role in "${PROFILES[@]}"; do
    local dst="$(profile_path "$role")/skills/ponytail"
    if [ -d "$dst" ]; then
      echo -e "  ${YELLOW}⊘ $role: ponytail already present${NC}"
    else
      cp -r "$ponytail_src" "$dst" && \
        echo -e "  ${GREEN}✓ $role: ponytail copied (no scan)${NC}" || \
        echo -e "  ${YELLOW}⚠ $role: ponytail copy failed${NC}"
    fi
  done

  echo ""
}

# ============================================================================
# Phase 5: MCP Installation
# ============================================================================

install_mcps() {
  echo -e "${CYAN}${BOLD}Phase 5: Installing MCP servers${NC}"

  if [ "$DRY_RUN" = true ]; then
    echo "  [dry-run] Would write MCP configs directly to config.yaml"
    return
  fi

  # Write MCP configs directly to each profile's config.yaml.
  # Skips the connection probe that `hermes mcp add` runs (saves ~3 min).
  # MCPs connect on first session use instead.
  local context7_config='mcp_servers:
  context7:
    command: "npx"
    args: ["-y", "@upstash/context7-mcp"]
    enabled: false
    connect_timeout: 90'

  local github_config='mcp_servers:
  github:
    command: "npx"
    args: ["-y", "@modelcontextprotocol/server-github"]
    enabled: false
    connect_timeout: 90'

  # Context7 for architect + builder
  for role in architect builder; do
    local cfg="$(profile_path "$role")/config.yaml"
    if grep -qw "context7" "$cfg" 2>/dev/null; then
      echo -e "  ${YELLOW}⊘ $role: context7 already configured${NC}"
    else
      merge_config_block "$cfg" "$context7_config" && \
        echo -e "  ${GREEN}✓ $role: context7 MCP merged${NC}" || \
        echo -e "  ${YELLOW}⚠ $role: context7 MCP write failed${NC}"
    fi
  done

  # GitHub MCP for default, vcm, reviewer
  for role in default vcm reviewer; do
    local cfg="$(profile_path "$role")/config.yaml"
    if grep -qw "github" "$cfg" 2>/dev/null; then
      echo -e "  ${YELLOW}⊘ $role: github already configured${NC}"
    else
      merge_config_block "$cfg" "$github_config" && \
        echo -e "  ${GREEN}✓ $role: github MCP merged${NC}" || \
        echo -e "  ${YELLOW}⚠ $role: github MCP write failed${NC}"
    fi
  done

  echo -e "  ${CYAN}MCPs will connect on first session. Set GITHUB_PERSONAL_ACCESS_TOKEN in .env for GitHub MCP.${NC}"
  echo ""
}

# ============================================================================
# Phase 6: Kanban Board Setup
# ============================================================================

setup_kanban() {
  echo -e "${CYAN}${BOLD}Phase 6: Setting up Kanban board${NC}"

  if [ "$DRY_RUN" = true ]; then
    echo "  [dry-run] Would init Kanban + configure dispatcher"
    return
  fi

  # Initialize board
  hermes kanban init 2>/dev/null && echo -e "  ${GREEN}✓ Kanban board initialized${NC}" || \
    echo -e "  ${YELLOW}⚠ Kanban init failed (may already exist)${NC}"

  # Configure orchestrator settings
  hermes config set kanban.orchestrator_profile default 2>/dev/null
  hermes config set kanban.auto_decompose false 2>/dev/null
  hermes config set kanban.dispatch_in_gateway true 2>/dev/null
  hermes config set kanban.failure_limit 2 2>/dev/null
  hermes config set kanban.max_in_progress 3 2>/dev/null
  hermes config set kanban.max_in_progress_per_profile 1 2>/dev/null

  echo -e "  ${GREEN}✓ Kanban configured: CTO orchestrator, manual decompose, sequential default${NC}"
  echo ""
}

# ============================================================================
# Phase 7: Hooks + Plugin
# ============================================================================

install_hooks_and_plugin() {
  echo -e "${CYAN}${BOLD}Phase 7: Installing hooks + guard plugin${NC}"

  if [ "$DRY_RUN" = true ]; then
    echo "  [dry-run] Would install hooks + rudr9-guard plugin"
    return
  fi

  # --- Long-task alert hook (Hermes shell hooks, config-driven) ---
  # Hermes v0.17 has NO directory-based hook discovery and no `agent:step`
  # event. Shell hooks are declared per-profile in config.yaml under
  # `hooks:` and run the script with a JSON payload on stdin. We register
  # post_tool_call (count + alert) and on_session_end (cleanup).
  local hook_dir="$HERMES_HOME/hooks/rudr9-long-task"
  mkdir -p "$hook_dir"
  cp "$ASSETS_DIR/hooks/rudr9-long-task/handler.py" "$hook_dir/handler.py" && \
    echo -e "  ${GREEN}✓ long-task hook script installed${NC}" || \
    echo -e "  ${YELLOW}⚠ long-task hook script copy failed${NC}"

  local hook_cmd="python3 $hook_dir/handler.py"
  local hook_block="hooks:
  post_tool_call:
    - command: \"$hook_cmd\"
      timeout: 30
  on_session_end:
    - command: \"$hook_cmd\"
      timeout: 15
hooks_auto_accept: true"

  # --- Guard plugin: per-profile install + enable ---
  # Hermes only scans plugins from the ACTIVE profile's home
  # (get_hermes_home()/plugins). Installing the guard once in the default
  # home means worker sessions never load it — it must go into EVERY
  # profile's plugin dir, and be enabled in each profile's own state.
  for role in default "${PROFILES[@]}"; do
    local pdir="$(profile_path "$role")/plugins/rudr9-guard"
    if [ -d "$pdir" ]; then
      echo -e "  ${YELLOW}⊘ $role: guard already installed${NC}"
    else
      mkdir -p "$(dirname "$pdir")"
      cp -r "$ASSETS_DIR/plugins/rudr9-guard" "$pdir"
      echo -e "  ${GREEN}✓ $role: guard plugin installed${NC}"
    fi

    # hooks block goes into every profile's config too
    local cfg="$(profile_path "$role")/config.yaml"
    merge_config_block "$cfg" "$hook_block" || \
      echo -e "  ${YELLOW}⚠ $role: hooks merge failed${NC}"
  done

  # Enable per profile (enable state lives in the profile home)
  for role in default "${PROFILES[@]}"; do
    if [ "$role" = "default" ]; then
      hermes plugins enable rudr9-guard >/dev/null 2>&1 && \
        echo -e "  ${GREEN}✓ default: guard enabled${NC}" || \
        echo -e "  ${YELLOW}⚠ default: guard enable failed${NC}"
    else
      hermes -p "$role" plugins enable rudr9-guard >/dev/null 2>&1 && \
        echo -e "  ${GREEN}✓ $role: guard enabled${NC}" || \
        echo -e "  ${YELLOW}⚠ $role: guard enable failed${NC}"
    fi
  done

  echo -e "  ${CYAN}Long-task alerts need TELEGRAM_BOT_TOKEN + TELEGRAM_HOME_CHANNEL in .env (optional)${NC}"
  echo ""
}

# ============================================================================
# Phase 8: Post-Install Verification
# ============================================================================

verify_install() {
  echo -e "${CYAN}${BOLD}Phase 8: Verification${NC}"

  if [ "$DRY_RUN" = true ]; then
    echo "  [dry-run] Would verify all components"
    return
  fi

  local warnings=0

  # Check profiles
  for role in "${PROFILES[@]}"; do
    if hermes profile list 2>/dev/null | grep -qw "$role"; then
      echo -e "  ${GREEN}✓ profile: $role${NC}"
    else
      echo -e "  ${RED}✗ profile: $role missing${NC}"
      warnings=$((warnings + 1))
    fi
  done

  # Check SOUL.md files
  for role in default "${PROFILES[@]}"; do
    local soul="$(profile_path "$role")/SOUL.md"
    if [ -f "$soul" ]; then
      echo -e "  ${GREEN}✓ SOUL.md: $role${NC}"
    else
      echo -e "  ${RED}✗ SOUL.md: $role missing${NC}"
      warnings=$((warnings + 1))
    fi
  done

  # Check Kanban
  if hermes kanban stats &>/dev/null 2>&1; then
    echo -e "  ${GREEN}✓ Kanban board operational${NC}"
  else
    echo -e "  ${YELLOW}⚠ Kanban board not responding${NC}"
    warnings=$((warnings + 1))
  fi

  # Check guard plugin in every profile (per-profile install required)
  for role in default "${PROFILES[@]}"; do
    if [ -d "$(profile_path "$role")/plugins/rudr9-guard" ]; then
      echo -e "  ${GREEN}✓ guard plugin: $role${NC}"
    else
      echo -e "  ${RED}✗ guard plugin: $role missing${NC}"
      warnings=$((warnings + 1))
    fi
  done

  echo ""

  if [ $warnings -gt 0 ]; then
    echo -e "${YELLOW}Verification completed with $warnings warning(s).${NC}"
  else
    echo -e "${GREEN}All components verified.${NC}"
  fi
}

# ============================================================================
# Phase 9: Project Init (optional)
# ============================================================================

init_project() {
  if [ "$WITH_PROJECT" = false ]; then
    return
  fi

  echo -e "${CYAN}${BOLD}Phase 9: Project initialization${NC}"

  if [ "$DRY_RUN" = true ]; then
    echo "  [dry-run] Would create .rudr9/ + AGENTS.md in $(pwd)"
    return
  fi

  mkdir -p .rudr9/phases

  if [ ! -f ./AGENTS.md ]; then
    cp "$ASSETS_DIR/templates/AGENTS.md" ./AGENTS.md
    echo -e "  ${GREEN}✓ AGENTS.md created${NC}"
  else
    echo -e "  ${YELLOW}⊘ AGENTS.md already exists, not overwriting${NC}"
  fi

  if [ ! -f .rudr9/PROJECT.md ]; then
    cp "$ASSETS_DIR/templates/PROJECT.md" .rudr9/PROJECT.md
    echo -e "  ${GREEN}✓ .rudr9/PROJECT.md created${NC}"
  fi

  if [ ! -f .rudr9/STATE.md ]; then
    cp "$ASSETS_DIR/templates/STATE.md" .rudr9/STATE.md
    echo -e "  ${GREEN}✓ .rudr9/STATE.md created${NC}"
  fi

  echo ""
}

# ============================================================================
# Uninstall
# ============================================================================

uninstall() {
  echo -e "${RED}${BOLD}RUDR9 Uninstall${NC}"
  echo ""

  for role in "${PROFILES[@]}"; do
    if hermes profile list 2>/dev/null | grep -qw "$role"; then
      echo -e "  ${YELLOW}Removing profile: $role${NC}"
      hermes profile delete "$role" --yes 2>/dev/null || true
    fi
  done

  # Remove hooks
  rm -rf "$HERMES_HOME/hooks/rudr9-long-task" 2>/dev/null && \
    echo -e "  ${GREEN}✓ Removed long-task hook${NC}" || true

  # Remove plugin (from every profile — per-profile install)
  for role in default "${PROFILES[@]}"; do
    rm -rf "$(profile_path "$role")/plugins/rudr9-guard" 2>/dev/null || true
  done
  echo -e "  ${GREEN}✓ Removed rudr9-guard plugin (all profiles)${NC}"

  # Strip RUDR9-managed keys from profile configs
  for role in default "${PROFILES[@]}"; do
    local cfg="$(profile_path "$role")/config.yaml"
    if [ -f "$cfg" ]; then
      python3 - "$cfg" <<'INNER_EOF'
import sys
try:
    import yaml
except ImportError:
    sys.exit(0)
cfg = sys.argv[1]
with open(cfg) as f:
    data = yaml.safe_load(f) or {}
data.pop("hooks", None)
data.pop("hooks_auto_accept", None)
servers = data.get("mcp_servers")
if isinstance(servers, dict):
    servers.pop("context7", None)
    servers.pop("github", None)
    if not servers:
        del data["mcp_servers"]
with open(cfg, "w") as f:
    yaml.safe_dump(data, f, sort_keys=False, default_flow_style=False)
INNER_EOF
    fi
  done

  # Remove long-task hook script + alert counters
  rm -rf "$HERMES_HOME/hooks/rudr9-long-task" 2>/dev/null || true
  rm -rf "${RUDR9_HOOK_STATE:-$HOME/.cache/rudr9-hooks}" 2>/dev/null || true
  echo -e "  ${YELLOW}Restoring default profile...${NC}"
  hermes -p default tools enable file 2>/dev/null && echo -e "  ${GREEN}✓ default: file re-enabled${NC}" || true
  hermes -p default tools enable terminal 2>/dev/null && echo -e "  ${GREEN}✓ default: terminal re-enabled${NC}" || true

  # Restore original SOUL.md if backup exists
  if [ -f "$HERMES_HOME/SOUL.md.rudr9-backup" ]; then
    mv "$HERMES_HOME/SOUL.md.rudr9-backup" "$HERMES_HOME/SOUL.md" 2>/dev/null && \
      echo -e "  ${GREEN}✓ Default SOUL.md restored from backup${NC}" || true
  elif [ -f "$HERMES_HOME/SOUL.md" ]; then
    mv "$HERMES_HOME/SOUL.md" "$HERMES_HOME/SOUL.md.rudr9-backup" 2>/dev/null && \
      echo -e "  ${YELLOW}⚠ No original backup found — current SOUL.md backed up${NC}" || true
  fi

  # Reset kanban config
  hermes config set kanban.auto_decompose true 2>/dev/null || true
  hermes config set kanban.orchestrator_profile "" 2>/dev/null || true

  echo ""
  echo -e "${GREEN}RUDR9 uninstalled. Kanban board data preserved (run 'hermes kanban gc' to clean).${NC}"
}

# ============================================================================
# Parse Args + Main
# ============================================================================

parse_args() {
  while [[ $# -gt 0 ]]; do
    case $1 in
      --dry-run)    DRY_RUN=true; shift ;;
      --with-project) WITH_PROJECT=true; shift ;;
      --uninstall)  UNINSTALL=true; shift ;;
      --help|-h)
        echo "RUDR9 Installer — transforms Hermes Agent into a 9-role AI engineering org"
        echo ""
        echo "Usage: ./install.sh [options]"
        echo ""
        echo "Options:"
        echo "  --dry-run       Show what would happen, change nothing"
        echo "  --with-project  Also init .rudr9/ + AGENTS.md in current directory"
        echo "  --uninstall     Remove all RUDR9 profiles, hooks, plugins"
        echo "  --help          Show this help"
        exit 0
        ;;
      *) echo "Unknown option: $1"; exit 1 ;;
    esac
  done
}

main() {
  parse_args "$@"
  resolve_assets

  if [ "$UNINSTALL" = true ]; then
    uninstall
    exit 0
  fi

  preflight
  seed_default
  create_profiles
  install_souls
  configure_toolsets
  install_skills
  install_mcps
  setup_kanban
  install_hooks_and_plugin
  verify_install
  init_project

  echo ""
  echo -e "${GREEN}${BOLD}🚀 RUDR9 is ready.${NC}"
  echo ""
  echo "  Your AI engineering organization is operational."
  echo "  7 specialist profiles + Default (CTO) are configured."
  echo ""
  echo "  Next steps:"
  echo "    1. Start the gateway:  hermes gateway start"
  echo "    2. Submit a feature request to the Default (CTO) profile"
  echo "    3. Monitor the board: hermes kanban list"
  echo ""
  echo "  CTO will analyze scope, create tasks, and the team will execute."
}

main "$@"