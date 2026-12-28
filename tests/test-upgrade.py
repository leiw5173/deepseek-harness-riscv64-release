"""Exercise the Debian upgrade lifecycle without touching the host user manager."""

import hashlib
import json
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

    def test_stop_only_prerm(self):
        mod = runpy.run_path(str(DEBIAN / 'dsh-maintainer'))
        accounts = [mod['Account'](f'user{uid}', uid, self.home) for uid in (1000, 1001)]
        window = self.home / 'legacy-window'
        window.write_text('1000000000 2000000000\n')
        begin = dict(_UID='1000', _SYSTEMD_UNIT='user@1000.service', USER_INVOCATION_ID='a',
                     MESSAGE_ID='de5b426a63be47a7b6ac3eaac82e2f6f', __REALTIME_TIMESTAMP='1100000')
        end = dict(begin, MESSAGE_ID='9d1aaa27d60140bd96365438aad20286',
                   __REALTIME_TIMESTAMP='1300000', JOB_RESULT='done')
        other = dict(_UID='1001', _SYSTEMD_UNIT='user@1001.service')
        events = [begin, end, dict(begin, **other),
                  dict(end, **other, USER_INVOCATION_ID='b'), dict(end, **other, JOB_RESULT='failed'),
                  dict(end, **other, __REALTIME_TIMESTAMP='2000001')]
        resume = Mock()
        with patch.dict(mod['main'].__globals__, PENDING=self.home, accounts=lambda: accounts,
                        repair_runtime_access=Mock(), resume=resume), \
                patch('subprocess.check_output', return_value='\n'.join(map(json.dumps, events))) as log:
            self.assertEqual(mod['main'](['configure']), 0)
            self.assertFalse(window.exists())
            self.assertEqual(mod['main'](['configure']), 0)
            log.assert_called_once()
            for match in ('--boot', 'USER_UNIT=deepseek-harness-web.service',
                          '_EXE=/usr/lib/systemd/systemd', 'JOB_TYPE=stop'):
                self.assertIn(match, log.call_args.args[0])
            self.assertEqual([c.args for c in resume.call_args_list],
                             [(accounts[0], True), (accounts[1], False),
                              (accounts[0], False), (accounts[1], False)])

    def test_no_evidence_does_not_start(self):
        mod = runpy.run_path(str(DEBIAN / 'dsh-maintainer'))
        window = self.home / 'legacy-window'
        with patch.dict(mod['legacy_stops'].__globals__, PENDING=self.home), \
                patch('subprocess.check_output', side_effect=[FileNotFoundError(), '', 'bad json']), \
                patch('sys.stderr'):
            for _ in range(3):
                window.write_text('1000000000 2000000000\n')
                self.assertEqual(mod['legacy_stops'](), set())
                self.assertFalse(window.exists())

    def test_workspace_missing_link(self):
        mod = runpy.run_path(str(DEBIAN / 'dsh-session'))
        tools = self.home / mod['WORKSPACE'] / '.tooling/desktop'
        desktop = self.home / '.local/share/applications/deepseek-harness.desktop'
        for folder in (tools / 'state', desktop.parent, tools.parent.parent / 'dsh-home-0.2.2-rc.5'):
            folder.mkdir(parents=True)
        (tools / 'state/port').write_text('35233')
        (tools / mod['LEGACY']).write_text('original')
        desktop.write_text('original')
        digest = hashlib.sha256(b'original').hexdigest()
        state = {'ActiveState': 'inactive', 'LoadState': 'loaded',
                 'FragmentPath': '/usr/lib/systemd/user/' + mod['SERVICE']}
        ctl = Mock(side_effect=lambda *args: state[args[3]] if args[0] == 'show' else None)
        probe = Mock()
        with patch.dict(mod['refresh'].__globals__, ctl=ctl, check_web=probe,
                        DESKTOP_HASH=digest, UNIT_HASH=digest):
            mod['refresh'](self.home, False)
            self.assertTrue(desktop.exists())
            state['LoadState'] = 'not-found'
            mod['refresh'](self.home, True)
            self.assertEqual([c.args for c in ctl.call_args_list if c.args[0] in ('start', 'stop')],
                             [('start', mod['SERVICE'])])
            probe.assert_called_once_with(35233)
            self.assertFalse(desktop.exists())
            self.assertEqual((self.home / '.local/state/deepseek-harness/port').read_text(), '35233\n')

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
