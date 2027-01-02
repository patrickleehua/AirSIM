#!/usr/bin/env python3
"""Run the real setup state machine in a disposable filesystem with fake hardware."""
import gzip
import hashlib
import io
import os
from pathlib import Path
import re
import subprocess
import tarfile
import tempfile
import unittest

ROOT = Path(__file__).resolve().parent.parent


def sha(data):
    return hashlib.sha256(data).hexdigest()


class Setup(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory()
        self.addCleanup(self.temp.cleanup)
        self.root = Path(self.temp.name)
        self.env = dict(os.environ, FIXTURE_ROOT=str(self.root), ENABLED='1')
        self.env['EVENT_LOG'] = str(self.root / 'events')
        self.write('/events', '')
        self.write('/proc/sys/kernel/random/boot_id', 'boot-one\n')
        self.write('/usr/lib/airsim/audio-preflight', '#!/bin/sh\nexit "${PREFLIGHT_FAIL:-0}"\n', True)
        self.write('/usr/lib/airsim/VERSION', 'fixture-version\n')
        for name in ('airsim', 'airsim-audio-setup', 'airsim-boot-guard'):
            self.write('/etc/init.d/' + name,
                       '#!/bin/sh\necho "' + name + ' $*" >> "$EVENT_LOG"\n', True)
        self.write('/mock/wget', '''#!/bin/sh
case "$*" in *127.0.0.1*) echo fixture-status; exit 0 ;; esac
echo download >> "$EVENT_LOG"
exit 1
''', True)
        self.write('/mock/jsonfilter', '''#!/bin/sh
case "$*" in
 *'@.version'*) echo fixture-version ;;
 *) [ "${SERVICE_READY:-1}" = 1 ] && echo true || echo false ;;
esac
''', True)
        # The guard is the real one; its record and lock live in the fixture.
        (self.root / 'run').mkdir()
        self.write('/proc/uptime', '100.00 1.00\n')
        self.write('/mock/logger', '#!/bin/sh\n', True)
        guard = self.redirect((ROOT / 'packaging/openwrt/root/usr/lib/airsim/dsp-guard').read_text())
        guard = re.sub(r'^export PATH=.*$', 'export PATH="' + str(self.root / 'mock') + ':$PATH"', guard, flags=re.M)
        self.write('/usr/lib/airsim/dsp-guard', guard, True)
        self.write('/usr/lib/airsim/audio-restore', '#!/bin/sh\necho "restore $*" >> "$EVENT_LOG"\n', True)
        self.attempt = self.root / 'mnt/mu300-disk/extra/.airsim-dsp-attempt'
        self.write('/mock/sleep', '#!/bin/sh\nexit 0\n', True)
        self.write('/mock/timeout', '#!/bin/sh\nshift\nexec "$@"\n', True)
        self.write('/mock/uci', '#!/bin/sh\necho "$ENABLED"\n', True)
        # Default: the device already has its own firmware. Tests for a missing
        # file remove it; the package itself never carries or downloads one.
        firmware = b'owner fixture firmware'
        self.supplied = self.write('/owner/agdsp.bin', firmware)
        self.firmware = self.write('/lib/firmware/agdsp.bin', 'device-owned firmware')
        self.state = self.root / 'mnt/mu300-disk/extra/.airsim-complete-install'
        self.ext = self.root / 'mnt/mu300-disk/extra/airsim-audio'
        files = {name: b'fixture tool\n' for name in
                 ('bin/pcmhost', 'bin/ctlset', 'bin/mu300-hfp', 'bin/mu300-voice', 'bin/mu300-audio-dsp',
                  'integration/airsim-audio-reserve', 'modules/5.4.254-gb50db5b6224c/fixture.ko',
                  'modules/5.4.254-gb50db5b6224c/KERNEL')}
        files['integration/prepare'] = b'#!/bin/sh\necho prepare >> "$EVENT_LOG"\nexit "${PREPARE_FAIL:-0}"\n'
        files['integration/stage-device.sh'] = b'''#!/bin/sh
set -eu
echo "stage $1" >> "$EVENT_LOG"
[ "${STAGE_FAIL:-0}" = 0 ] || exit 1
if [ "$1" = --stage ]; then
 cp -R "$2" "$FIXTURE_ROOT/mnt/mu300-disk/extra/airsim-audio"
 mkdir -p "$FIXTURE_ROOT/etc/airsim"
 cp "$2/integration/prepare" "$FIXTURE_ROOT/etc/airsim/prepare.local"
fi
'''
        files['manifest'] = ''.join(sha(data) + '  ./' + name + '\n' for name, data in files.items()).encode()
        bundle = io.BytesIO()
        with tarfile.open(fileobj=bundle, mode='w:gz') as tar:
            for name, data in files.items():
                item = tarfile.TarInfo('./' + name)
                item.mode = 0o755
                item.size = len(data)
                tar.addfile(item, io.BytesIO(data))
        raw = bundle.getvalue()
        self.write('/usr/lib/airsim/deps/airsim-audio-0.1.0-r16.tar.gz', raw)
        source = (ROOT / 'packaging/openwrt/audio-setup').read_text()
        source = source.replace('5af9b2dd888905b453b61273668736c24e1dd67b821d5fdb5a59c807a0134af3', sha(raw))
        source = source.replace('378ceea78dbf013e10625e71efd6fab487d727e371884ae8daf078da2828b937', sha(firmware))
        source = self.redirect(source)
        source = re.sub(r'^export PATH=.*$', 'export PATH="' + str(self.root / 'mock') + ':$PATH"', source, flags=re.M)
        self.write('/setup', source, True)
        (self.root / 'tmp').mkdir()

    def redirect(self, source):
        return re.sub(r'(?<![A-Za-z0-9_./-])/(?:usr|mnt|etc|proc|sys|lib|tmp|opt|run)(?=/)',
                      lambda m: str(self.root) + m.group(), source)

    def write(self, name, data, executable=False):
        path = self.root / name.lstrip('/')
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_bytes(data.encode() if isinstance(data, str) else data)
        if executable:
            path.chmod(0o755)
        return path

    def run_setup(self, mode='--install', *args, **env):
        return subprocess.run(['sh', str(self.root / 'setup'), mode, *map(str, args)], env=dict(self.env, **env), capture_output=True, text=True)

    def status(self):
        return (self.state / 'status').read_text().strip()

    def next_boot(self):
        self.write('/proc/sys/kernel/random/boot_id', 'boot-two\n')
        self.write('/sys/module/audio_reserve/parameters/missing', '0\n')
        self.write('/sys/module/audio_reserve/parameters/ranges', '0xaf700000,0x300000;0xafa00000,0x600000\n')

    def test_first_install_stages_then_resumes_once_after_boot(self):
        self.firmware.unlink()
        result = self.run_setup('--install', '--firmware', self.supplied)
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(self.status(), 'reboot_required')
        self.assertEqual((self.state / 'firmware-source').read_text().strip(), 'owner_supplied')
        self.assertEqual((self.state / 'supplied-firmware.sha256').read_text().strip(), sha(b'owner fixture firmware'))
        self.assertEqual(self.firmware.read_bytes(), b'owner fixture firmware')
        self.assertNotIn('prepare\n', (self.root / 'events').read_text())
        self.assertEqual(self.run_setup('--resume').returncode, 0)
        self.assertEqual(self.status(), 'reboot_required')
        self.next_boot()
        result = self.run_setup('--resume')
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(self.status(), 'ready')
        events = (self.root / 'events').read_text()
        self.assertNotIn('download', events)
        self.assertIn('airsim start\n', events)
        self.assertIn('airsim-audio-setup disable\n', events)

    def assert_no_firmware_and_not_staged(self, result):
        self.assertNotEqual(result.returncode, 0)
        self.assertEqual(self.status(), 'failed')
        self.assertFalse(self.ext.exists())
        self.assertFalse(self.firmware.exists())
        self.assertEqual(list(self.firmware.parent.glob('.airsim-firmware.*')), [])
        self.assertNotIn('download', (self.root / 'events').read_text())
        self.assertNotIn('stage ', (self.root / 'events').read_text())

    def test_missing_firmware_stops_with_instructions_and_never_downloads(self):
        self.firmware.unlink()
        result = self.run_setup()
        self.assert_no_firmware_and_not_staged(result)
        self.assertIn('is missing and is not part of this package', result.stderr)
        self.assertIn('--install --firmware', result.stderr)

    def test_bad_firmware_never_stages_or_claims_ready(self):
        self.firmware.unlink()
        self.supplied.write_bytes(b'wrong supplied file')
        result = self.run_setup('--install', '--firmware', self.supplied)
        self.assert_no_firmware_and_not_staged(result)
        self.assertIn(sha(b'wrong supplied file'), result.stderr)

    def test_missing_empty_or_linked_supplied_firmware_fails_closed(self):
        self.firmware.unlink()
        link = self.root / 'owner/link'
        link.symlink_to(self.supplied)
        for path in (self.root / 'owner/absent', self.write('/owner/empty', ''), link):
            self.assert_no_firmware_and_not_staged(self.run_setup('--install', '--firmware', path))

    def test_copy_left_by_an_older_package_is_not_used(self):
        self.firmware.unlink()
        self.write('/usr/lib/airsim/deps/agdsp.bin', 'owner fixture firmware')
        self.assert_no_firmware_and_not_staged(self.run_setup())

    def test_empty_or_linked_device_firmware_needs_review(self):
        self.firmware.write_bytes(b'')
        self.assertNotEqual(self.run_setup('--install', '--firmware', self.supplied).returncode, 0)
        self.assertEqual(self.firmware.read_bytes(), b'')
        self.firmware.unlink()
        self.firmware.symlink_to(self.root / 'owner/absent')
        self.assertNotEqual(self.run_setup('--install', '--firmware', self.supplied).returncode, 0)
        self.assertTrue(self.firmware.is_symlink())
        self.assertFalse(self.ext.exists())

    def test_invalid_arguments_do_not_create_state(self):
        for args in (('--install', '--firmware'), ('--install', '--firmware', ''), ('--install', 'x'),
                     ('--resume', '--firmware', self.supplied)):
            self.assertNotEqual(self.run_setup(*args).returncode, 0)
        self.assertFalse(self.state.exists())

    def test_existing_firmware_is_preserved_and_not_downloaded(self):
        self.assertEqual(self.run_setup('--install', '--firmware', self.supplied).returncode, 0)
        self.assertEqual(self.firmware.read_text(), 'device-owned firmware')
        self.assertFalse((self.state / 'firmware-source').exists())
        self.assertNotIn('download', (self.root / 'events').read_text())

    def test_package_has_no_firmware_source(self):
        files = [p for p in (ROOT / 'packaging/openwrt').rglob('*') if p.is_file()]
        for path in files + [ROOT / 'scripts/package-apk.sh', ROOT / 'scripts/build.sh']:
            text = path.read_text()
            for forbidden in ('mu300-audio-firmware', 'fetch-firmware', 'deps/agdsp.bin', 'install --download'):
                self.assertNotIn(forbidden, text, path)

    def test_service_start_without_firmware_stops_before_hardware(self):
        self.firmware.unlink()
        source = self.redirect((ROOT / 'packaging/openwrt/root/usr/lib/airsim/prepare').read_text())
        source = re.sub(r'^export PATH=.*$', 'export PATH="' + str(self.root / 'mock') + ':$PATH"', source, flags=re.M)
        self.write('/prepare', source)
        for tool in ('mu300-at', 'mu300-voice', 'mu300-audio-dsp', 'amixer', 'aplay', 'arecord'):
            self.write('/mock/' + tool, '#!/bin/sh\necho "' + tool + ' $*" >> "$EVENT_LOG"\n', True)
        result = subprocess.run(['sh', str(self.root / 'prepare')], env=self.env, capture_output=True, text=True)
        self.assertNotEqual(result.returncode, 0)
        self.assertIn('never downloaded', result.stderr)
        self.assertEqual((self.root / 'events').read_text(), '')

    def test_preflight_failure_does_not_create_state_or_touch_hardware(self):
        self.assertNotEqual(self.run_setup(PREFLIGHT_FAIL='1').returncode, 0)
        self.assertFalse(self.state.exists())
        self.assertEqual((self.root / 'events').read_text(), '')

    def test_custom_override_is_preserved(self):
        self.assertEqual(self.run_setup().returncode, 0)
        self.write('/etc/airsim/prepare.local', 'custom root-owned override')
        self.assertNotEqual(self.run_setup().returncode, 0)
        self.assertEqual((self.root / 'etc/airsim/prepare.local').read_text(), 'custom root-owned override')
        self.assertEqual(self.status(), 'failed')

    def test_failed_reservation_or_prepare_never_reports_ready(self):
        self.assertEqual(self.run_setup().returncode, 0)
        self.next_boot()
        self.write('/sys/module/audio_reserve/parameters/missing', '1\n')
        self.assertNotEqual(self.run_setup('--resume').returncode, 0)
        self.assertEqual(self.status(), 'failed')
        self.write('/sys/module/audio_reserve/parameters/missing', '0\n')
        self.assertNotEqual(self.run_setup('--resume', PREPARE_FAIL='1').returncode, 0)
        self.assertEqual(self.status(), 'failed')

    def test_no_audio_mode_ends_only_when_audio_is_in_place(self):
        marker = self.write('/mnt/mu300-disk/extra/airsim/data/no-audio', '')
        # Nothing runs at boot, and a failed installation keeps the mode.
        self.assertEqual(self.run_setup('--resume').returncode, 0)
        self.assertFalse(self.state.exists())
        self.assertNotEqual(self.run_setup(STAGE_FAIL='1').returncode, 0)
        self.assertTrue(marker.exists())
        self.assertNotIn('airsim ', (self.root / 'events').read_text())
        self.assertEqual(self.run_setup().returncode, 0)
        self.assertEqual(self.status(), 'reboot_required')
        self.assertEqual(marker.read_text().strip(), 'until-audio-is-ready')
        self.assertIn('airsim start\n', (self.root / 'events').read_text())
        # A failed resume goes back to the mode, and does not try at every boot.
        self.next_boot()
        self.assertNotEqual(self.run_setup('--resume', PREPARE_FAIL='1').returncode, 0)
        self.assertEqual((marker.read_text().strip(), self.status()), ('without-audio', 'failed'))
        events = (self.root / 'events').read_text()
        self.assertIn('restore --unfinished\n', events)
        self.assertIn('airsim-audio-setup disable\n', events)
        # The owner tries again; now it works and the mode ends.
        self.assertEqual(self.run_setup().returncode, 0)
        self.assertEqual(self.status(), 'ready')
        self.assertFalse(marker.exists())

    def test_attempt_is_recorded_before_the_dsp_and_blocks_the_next_boot(self):
        self.assertEqual(self.run_setup().returncode, 0)
        self.next_boot()
        prepare = self.root / 'etc/airsim/prepare.local'
        body = prepare.read_bytes()
        # The start sees its own record, and the router dies there.
        prepare.write_text('#!/bin/sh\ncp "%s" "%s/seen"\nkill -9 $PPID\n' % (self.attempt, self.root))
        self.assertNotEqual(self.run_setup('--resume').returncode, 0)
        self.assertEqual((self.root / 'seen').read_text(), 'starting boot-two 100\n')
        prepare.write_bytes(body)
        self.write('/events', '')
        for boot in ('boot-two\n', 'boot-three\n'):
            self.write('/proc/sys/kernel/random/boot_id', boot)
            for mode in ('--resume', '--install'):
                self.assertIn('did not survive', self.run_setup(mode).stderr)
        self.assertNotIn('prepare\n', (self.root / 'events').read_text())
        guard = str(self.root / 'usr/lib/airsim/dsp-guard')
        self.assertEqual(subprocess.run(['sh', guard, 'clear'], env=self.env).returncode, 0)
        self.assertEqual(self.run_setup('--install').returncode, 0)
        self.assertEqual(self.status(), 'ready')
        # It came back: the record stays until the router proved stable.
        self.assertEqual(self.attempt.read_text(), 'returned boot-three 100\n')
        self.write('/proc/uptime', '700.00 1.00\n')
        self.assertEqual(subprocess.run(['sh', guard, 'settle'], env=self.env).returncode, 0)
        self.assertFalse(self.attempt.exists())

    def test_dsp_is_not_started_when_the_attempt_cannot_be_recorded(self):
        self.assertEqual(self.run_setup().returncode, 0)
        self.next_boot()
        (self.root / 'mnt/mu300-disk/extra/.airsim-dsp-attempt.new').mkdir()
        self.assertNotEqual(self.run_setup('--resume').returncode, 0)
        self.assertNotIn('prepare\n', (self.root / 'events').read_text())

    def test_no_audio_service_start_touches_no_hardware(self):
        self.write('/mnt/mu300-disk/extra/airsim/data/no-audio', '')
        self.firmware.unlink()
        source = self.redirect((ROOT / 'packaging/openwrt/root/usr/lib/airsim/prepare').read_text())
        source = re.sub(r'^ export PATH=.*$', ' export PATH="' + str(self.root / 'mock') + ':$PATH"', source, flags=re.M)
        self.write('/prepare', source)
        self.assertNotEqual(subprocess.run(['sh', str(self.root / 'prepare')], env=self.env, capture_output=True).returncode, 0)
        for tool in ('mu300-at', 'mu300-voice', 'mu300-audio-dsp', 'amixer', 'aplay', 'arecord'):
            self.write('/mock/' + tool, '#!/bin/sh\necho "' + tool + ' $*" >> "$EVENT_LOG"\n', True)
        result = subprocess.run(['sh', str(self.root / 'prepare')], env=self.env, capture_output=True, text=True)
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual((self.root / 'events').read_text(), '')

    def test_existing_matched_install_is_reused_without_download_or_stage(self):
        self.assertEqual(self.run_setup().returncode, 0)
        self.next_boot()
        self.assertEqual(self.run_setup('--resume').returncode, 0)
        self.write('/events', '')
        result = self.run_setup()
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(self.status(), 'ready')
        self.assertNotIn('download', (self.root / 'events').read_text())
        self.assertNotIn('stage ', (self.root / 'events').read_text())

    def test_lock_from_previous_boot_is_recoverable(self):
        self.assertEqual(self.run_setup().returncode, 0)
        self.write('/mnt/mu300-disk/extra/.airsim-complete-install/lock/boot', 'boot-one\n')
        self.next_boot()
        result = self.run_setup('--resume')
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(self.status(), 'ready')

    def test_lock_emptied_by_a_power_cut_is_recoverable(self):
        self.assertEqual(self.run_setup().returncode, 0)
        lock = self.state / 'lock'
        for files in ((), ('boot', 'pid'), ('pid',)):
            lock.mkdir()
            for name in files:
                (lock / name).write_text('')
            self.next_boot()
            result = self.run_setup('--resume')
            self.assertEqual(result.returncode, 0, result.stderr)
            self.assertFalse(lock.exists())
        # An earlier version that really runs is not disturbed.
        lock.mkdir()
        (lock / 'boot').write_text('boot-two\n')
        (lock / 'pid').write_text('%d\n' % os.getpid())
        self.assertIn('already running', self.run_setup().stderr)

    def test_resume_requires_actual_service_readiness_when_enabled(self):
        self.assertEqual(self.run_setup().returncode, 0)
        self.next_boot()
        self.assertNotEqual(self.run_setup('--resume', SERVICE_READY='0').returncode, 0)
        self.assertEqual(self.status(), 'failed')
        self.assertNotIn('airsim-audio-setup disable\n', (self.root / 'events').read_text())


class Profile(Setup):
    # Run just profile cases rather than inheriting setup workflow test methods.
    def profile(self, kernel='5.4.254-gb50db5b6224c', calls='OK', config='CONFIG_FIXTURE=y\n', args=(), device=None, arch='aarch64', ubus='exit 1', media='exit 1'):
        source = (ROOT / 'packaging/openwrt/audio-preflight').read_text()
        source = source.replace('1057cb97e0d2d7f26816e8bf7841faac1153833a01d4893cdc196b75ae6356b3', sha(b'CONFIG_FIXTURE=y\n'))
        if kernel == '6.18.67':
            import json
            audit = json.loads((ROOT/'contrib/airsim-mu300-6.18/audit.json').read_text())
            source = source.replace(audit['config_sha256'], sha(b'CONFIG_FIXTURE=y\n'))
            source = source.replace(audit['proc_version_sha256'], sha(b'fixture'))
            for name, digest in audit['providers'].items():
                source = source.replace(digest, sha(name.encode()))
        source = self.redirect(source)
        source = re.sub(r'^export PATH=.*$', 'export PATH="' + str(self.root / 'mock') + ':$PATH"', source, flags=re.M)
        self.write('/preflight', source)
        self.write('/etc/openwrt_release', 'fixture')
        self.write('/opt/mu300/lib/run-dir.sh', '')
        self.write('/proc/config.gz', gzip.compress(config.encode()))
        self.write('/proc/mounts', 'disk ' + str(self.root / 'mnt/mu300-disk') + ' ext4 rw 0 0\n')
        for name, body in {
            'id': 'echo 0', 'uname': '[ "$1" != -m ] || { echo ' + arch + '; exit; }; echo "$KERNEL"',
            'mu300-at': 'printf "%s\\n" "$CALLS"', 'pidof': media,
            'ubus': ubus, 'jsonfilter': 'exit 1', 'timeout': 'exit 0',
        }.items():
            self.write('/mock/' + name, '#!/bin/sh\n' + body + '\n', True)
        if device:
            self.write('/opt/mu300/bin/mu300-device', '#!/bin/sh\necho ' + device + '\n', True)
        return subprocess.run(['sh', str(self.root / 'preflight'), *args], capture_output=True, text=True,
                              env=dict(self.env, KERNEL=kernel, CALLS=calls, PATH=str(self.root / 'mock') + ':' + os.environ['PATH']))

    def test_profile_rejects_unbuilt_kernel_configuration_and_busy_call(self):
        result = self.profile()
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertNotEqual(self.profile(kernel='7.2.8').returncode, 0)
        self.assertNotEqual(self.profile(config='CONFIG_DIFFERENT=y\n').returncode, 0)
        self.assertNotEqual(self.profile(calls='+CLCC: fixture\nOK').returncode, 0)
        self.assertNotEqual(self.profile(calls='ERROR').returncode, 0)

    def test_no_audio_profile_skips_only_audio_checks(self):
        marker = self.root / 'mnt/mu300-disk/extra/airsim/data/no-audio'
        mode = dict(args=('--without-audio',))
        self.write('/opt/mu300/bin/mu300-device', '#!/bin/sh\necho u30air\n', True)
        package = dict(args=('0.1.0-r2', '0.1.0-r1'))  # as apk calls the package scripts
        for changed in (dict(kernel='7.3.8'), dict(config='CONFIG_DIFFERENT=y\n'), dict(media='echo 1')):
            result = self.profile(**changed, **mode)
            self.assertEqual(result.returncode, 0, result.stderr)
            self.assertIn('Call audio was not checked', result.stdout)
            self.assertNotEqual(self.profile(**changed).returncode, 0)
            self.assertNotEqual(self.profile(**changed, **package).returncode, 0)
        self.write(str(marker.relative_to(self.root)), '')
        self.assertEqual(self.profile(kernel='7.3.8', **package).returncode, 0)
        # Asking whether audio is supported ignores the mode.
        self.assertNotEqual(self.profile(kernel='7.3.8').returncode, 0)
        for refused, reason in ((dict(arch='armv7l'), 'aarch64'),
                                (dict(calls='ERROR'), 'call state'), (dict(calls='+CLCC: fixture\nOK'), 'call state'),
                                (dict(ubus='[ "$1" = list ] && echo mu300dash'), 'SMS task'),
                                (dict(device='f50'), 'U30 Air')):
            result = self.profile(kernel='7.3.8', **refused, **mode)
            self.assertNotEqual(result.returncode, 0, refused)
            self.assertIn(reason, result.stderr)
        (self.root / 'opt/mu300/bin/mu300-device').unlink()
        self.assertNotEqual(self.profile(**mode).returncode, 0)


if __name__ == '__main__':
    # Profile shares fixtures, not the inherited workflow tests.
    suite = unittest.TestSuite([unittest.defaultTestLoader.loadTestsFromTestCase(Setup),
                               Profile('test_profile_rejects_unbuilt_kernel_configuration_and_busy_call'),
                               Profile('test_no_audio_profile_skips_only_audio_checks')])
    result = unittest.TextTestRunner(verbosity=2).run(suite)
    raise SystemExit(not result.wasSuccessful())
