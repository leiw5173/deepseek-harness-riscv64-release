"""Exercise the Debian upgrade lifecycle without touching the host user manager."""

import hashlib
import os
import runpy
import stat
import tempfile
import unittest
from pathlib import Path
from unittest.mock import Mock, patch

DEBIAN = Path(__file__).resolve().parents[1] / 'debian'


class Upgrade(unittest.TestCase):
    def setUp(self):
        work = tempfile.TemporaryDirectory()
        self.addCleanup(work.cleanup)
        self.home = Path(work.name)

    def test_repair_inherited_runtime_permissions(self):
        mod = runpy.run_path(str(DEBIAN / 'dsh-maintainer'))
        runtime = self.home / 'runtime'
        node = runtime / 'node'
        override = runtime / 'override'
        local = runtime / 'private'
        outside = self.home / 'external'
        for path in (runtime, node, override, local, outside):
            path.mkdir(mode=0o700)
        link = runtime / 'link'
        link.symlink_to(outside)
        script = node / 'script.js'
        script.touch(mode=0o600)
        files = '\n'.join(map(str, (runtime, node, override, link, script)))
        overrides = Mock(returncode=0, stdout=f'root root 700 {override}\n')
        original = os.lstat

        def as_root(path):
            info = original(path)
            return Mock(st_uid=0, st_mode=info.st_mode)

        with patch.dict(mod['main'].__globals__, RUNTIME=runtime, accounts=lambda: []), \
                patch('subprocess.check_output', return_value=files), \
                patch('subprocess.run', return_value=overrides), patch('os.lstat', as_root):
            for _ in range(2):
                self.assertEqual(mod['main'](['configure']), 0)
        for path in (runtime, node):
            self.assertEqual(stat.S_IMODE(path.stat().st_mode), 0o755)
        for path in (local, outside, override):
            self.assertEqual(stat.S_IMODE(path.stat().st_mode), 0o700)
        self.assertEqual(stat.S_IMODE(script.stat().st_mode), 0o600)

    def test_resume_only_running(self):
        mod = runpy.run_path(str(DEBIAN / 'dsh-maintainer'))
        account = mod['Account']('test', os.getuid(), self.home)
        pending = self.home / 'pending'
        marker = pending / str(account.uid)
        state = Mock(side_effect=[('inactive', '', 0), ('active', 'abc', 42), ('inactive', '', 0)])
        with patch.dict(mod['stop'].__globals__, PENDING=pending, state=state,
                        cgroup_active=lambda _: False, run=Mock(return_value=Mock(returncode=0))), \
                patch.object(Path, 'is_socket', return_value=True), patch('subprocess.run') as run:
            mod['stop'](account, True)
            self.assertFalse(marker.exists())
            mod['stop'](account, True)
            self.assertEqual(marker.read_text(), 'test')
            mod['resume'](account)
            self.assertEqual(run.call_args.args[0][-1], 'restart')
            self.assertFalse(marker.exists())
            mod['resume'](account)
            self.assertEqual(run.call_args.args[0][-1], 'refresh')

    def test_workspace(self):
        mod = runpy.run_path(str(DEBIAN / 'dsh-session'))
        tools = self.home / mod['WORKSPACE'] / '.tooling/desktop'
        units = self.home / '.config/systemd/user'
        desktop = self.home / '.local/share/applications/deepseek-harness.desktop'
        profile = tools.parent.parent / 'dsh-home-0.2.2-rc.5'
        for folder in (tools / 'state', units, desktop.parent, profile):
            folder.mkdir(parents=True)
        (tools / 'state/port').write_text('35233')
        legacy = units / mod['LEGACY']
        legacy.symlink_to(tools / legacy.name)
        legacy.write_text('original')
        desktop.write_text('custom')
        digest = hashlib.sha256(b'original').hexdigest()
        calls = []

        def ctl(*args):
            calls.append(args)
            if args[0] == 'show':
                if args[3] == 'FragmentPath':
                    return str(legacy) if args[1] == legacy.name else '/usr/lib/systemd/user/' + args[1]
                return 'active' if args[1] == legacy.name else 'inactive'

        probe = Mock(side_effect=[RuntimeError(), None])
        with patch.dict(mod['migrate'].__globals__, ctl=ctl, check_web=probe,
                        DESKTOP_HASH=digest, UNIT_HASH=digest):
            mod['migrate'](self.home)
            self.assertFalse(calls)
            desktop.write_text('original')
            with self.assertRaises(RuntimeError):
                mod['migrate'](self.home)
            self.assertEqual(calls[-1], ('start', legacy.name))
            self.assertTrue(desktop.exists())
            mod['migrate'](self.home)
            self.assertEqual(calls[-1], ('start', mod['SERVICE']))
            probe.assert_called_with(35233)
            self.assertFalse(desktop.exists())
            self.assertEqual(desktop.with_suffix('.desktop.workspace-backup').read_text(), 'original')
            self.assertIn(profile.name, next(units.glob('*.d/*.conf')).read_text())
            calls.clear()
            mod['migrate'](self.home)
            self.assertFalse(calls)


if __name__ == '__main__':
    unittest.main()
