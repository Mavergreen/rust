#!/usr/bin/env python3
# platform: host-agnostic
# One-release recovery, authorized by the maintainer to avoid rebuilding proven .24 binaries.
# Retire after .24; normal releases build. Never relabel these artifacts or reuse changed inputs.
import hashlib
import io
import json
from pathlib import Path
import subprocess
import sys
import zipfile

REPO = 'Mavergreen/rust'
RUN = 46585114249
SHA = '84eb81ec1c410a7414cdac7a9ef5ed5096595011'
VERSION = '1.99.1-mavericks.24'
PROOFS = ('build-native', 'build-cross', 'build-linux', 'vm-test', 'collect', 'scan / scan')
ARTIFACTS = {
    'dist-native': (15462335913, 'sha256:12dd4bcb21792393f474a75ab794cc6404a8a79a520ccaed384e9a7d3af13938'),
    'dist-cross': (15457748731, 'sha256:b4d26c086260cd2b7c7b195e9e900d12138493c58381c3b6c5c041a9b006a839'),
    'dist-linux': (15457664831, 'sha256:5a1b95881a0e05a355e7890cefa90b3b0e6536c4c5d8944266fede0fcce58ebc'),
    'vm-probe': (15459215120, 'sha256:e2d8f59268123f67eb510a522a84dd4337abb98110f9d93caa9d91be367a3e4d'),
}
RECOVERY_PATHS = {'.github/workflows/release.yml', 'build/recover-release.py',
                  'tests/recover-release-test.py', 'tests/recover-release-test.sh'}


def validate(version, run, jobs, artifacts, changed):
    if version != VERSION:
        raise ValueError('recovery cannot relabel .24 artifacts')
    expected = dict(id=RUN, head_sha=SHA, head_branch='main', event='workflow_dispatch',
                    path='.github/workflows/release.yml', status='completed', run_attempt=1)
    if any(run.get(k) != v for k,v in expected.items()):
        raise ValueError('source run identity/attempt changed')
    for name in PROOFS:
        matches = [j for j in jobs if j['name'] == name]
        if len(matches) != 1 or matches[0]['conclusion'] != 'success':
            raise ValueError('source proof is not successful: ' + name)
    for name,(artifact_id,digest) in ARTIFACTS.items():
        matches = [a for a in artifacts if a['name'] == name]
        if len(matches) != 1:
            raise ValueError('missing or duplicate artifact: ' + name)
        a = matches[0]
        if a.get('expired') is not False or a.get('id') != artifact_id or a.get('digest') != digest:
            raise ValueError('artifact identity/digest/expiry changed: ' + name)
    for path in changed:
        if path not in RECOVERY_PATHS and not path.startswith('release-notes/' + VERSION + '/'):
            raise ValueError('build or runtime proof input changed: ' + path)


def extract(data, digest, dest):
    if 'sha256:' + hashlib.sha256(data).hexdigest() != digest:
        raise ValueError('downloaded artifact ZIP digest mismatch')
    with zipfile.ZipFile(io.BytesIO(data)) as z:
        for member in z.infolist():
            p = Path(member.filename)
            if p.is_absolute() or '..' in p.parts or (member.external_attr >> 16) & 0o170000 == 0o120000:
                raise ValueError('unsafe artifact member: ' + member.filename)
        dest.mkdir(parents=True, exist_ok=True)
        z.extractall(dest)


def api(path):
    return json.loads(subprocess.check_output(['gh', 'api', 'repos/' + REPO + '/' + path]))


def preflight(version):
    run = api('actions/runs/' + str(RUN))
    jobs = api('actions/runs/' + str(RUN) + '/jobs?per_page=100')
    artifacts = api('actions/runs/' + str(RUN) + '/artifacts?per_page=100')
    if jobs['total_count'] != len(jobs['jobs']) or artifacts['total_count'] != len(artifacts['artifacts']):
        raise ValueError('incomplete provenance response')
    subprocess.run(['git', 'merge-base', '--is-ancestor', SHA, 'HEAD'], check=True)
    changed = subprocess.check_output(['git', 'diff', '--no-renames', '--name-only', SHA, 'HEAD']).decode().splitlines()
    validate(version, run, jobs['jobs'], artifacts['artifacts'], changed)
    print('Verified .24 source run, successful build/runtime proofs and immutable artifacts', flush=True)


def main():
    if len(sys.argv) not in (3, 5) or sys.argv[1] not in ('check', 'download'):
        raise ValueError('usage: recover-release.py check VERSION | download VERSION ARTIFACT DEST')
    preflight(sys.argv[2])
    if sys.argv[1] == 'download':
        if len(sys.argv) != 5 or sys.argv[3] not in ARTIFACTS:
            raise ValueError('unknown recovery artifact')
        artifact_id,digest = ARTIFACTS[sys.argv[3]]
        data = subprocess.check_output(['gh', 'api', 'repos/' + REPO + '/actions/artifacts/' + str(artifact_id) + '/zip'])
        extract(data, digest, Path(sys.argv[4]))
        print('Verified and extracted ' + sys.argv[3])

if __name__ == '__main__':
    try:
        main()
    except (ValueError, subprocess.CalledProcessError) as e:
        sys.exit('recover-release: ' + str(e))
