#!/usr/bin/env python3
"""Convenience root launcher - forwards to local-run/run.py pointing to deploy/backend"""
import sys
from pathlib import Path

PROJECT_ROOT = Path(__file__).resolve().parent
local_run = PROJECT_ROOT / "local-run" / "run.py"
deploy_backend = PROJECT_ROOT / "deploy" / "backend"

if str(deploy_backend) not in sys.path:
    sys.path.insert(0, str(deploy_backend))

if local_run.exists():
    import runpy
    sys.argv[0] = str(local_run)
    runpy.run_path(str(local_run), run_name="__main__")
