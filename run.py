#!/usr/bin/env python3
"""Convenience root launcher - forwards to local-run/run.py"""
import sys
from pathlib import Path

local_run = Path(__file__).resolve().parent / "local-run" / "run.py"
if local_run.exists():
    import runpy
    sys.argv[0] = str(local_run)
    runpy.run_path(str(local_run), run_name="__main__")
