#!/usr/bin/env python3
"""Resolve one official release for kernel source, manager and embedded ksud."""
import json, os, re, urllib.request
ref = os.environ.get('FINASU_REF', 'latest').strip() or 'latest'
if ref != 'latest' and not re.fullmatch(r'v[0-9]+\.[0-9]+\.[0-9]+', ref):
    raise SystemExit('FinaSU ref must be latest or an official version tag when embedding ksud')
endpoint = 'latest' if ref == 'latest' else 'tags/' + ref
headers = {'Accept': 'application/vnd.github+json', 'User-Agent': 'cvby-finasu-ci'}
if os.environ.get('GH_TOKEN'):
    headers['Authorization'] = 'Bearer ' + os.environ['GH_TOKEN']
with urllib.request.urlopen(urllib.request.Request('https://api.github.com/repos/LyraVoid/FinaSU/releases/' + endpoint, headers=headers), timeout=45) as response:
    release = json.load(response)
if release['draft'] or release['prerelease']:
    raise SystemExit('A stable official FinaSU release is required')
tag = release['tag_name']
assets = [a for a in release['assets'] if re.fullmatch(r'FinaSU_' + re.escape(tag) + r'_\d+-release\.apk', a['name'])]
if len(assets) != 1:
    raise SystemExit('Expected exactly one matching release manager APK')
a = assets[0]
digest = a.get('digest') or ''
if not re.fullmatch(r'sha256:[0-9a-f]{64}', digest):
    raise SystemExit('Release APK has no SHA256 digest')
values = {'FINASU_TAG': tag, 'FINASU_APK_URL': a['browser_download_url'], 'FINASU_APK_SHA256': digest.split(':')[1]}
with open(os.environ['GITHUB_ENV'], 'a') as out:
    for key, value in values.items():
        out.write(key + '=' + value + '\n')
print('Resolved kernel + manager + ksud:', tag, a['name'])
