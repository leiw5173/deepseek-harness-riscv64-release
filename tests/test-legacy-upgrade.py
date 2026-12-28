"""Exercise real dpkg ordering and the user journal without installing on the host."""

import os
import runpy
import shutil
import subprocess
import tempfile
from pathlib import Path

DEBIAN = Path(__file__).resolve().parents[1] / 'debian'


def exercise(work, unit, running):
    def ctl(*args, check=True):
        return subprocess.run(['systemctl', '--user', *args], check=check).returncode

    root = work / 'root'
    (root / 'var/lib/dpkg').mkdir(parents=True)
    (root / 'var/lib/dpkg/status').touch()
    for version in ('0.2.1~rc.2-2', '0.4.0~rc.1-2'):
        package = work / version
        control = package / 'DEBIAN'
        control.mkdir(parents=True)
        (control / 'control').write_text(
            f'Package: dsh-upgrade-test\nVersion: {version}\nArchitecture: all\n'
            'Maintainer: Test <test@example.invalid>\nDescription: temporary fixture\n')
        if version.startswith('0.2.1'):
            helper = package / 'usr/lib/deepseek-harness/dsh-maintainer'
            helper.parent.mkdir(parents=True)
            helper.write_text(f'#!/bin/sh\nsystemctl --user stop {unit}\n')
            helper.chmod(0o755)
            script = control / 'prerm'
            script.write_text('#!/bin/sh\n"$DPKG_ROOT"/usr/lib/deepseek-harness/dsh-maintainer stop;\n')
        else:
            script = control / 'preinst'
            shutil.copyfile(DEBIAN / 'preinst', script)
        script.chmod(0o755)
        archive = work / f'{version}.deb'
        subprocess.run(['dpkg-deb', '--root-owner-group', '--build', package, archive], check=True)
        if version.startswith('0.4.0'):
            ctl('start', unit)
            if not running:
                ctl('stop', unit)  # A real, very recent stop outside the transaction.
        subprocess.run(['dpkg', f'--root={root}', f'--log={work}/dpkg.log',
                        '--force-not-root', '--force-script-chrootless', '-i', archive], check=True)

    assert ctl('is-active', '--quiet', unit, check=False) != 0
    stops = runpy.run_path(str(DEBIAN / 'dsh-maintainer'))['legacy_stops']
    stops.__globals__.update(PENDING=root / 'run/deepseek-harness-upgrade', SERVICE=unit)
    window = (root / 'run/deepseek-harness-upgrade/legacy-window').read_text().strip()
    recovered = stops()
    assert recovered == ({os.getuid()} if running else set()), (unit, window, recovered)
    assert stops() == set()
    refresh = runpy.run_path(str(DEBIAN / 'dsh-session'))['refresh']
    refresh.__globals__['SERVICE'] = unit
    refresh(work, os.getuid() in recovered)
    assert (ctl('is-active', '--quiet', unit, check=False) == 0) == running
    print(f'PASS: running before upgrade = {running}', flush=True)


if __name__ == '__main__':
    if os.getuid() == 0:
        raise SystemExit('Run as a logged-in desktop user, without sudo.')
    os.umask(0o022)
    with tempfile.TemporaryDirectory(prefix='dsh-upgrade-') as tmp:
        work = Path(tmp)
        units = Path(os.environ['XDG_RUNTIME_DIR']) / 'systemd/user'
        units.mkdir(parents=True, exist_ok=True)
        path = units / (work.name + '.service')
        with path.open('x') as stream:
            stream.write('[Service]\nExecStart=/usr/bin/sleep 180\n')
        try:
            subprocess.run(['systemctl', '--user', 'daemon-reload'], check=True)
            for running in (True, False):
                exercise(work / str(running), path.name, running)
        finally:
            subprocess.run(['systemctl', '--user', 'stop', path.name], check=False)
            path.unlink()
            subprocess.run(['systemctl', '--user', 'daemon-reload'], check=True)
