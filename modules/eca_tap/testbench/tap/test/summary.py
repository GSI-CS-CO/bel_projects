#!/usr/bin/env python3
"""Summarise cocotb JUnit results of several variants. Exit 1 if any test failed or a file is missing.
cocotb reports an expect_fail test that did fail as passed, and one that unexpectedly passed as failed,
so "ok" here means "behaved as expected"."""
import sys
import xml.etree.ElementTree as ET

rc = 0
for path in sys.argv[1:]:
    try:
        root = ET.parse(path).getroot()
    except (OSError, ET.ParseError) as e:
        print(f"{path}: MISSING ({e})")
        rc = 1
        continue
    cases = root.findall(".//testcase")
    failed = [c.get("name") for c in cases if c.find("failure") is not None or c.find("error") is not None]
    print(f"{path}: {len(cases)} tests, {len(cases) - len(failed)} ok, {len(failed)} failed"
          + (f": {', '.join(failed)}" if failed else ""))
    if failed or not cases:
        rc = 1
print("ALL GREEN" if rc == 0 else "NOT GREEN")
sys.exit(rc)
