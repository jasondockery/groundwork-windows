"""Hermetic tests for WSL2 Rex installer, config seeding, systemd handling, and doctor checks."""
import os
import shutil
import stat
import subprocess
import tempfile
import unittest
from pathlib import Path

REPO = Path(__file__).resolve().parents[1]
HELPER = REPO / 'install-rex.sh'
BOOTSTRAP = REPO / 'bootstrap.sh'

FAKE_REX = """#!/usr/bin/env bash
echo "rex $*" >> "$FAKE_LOG"
case "$1" in
  version)
    echo "rex 1.0.1-test"
    exit 0
    ;;
  --version)
    echo "Error: unknown flag: --version" >&2
    exit 1
    ;;
  config)
    if [[ "$2" == "check" ]]; then
      if [[ "${FAKE_CONFIG_FAIL:-0}" == "1" ]]; then
        echo "invalid config" >&2
        exit 1
      fi
      exit 0
    fi
    ;;
  server)
    if [[ "$2" == "install" ]]; then
      exit "${FAKE_SERVER_INSTALL_EXIT:-0}"
    elif [[ "$2" == "status" ]]; then
      exit "${FAKE_SERVER_STATUS_EXIT:-0}"
    fi
    ;;
esac
exit 0
"""

FAKE_CURL = """#!/usr/bin/env bash
echo "curl $*" >> "$FAKE_LOG"
out=""
while [[ $# -gt 0 ]]; do
  if [[ "$1" == "-o" ]]; then
    out="$2"
    shift 2
  else
    shift
  fi
done
cat <<'INSTALLER' > "$out"
#!/usr/bin/env bash
echo "installer $*" >> "$FAKE_LOG"
mkdir -p "$HOME/.local/bin"
cp "$FAKE_REX_TEMPLATE" "$HOME/.local/bin/rex"
chmod +x "$HOME/.local/bin/rex"
INSTALLER
exit 0
"""

FAKE_TIMEOUT = '#!/usr/bin/env bash\necho "timeout $*" >> "$FAKE_LOG"\nshift 2\nexec "$@"\n'
FAKE_SYSTEMCTL = '#!/usr/bin/env bash\necho "systemctl $*" >> "$FAKE_LOG"\nexit 0\n'
FAKE_SUDO = '#!/usr/bin/env bash\necho "sudo $*" >> "$FAKE_LOG"\nexec "$@"\n'


