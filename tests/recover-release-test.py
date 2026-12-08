#!/usr/bin/env python3
# platform: host-agnostic
import copy
import hashlib
import importlib.util
import io
from pathlib import Path
import tempfile
import unittest
import zipfile
import sys
sys.dont_write_bytecode = True

spec = importlib.util.spec_from_file_location('recovery', Path(__file__).resolve().parents[1] / 'build/recover-release.py')
r = importlib.util.module_from_spec(spec)
spec.loader.exec_module(r)

class RecoveryTest(unittest.TestCase):
    def setUp(self):
        self.run = dict(id=r.RUN, head_sha=r.SHA, head_branch='main', event='workflow_dispatch',
                        path='.github/workflows/release.yml', status='completed', run_attempt=1)
        self.jobs = [dict(name=n, conclusion='success') for n in r.PROOFS]
        self.artifacts = [dict(name=n, id=a[0], digest=a[1], expired=False) for n,a in r.ARTIFACTS.items()]

    def validate(self, **kw):
        return r.validate(kw.get('version', r.VERSION), self.run, self.jobs, self.artifacts,
                          kw.get('changed', ['release-notes/' + r.VERSION + '/changes/longboat-sdk']))

    def test_repair_pr_uses_the_same_proven_artifacts_without_publishing(self):
        workflow = (Path(__file__).resolve().parents[1] / '.github/workflows/release.yml').read_text()
        recovery = next(line for line in workflow.splitlines() if 'RECOVER_RELEASE_24:' in line)
        self.assertIn("github.event_name == 'pull_request'", recovery)
        self.assertIn("github.head_ref == 'fix/recover-release-24'", recovery)
        self.assertIn('github.event.pull_request.head.repo.full_name == github.repository', recovery)
        self.assertIn('if [ "$GITHUB_REF" = refs/heads/main ]; then rel=yes; else rel=no; fi', workflow)
        self.assertIn("github.ref == 'refs/heads/main'", workflow.split("  modern-smoke:", 1)[1].split("    runs-on:", 1)[0])

    def test_accepts_proven_binaries_with_notes_repair(self):
        self.validate()

    def test_rejects_relabel_and_build_input_changes(self):
        for kw in [dict(version='1.99.1-mavericks.25'), dict(changed=['build/lib-rust.sh']),
                   dict(changed=['components/recaulk/version']), dict(changed=['tests/linux-smoke.sh']),
                   dict(changed=['.github/actions/build-setup/action.yml'])]:
            with self.subTest(kw=kw), self.assertRaises(ValueError): self.validate(**kw)

    def test_rejects_untrusted_run_identity(self):
        for key,value in [('id',1),('head_sha','f'*40),('head_branch','fork'),('event','pull_request'),
                          ('path','.github/workflows/other.yml'),('status','in_progress'),('run_attempt',2)]:
            original = self.run.copy()
            self.run[key] = value
            with self.subTest(key=key), self.assertRaises(ValueError): self.validate()
            self.run = original

    def test_requires_each_successful_proof(self):
        for i in range(len(self.jobs)):
            original = copy.deepcopy(self.jobs)
            self.jobs[i]['conclusion'] = 'failure'
            with self.subTest(job=i), self.assertRaises(ValueError): self.validate()
            self.jobs = original
        self.jobs.pop()
        with self.assertRaises(ValueError): self.validate()

    def test_requires_exact_unexpired_artifacts(self):
        for key,value in [('id',1),('digest','sha256:bad'),('expired',True)]:
            original = copy.deepcopy(self.artifacts)
            self.artifacts[0][key] = value
            with self.subTest(key=key), self.assertRaises(ValueError): self.validate()
            self.artifacts = original
        self.artifacts.pop()
        with self.assertRaises(ValueError): self.validate()

    def test_checks_bytes_and_rejects_archive_traversal(self):
        for name in ['rust-' + r.VERSION + '.pkg', '../escape', '/escape']:
            data = io.BytesIO()
            with zipfile.ZipFile(data, 'w') as z: z.writestr(name, b'proven')
            data = data.getvalue()
            digest = 'sha256:' + hashlib.sha256(data).hexdigest()
            with tempfile.TemporaryDirectory() as d:
                with self.assertRaises(ValueError): r.extract(data, 'sha256:bad', Path(d))
                if name.startswith(('/', '..')):
                    with self.assertRaises(ValueError): r.extract(data, digest, Path(d))
                else:
                    r.extract(data, digest, Path(d))
                    self.assertEqual((Path(d)/name).read_bytes(), b'proven')

if __name__ == '__main__': unittest.main()
