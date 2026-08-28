"""RUDR9 config merge helper — invoked by install.sh (no stdin, no heredoc).

Usage: python3 merge_config.py <config.yaml> <yaml-block-string>

Merges each top-level key of the block into the config file: dict-in-dict
merges recursively (shallow), scalars replace. Preserves key order; rewrites
the file with safe_dump (comments are dropped for the merged config only).
"""

import sys

try:
    import yaml
except ImportError:
    sys.stderr.write("PyYAML unavailable: %s\n" % sys.argv[1])
    sys.exit(3)

cfg_path = sys.argv[1]
block = sys.argv[2]

with open(cfg_path) as f:
    data = yaml.safe_load(f) or {}
incoming = yaml.safe_load(block) or {}
if not isinstance(incoming, dict):
    sys.stderr.write("block is not a mapping\n")
    sys.exit(4)
for key, val in incoming.items():
    existing = data.get(key)
    data[key] = {**existing, **val} if isinstance(existing, dict) and isinstance(val, dict) else val

with open(cfg_path, "w") as f:
    yaml.safe_dump(data, f, sort_keys=False, default_flow_style=False)