class RexHelperTests(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory(prefix='groundwork-rex-')
        self.addCleanup(self.temp.cleanup)
        self.root = Path(self.temp.name)
        self.bin = self.root / 'bin'
        self.bin.mkdir()
        self.home = self.root / 'home'
        self.home.mkdir()
        self.systemd_dir = self.root / 'systemd-active'
        self.systemd_dir.mkdir()
        self.log = self.root / 'log'
        self.rex_template = self.root / 'fake-rex-template'
        self.rex_template.write_text(FAKE_REX)
        self.rex_template.chmod(0o755)

        for name in ('bash', 'sh', 'cat', 'cp', 'chmod', 'mkdir', 'mktemp', 'rm', 'id', 'env'):
            found = shutil.which(name)
            self.assertTrue(found, name)
            (self.bin / name).symlink_to(found)

    def fake(self, name, body, directory=None):
        path = (directory or self.bin) / name
        path.write_text(body)
        path.chmod(path.stat().st_mode | stat.S_IXUSR)
        return path

    def run_helper(self, *args, curl=True, timeout=True, systemctl=True, sudo=True,
                   systemd_active=True, preinstall_rex=False, extra_env=None):
        if curl:
            self.fake('curl', FAKE_CURL)
        else:
            (self.bin / 'curl').unlink(missing_ok=True)
        if timeout:
            self.fake('timeout', FAKE_TIMEOUT)
        else:
            (self.bin / 'timeout').unlink(missing_ok=True)
        if systemctl:
            self.fake('systemctl', FAKE_SYSTEMCTL)
        else:
            (self.bin / 'systemctl').unlink(missing_ok=True)
        if sudo:
            self.fake('sudo', FAKE_SUDO)
        else:
            (self.bin / 'sudo').unlink(missing_ok=True)
        if preinstall_rex:
            local_bin = self.home / '.local' / 'bin'
            local_bin.mkdir(parents=True, exist_ok=True)
            self.fake('rex', FAKE_REX, directory=local_bin)

        env = {
            'HOME': str(self.home),
            'PATH': str(self.bin),
            'FAKE_LOG': str(self.log),
            'FAKE_REX_TEMPLATE': str(self.rex_template),
            'GROUNDWORK_SYSTEM_BIN_DIRS': '',
            'GROUNDWORK_SYSTEMD_RUN_DIR': str(self.systemd_dir if systemd_active else self.root / 'no-systemd'),
        }
        if extra_env:
            env.update(extra_env)
        return subprocess.run(['bash', str(HELPER), *args], env=env, text=True, capture_output=True, timeout=30)

    def calls(self):
        return self.log.read_text().splitlines() if self.log.exists() else []

    def test_helper_has_a_shebang(self):
        self.assertEqual(HELPER.read_text().splitlines()[0], '#!/usr/bin/env bash')

    def test_help_and_invalid_arguments_have_no_side_effects(self):
        for args, code in (
            (['--help'], 0),
            (['-h'], 0),
            (['--bogus'], 64),
            (['--channel'], 64),
            (['--channel', 'nightly'], 64),
            (['--channel=nightly'], 64),
        ):
            with self.subTest(args=args):
                result = self.run_helper(*args)
                self.assertEqual(result.returncode, code, result.stdout + result.stderr)
                self.assertEqual(self.calls(), [])
                self.assertFalse((self.home / '.config').exists())

    def test_installs_rex_runs_server_install_with_systemd_and_seeds_config(self):
        result = self.run_helper()
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        calls = self.calls()
        self.assertTrue(any('https://pkgs.superlogical.com/rex/install.sh' in c for c in calls), calls)
        self.assertTrue(any(c.startswith('timeout --kill-after=5s 300 curl ') for c in calls), calls)
        self.assertIn('rex version', calls)
        self.assertNotIn('rex --version', calls)
        self.assertIn('rex server install', calls)
        self.assertIn('rex config check', calls)
        config_file = self.home / '.config' / 'rex' / 'init.lua'
        self.assertTrue(config_file.is_file())
        self.assertIn('rex config check', config_file.read_text())

    def test_skips_server_install_when_systemd_is_inactive(self):
        result = self.run_helper(systemd_active=False)
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        self.assertNotIn('rex server install', self.calls())
        self.assertIn('/etc/wsl.conf', result.stdout)
        self.assertIn('rex server start', result.stdout)
        self.assertTrue((self.home / '.config' / 'rex' / 'init.lua').is_file())

    def test_existing_init_lua_is_preserved_non_destructively(self):
        config_file = self.home / '.config' / 'rex' / 'init.lua'
        config_file.parent.mkdir(parents=True, exist_ok=True)
        custom = '-- my custom rex config\nrex.set("custom", true)\n'
        config_file.write_text(custom)

        result = self.run_helper()
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        self.assertEqual(config_file.read_text(), custom)
        self.assertIn('leaving it unchanged', result.stdout)

    def test_second_run_is_idempotent_and_skips_download(self):
        self.run_helper()
        self.log.unlink()
        result = self.run_helper()
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        self.assertFalse([c for c in self.calls() if c.startswith('curl ')])
        self.assertIn('already installed', result.stdout)

    def test_user_and_channel_flags_forward_to_installer(self):
        result = self.run_helper('--user', '--channel', 'preview')
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        self.assertIn('installer --user --channel preview', self.calls())

    def test_missing_sudo_falls_back_to_user_install(self):
        result = self.run_helper(sudo=False)
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        self.assertIn('installer --user', self.calls())

    def test_doctor_check_reports_missing_healthy_and_invalid_states(self):
        # Missing rex and config -> fails read-only without creating files
        missing = self.run_helper('--check')
        self.assertEqual(missing.returncode, 1)
        self.assertIn('rex CLI: MISSING', missing.stderr)
        self.assertFalse((self.home / '.config').exists())

        # Install, then --check passes
        self.run_helper()
        healthy = self.run_helper('--check')
        self.assertEqual(healthy.returncode, 0, healthy.stdout + healthy.stderr)
        self.assertIn('rex CLI: OK', healthy.stdout)
        self.assertIn('rex config check: OK', healthy.stdout)
        self.assertIn('rex server: OK', healthy.stdout)

        # Config check failure -> --check returns 1
        bad_cfg = self.run_helper('--check', extra_env={'FAKE_CONFIG_FAIL': '1'})
        self.assertEqual(bad_cfg.returncode, 1)
        self.assertIn('rex config check: FAIL', bad_cfg.stderr)

    def test_missing_curl_or_timeout_fails_cleanly_without_side_effects(self):
        for kwargs, msg in (({'curl': False}, 'curl is required'), ({'timeout': False}, 'GNU timeout is required')):
            with self.subTest(kwargs=kwargs):
                result = self.run_helper(**kwargs)
                self.assertEqual(result.returncode, 1)
                self.assertIn(msg, result.stderr)
                self.assertFalse((self.home / '.config').exists())

    def test_bootstrap_with_rex_runs_helper_only_when_asked(self):
        scripts = self.root / 'scripts'
        scripts.mkdir()
        (scripts / 'bootstrap.sh').write_text(
            BOOTSTRAP.read_text().replace('/usr/share/omarchy', str(self.root / 'no-omarchy'))
        )
        marker = self.root / 'rex-helper-ran'
        (scripts / 'install-rex.sh').write_text(f'#!/usr/bin/env bash\ntouch {marker}\n')
        for name in ('dirname', 'touch'):
            (self.bin / name).symlink_to(shutil.which(name))
        self.fake('uname', '#!/usr/bin/env bash\n[[ "$1" == -s ]] && echo Linux || echo 6.1.0-microsoft-standard-WSL2\n')
        self.fake('chezmoi', '#!/usr/bin/env bash\nexit 0\n')
        self.fake('git', '#!/usr/bin/env bash\n[[ "$1" == clone ]] && mkdir -p "${@: -1}"\nexit 0\n')

        for args, expected in ((['--help'], False), (['--bogus'], False), ([], False), (['--with-rex'], True)):
            with self.subTest(args=args):
                marker.unlink(missing_ok=True)
                env = {
                    'PATH': str(self.bin),
                    'HOME': str(self.home),
                    'GROUNDWORK_ENGINE_DIR': str(self.root / f'engine-{len(args)}-{expected}'),
                }
                subprocess.run(['bash', str(scripts / 'bootstrap.sh'), *args], env=env, capture_output=True, text=True, timeout=10)
                self.assertEqual(marker.exists(), expected)


if __name__ == '__main__':
    unittest.main()
