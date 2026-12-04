#!/usr/bin/env python3
"""Reject missing or failing Gowin STA reports before exporting a bitstream."""
from html.parser import HTMLParser
from pathlib import Path
import sys

class ReportText(HTMLParser):
    def __init__(self):
        super().__init__()
        self.values = []
    def handle_data(self, data):
        if data.strip():
            self.values.append(data.strip())

if len(sys.argv) != 2:
    raise SystemExit("usage: check_timing.py <Gowin timing content HTML>")
report = Path(sys.argv[1])
parser = ReportText()
parser.feed(report.read_text())
for label in ("Numbers of Setup Violated Endpoints", "Numbers of Hold Violated Endpoints"):
    try:
        count = int(parser.values[parser.values.index(label) + 1])
    except (ValueError, IndexError) as error:
        raise SystemExit(f"Incomplete timing report: {label}") from error
    if count:
        raise SystemExit(f"Timing failed: {label} = {count}")
print("Timing passed: zero setup and hold violations")
