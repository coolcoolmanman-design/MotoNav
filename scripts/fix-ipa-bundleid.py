#!/usr/bin/env python3
"""Normalize unsigned IPA bundle ids for iLoader-style signers (CI safety net).

Signers such as iLoader/isideload rewrite the main app id to
"<CFBundleIdentifier>.<TeamID>".  If the IPA already ships a TeamID suffix,
the installed app gets a doubled id and shows up as a *second* app next to
the existing install (data isolated).

This script strips a single trailing Apple-TeamID-looking segment
(10 chars, [A-Z0-9]) from the main id and re-bases every other bundle under
Payload/ on the bare id, then verifies:

  main app CFBundleIdentifier      == com.example.motonav
  every other bundle id            == com.example.motonav.<suffix>
  CFBundleURLName                  == com.example.motonav

Run it in CI right after packaging.  It fails the build when an id cannot be
normalized safely, so a bad source tree can never publish a broken IPA again.

Usage: python3 scripts/fix-ipa-bundleid.py <ipa> [<ipa> ...]
"""
import os
import plistlib
import re
import sys
import zipfile

BASE = 'com.example.motonav'
TEAM_SEG = re.compile(r'^[A-Z0-9]{10}$')


def fail(msg):
    print('::error::' + msg)
    sys.exit(1)


def strip_team_segment(bid):
    """Drop the first 10-char uppercase-alnum segment after the first dot."""
    parts = bid.split('.')
    for i in range(1, len(parts)):
        if TEAM_SEG.match(parts[i]):
            return '.'.join(parts[:i] + parts[i + 1:]), parts[i]
    return bid, None


def process(path):
    zin = zipfile.ZipFile(path, 'r')
    names = zin.namelist()
    plists = [n for n in names
              if n.startswith('Payload/') and n.endswith('/Info.plist')]
    if not plists:
        fail(f'{path}: no Info.plist under Payload/')

    mains = [n for n in plists
             if n.count('/') == 2 and n.endswith('.app/Info.plist')]
    if len(mains) != 1:
        fail(f'{path}: expected exactly one main app Info.plist, got {mains}')
    main_path = mains[0]

    main_p = plistlib.loads(zin.read(main_path))
    main_bid = main_p.get('CFBundleIdentifier', '')
    if not main_bid:
        fail(f'{path}: main CFBundleIdentifier missing')
    old_main = main_bid

    new_main, dropped = strip_team_segment(main_bid)
    if new_main != BASE:
        fail(f'{path}: main bundle id {main_bid!r} cannot be normalized to '
             f'{BASE!r} (dropped segment {dropped!r}); refusing to guess')

    updates = {}
    report = []
    for n in plists:
        is_main = (n == main_path)
        is_appex = '.appex/' in n
        if not is_main and not is_appex:
            # resource / framework bundles: the signer never rewrites them,
            # and their ids belong to third parties -- leave them untouched
            continue
        p = plistlib.loads(zin.read(n))
        bid = p.get('CFBundleIdentifier')
        if not bid:
            continue
        if is_main:
            new_id = new_main
        else:
            if not (bid == BASE or bid.startswith(BASE + '.')):
                fail(f'{path}: extension id {bid!r} ({n}) does not start with '
                     f'{BASE!r}; refusing to guess')
            new_id, seg = strip_team_segment(bid)
            if not new_id.startswith(BASE):
                fail(f'{path}: normalized id {new_id!r} lost the {BASE!r} prefix')
        if new_id != bid:
            p['CFBundleIdentifier'] = new_id
            report.append(f'  {n}: {bid} -> {new_id}')
        for ut in p.get('CFBundleURLTypes', []):
            un = ut.get('CFBundleURLName')
            if un and un in (old_main, BASE):
                if un != BASE:
                    ut['CFBundleURLName'] = BASE
                    report.append(f'  {n}: CFBundleURLName {un} -> {BASE}')
        updates[n] = plistlib.dumps(p, fmt=plistlib.FMT_BINARY)

    # final assertions
    chk = plistlib.loads(updates[main_path])
    if chk['CFBundleIdentifier'] != BASE:
        fail(f'{path}: post-check failed, main id = {chk["CFBundleIdentifier"]!r}')

    tmp = path + '.tmp'
    zout = zipfile.ZipFile(tmp, 'w', zipfile.ZIP_DEFLATED)
    for item in zin.infolist():
        n = item.filename
        data = updates.get(n) if n in updates else zin.read(n)
        zi = zipfile.ZipInfo(n, date_time=item.date_time)
        zi.compress_type = item.compress_type
        zi.external_attr = item.external_attr
        zi.internal_attr = item.internal_attr
        zi.create_system = item.create_system
        zout.writestr(zi, data)
    zout.close()
    zin.close()
    os.replace(tmp, path)

    if report:
        print(f'{os.path.basename(path)}: normalized {len(report)} id(s)')
        for r in report:
            print(r)
    else:
        print(f'{os.path.basename(path)}: already clean, no changes')


def main():
    args = sys.argv[1:]
    if not args:
        fail('usage: fix-ipa-bundleid.py <ipa> [<ipa> ...]')
    for path in args:
        if not os.path.exists(path):
            fail(f'{path}: not found')
        process(path)
    print('IPA bundle id check OK')


if __name__ == '__main__':
    main()
