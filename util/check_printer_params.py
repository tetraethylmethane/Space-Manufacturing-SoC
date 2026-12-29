#!/usr/bin/env python3
"""Checks that the firmware and the printer model use the printer's design
values from data/printer_params.json.

Each parameter may list checks: a file, a regular expression whose first
group is the value in that file, and an optional scale (value in the file =
value in the JSON x scale). A mismatch fails the check, except for a
parameter whose status is "open" (not agreed yet), which is reported only.

Usage: python3 util/check_printer_params.py [--list]
  --list  print every parameter as a table (id, value, unit, status, source)
"""
import json
import re
import sys
from pathlib import Path

REPO = Path(__file__).resolve().parent.parent
PARAMS = REPO / 'data' / 'printer_params.json'


def load():
    with open(PARAMS, encoding='utf-8') as f:
        return json.load(f)['params']


def check(params):
    failures = 0
    texts = {}
    for p in params:
        for chk in p.get('checks', []):
            path, pattern = chk[0], chk[1]
            scale = chk[2] if len(chk) > 2 else 1
            if path not in texts:
                texts[path] = (REPO / path).read_text(encoding='utf-8')
            found = re.findall(pattern, texts[path])
            want = p['value'] * scale
            if len(found) != 1:
                print(f"FAIL {p['id']}: '{pattern}' found {len(found)} times in {path}")
                failures += 1
                continue
            got = float(found[0])
            if abs(got - want) > 1e-9 * max(1.0, abs(want)):
                tag = 'OPEN' if p['status'] == 'open' else 'FAIL'
                print(f"{tag} {p['id']}: {path} has {found[0]}, the parameter file {want:g}"
                      f"{' (' + p['note'] + ')' if p.get('note') and tag == 'OPEN' else ''}")
                if tag == 'FAIL':
                    failures += 1
    return failures


def main():
    params = load()
    ids = [p['id'] for p in params]
    dupes = {i for i in ids if ids.count(i) > 1}
    if dupes:
        sys.exit(f"duplicate ids: {', '.join(sorted(dupes))}")
    if '--list' in sys.argv[1:]:
        print('| Id | Value | Unit | Status | Source |')
        print('|---|---|---|---|---|')
        for p in params:
            print(f"| `{p['id']}` | {p['value']} | {p['unit']} | {p['status']} | {p['source']} |")
        return
    n = sum(len(p.get('checks', [])) for p in params)
    failures = check(params)
    if failures:
        sys.exit(f'{failures} of {n} checks failed')
    print(f'PASS printer parameters: {n} checks in {len(params)} parameters')


if __name__ == '__main__':
    main()
