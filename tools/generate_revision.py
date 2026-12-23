"""Write the revision of the sources being packaged."""
import os
from pathlib import Path
import subprocess

root = Path(__file__).resolve().parents[1]
revision = os.environ.get("GITHUB_SHA", "")[:7]
if not revision:
    try:
        result = subprocess.run(["git", "rev-parse", "--short=7", "HEAD"], cwd=root, capture_output=True, text=True)
        revision = result.stdout.strip() if result.returncode == 0 else ""
    except OSError:
        revision = ""
(root / "Resources" / "BuildRevision.txt").write_text(revision + "\n", encoding="utf-8")
