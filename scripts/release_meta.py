#!/usr/bin/env python3
"""Release helper for scripts/release.sh and .github/workflows/release-android.yml (Section 12.2).

  release_meta.py current <flavor>                       -> "versionName versionCode channel"
  release_meta.py bump <flavor> <major|minor|patch> <beta 0|1> <mandatory 0|1> <minSupported|keep>
  release_meta.py check-notes <notes.md>                 -> exit 1 if no real item is written
  release_meta.py body <flavor> <notes.md> <certSha256> <apk>...
        -> the GitHub Release body: the notes + <!-- iccms-release {...} --> (one asset per APK;
           the ABI is read from the file name iccms-<flavor>-<ver>-<code>-<abi>.apk)

Only the standard library. versions.json keeps, per flavor, the release being prepared/published.
"""
import hashlib
import json
import os
import re
import sys

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
VERSIONS = os.path.join(ROOT, 'release', 'versions.json')
APPLICATION_IDS = {'driver': 'in.iccms.driver', 'operator': 'in.iccms.operator', 'manager': 'in.iccms.manager'}
ABIS = ('arm64-v8a', 'armeabi-v7a', 'universal')
PLACEHOLDER = re.compile(r'^\s*[-*]\s*(…|\.\.\.)?\s*$')
ITEM = re.compile(r'^\s*[-*]\s+\S')


def die(msg):
    print(msg, file=sys.stderr)
    sys.exit(1)


def load():
    with open(VERSIONS, encoding='utf-8') as f:
        return json.load(f)


def save(v):
    lines = ['{']
    keys = list(v)
    for i, k in enumerate(keys):
        sep = ',' if i < len(keys) - 1 else ''
        lines.append(f'  {json.dumps(k)}: {" " * (8 - len(k))}{json.dumps(v[k], separators=(", ", ": "))}{sep}')
    lines.append('}')
    with open(VERSIONS, 'w', encoding='utf-8', newline='\n') as f:
        f.write('\n'.join(lines) + '\n')


def entry(v, flavor):
    if flavor not in APPLICATION_IDS:
        die(f'unknown flavor {flavor}')
    e = v[flavor]
    e.setdefault('channel', 'stable')
    e.setdefault('mandatory', False)
    return e


def bump(flavor, part, beta, mandatory, min_supported):
    v = load()
    e = entry(v, flavor)
    major, minor, patch = (int(x) for x in e['versionName'].split('.'))
    if part == 'major':
        major, minor, patch = major + 1, 0, 0
    elif part == 'minor':
        minor, patch = minor + 1, 0
    elif part == 'patch':
        patch += 1
    else:
        die('bump must be major, minor or patch')
    e['versionName'] = f'{major}.{minor}.{patch}'
    e['versionCode'] = int(e['versionCode']) + 1
    e['channel'] = 'beta' if beta == '1' else 'stable'
    e['mandatory'] = mandatory == '1'
    if min_supported != 'keep':
        m = int(min_supported)
        if not 1 <= m <= e['versionCode']:
            die(f'--min-supported must be between 1 and the new versionCode {e["versionCode"]}')
        e['minSupportedVersionCode'] = m
    save(v)
    print(e['versionName'], e['versionCode'], e['channel'])


def check_notes(path):
    with open(path, encoding='utf-8') as f:
        lines = f.read().splitlines()
    real = [l for l in lines if ITEM.match(l) and not PLACEHOLDER.match(l)]
    if not real:
        die(f'{path} has only placeholders - write at least one item')


def sha256_and_size(path):
    h = hashlib.sha256()
    n = 0
    with open(path, 'rb') as f:
        for chunk in iter(lambda: f.read(1 << 20), b''):
            h.update(chunk)
            n += len(chunk)
    return h.hexdigest(), n


def body(flavor, notes_path, cert, apks):
    e = entry(load(), flavor)
    cert = cert.replace(':', '').strip().lower()
    if not re.fullmatch(r'[0-9a-f]{64}', cert):
        die('signing certificate SHA-256 must be 64 hex characters')
    prefix = f'iccms-{flavor}-{e["versionName"]}-{e["versionCode"]}'
    assets = []
    for apk in apks:
        name = os.path.basename(apk)
        m = re.fullmatch(re.escape(prefix) + r'-([\w-]+)\.apk', name)
        if not m or m.group(1) not in ABIS:
            die(f'{name}: expected {prefix}-<{"|".join(ABIS)}>.apk')
        sha, size = sha256_and_size(apk)
        assets.append({'abi': m.group(1), 'name': name, 'sha256': sha, 'sizeBytes': size})
    if not assets:
        die('no APKs given')
    meta = {
        'flavor': flavor,
        'versionName': e['versionName'],
        'versionCode': e['versionCode'],
        'minSupportedVersionCode': e['minSupportedVersionCode'],
        'mandatory': bool(e['mandatory']),
        'channel': e['channel'],
        'signingCertSha256': cert,
        'applicationId': APPLICATION_IDS[flavor],
        'assets': assets,
    }
    with open(notes_path, encoding='utf-8') as f:
        notes = f.read().rstrip()
    print(f'{notes}\n\n<!-- iccms-release {json.dumps(meta, separators=(",", ":"))} -->')


def main(a):
    if len(a) >= 2 and a[0] == 'current':
        e = entry(load(), a[1])
        print(e['versionName'], e['versionCode'], e['channel'])
    elif len(a) == 6 and a[0] == 'bump':
        bump(*a[1:])
    elif len(a) == 2 and a[0] == 'check-notes':
        check_notes(a[1])
    elif len(a) >= 5 and a[0] == 'body':
        body(a[1], a[2], a[3], a[4:])
    else:
        print(__doc__, file=sys.stderr)
        sys.exit(2)


if __name__ == '__main__':
    main(sys.argv[1:])
