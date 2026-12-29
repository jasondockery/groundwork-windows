"""Hermetic tests for setup-commit-guard.sh (groundwork-core v0.19.0 commit-guard wiring).

Protects:
- argument parsing and validation before any side effects (--help, invalid flags/values);
- delegation to core/commit-guard/install-commit-guard.sh for --owner, --accounts-file +
  --account, --user-email, --user-name, --no-claude-attribution, and --doctor/--check;
- soft-skip when unconfigured during non-interactive bootstrap (leaving XDG_CONFIG_HOME
  and CLAUDE_CONFIG_DIR untouched);
- coexistence with the shared groundwork-mac chezmoi engine (legacy $gw/git-hooks and
  engine home/run_after_24-commit-identity-guard* scripts);
- opt-out file handling ($gw/commit-guard-off) and non-aborting bootstrap.sh wiring.
"""
from __future__ import annotations

import os
from pathlib import Path
import shutil
import stat
import subprocess
import tempfile
import unittest

REPO = Path(__file__).resolve().parents[1]
WRAPPER = REPO / "setup-commit-guard.sh"
BASH = shutil.which("bash")


class CommitGuardWrapperTests(unittest.TestCase):
    def setUp(self) -> None:
        self.temp = tempfile.TemporaryDirectory(prefix="groundwork-commit-guard-")
        self.addCleanup(self.temp.cleanup)
        self.root = Path(self.temp.name)
        self.home = self.root / "home"
        self.home.mkdir()
        self.xdg_config = self.home / ".config"
        self.claude_dir = self.home / ".claude"
        self.engine_dir = self.root / "engine"
        self.engine_dir.mkdir()

        self.env = {
            "HOME": str(self.home),
            "XDG_CONFIG_HOME": str(self.xdg_config),
            "CLAUDE_CONFIG_DIR": str(self.claude_dir),
            "GROUNDWORK_ENGINE_DIR": str(self.engine_dir),
            "GROUNDWORK_COMMIT_DENYLIST": str(self.xdg_config / "groundwork" / "commit-denylist"),
            "PATH": os.environ.get("PATH", "/usr/local/bin:/usr/bin:/bin"),
            "GIT_CONFIG_NOSYSTEM": "1",
            "GIT_TERMINAL_PROMPT": "0",
        }

    def run_wrapper(
        self,
        *args: str,
        env: dict[str, str] | None = None,
        cwd: Path | None = None,
        status: int = 0,
    ) -> subprocess.CompletedProcess[str]:
        res = subprocess.run(
            [BASH, str(WRAPPER), *args],
            env=env if env is not None else self.env,
            cwd=str(cwd) if cwd is not None else None,
            capture_output=True,
            text=True,
            timeout=20,
        )
        self.assertEqual(res.returncode, status, f"stdout:\n{res.stdout}\nstderr:\n{res.stderr}")
        return res

    def test_help_and_invalid_args_have_no_side_effects(self) -> None:
        help_res = self.run_wrapper("--help", status=0)
        self.assertIn("setup-commit-guard.sh", help_res.stdout)
        self.run_wrapper("-h", status=0)

        invalid_invocations = [
            ("--unknown-flag",),
            ("unexpected-positional",),
            ("--owner",),
            ("--owner", ""),
            ("--owner", "1invalid"),
            ("--owner", "bad_owner"),
            ("--accounts-file",),
            ("--accounts-file", str(self.root / "accounts.conf")),
            ("--account", "example-acct"),
            ("--account", "-bad"),
            ("--guard", "relative/path.sh"),
            ("--user-email",),
            ("--user-name",),
            ("--doctor",),
        ]
        for args in invalid_invocations:
            with self.subTest(args=args):
                self.run_wrapper(*args, status=64)

        self.assertFalse(self.xdg_config.exists())
        self.assertFalse(self.claude_dir.exists())
        self.assertFalse((self.home / ".gitconfig").exists())

    def test_unconfigured_soft_skips_without_mutating_config(self) -> None:
        res = self.run_wrapper(status=0)
        self.assertIn("no owners configured; skipping", res.stderr)
        self.assertFalse(self.xdg_config.exists())
        self.assertFalse(self.claude_dir.exists())
        self.assertFalse((self.home / ".gitconfig").exists())

    def test_install_idempotency_and_doctor_with_owner_and_identity(self) -> None:
        first = self.run_wrapper(
            "--owner", "example-user",
            "--user-email", "alice@example.com",
            "--user-name", "Alice Example",
            "--no-claude-attribution",
            status=0,
        )
        self.assertIn("install-commit-guard:", first.stdout)

        gw = self.xdg_config / "groundwork"
        dispatch = gw / "hooks" / "dispatch"
        include_file = gw / "commit-guard.gitconfig"
        self.assertTrue(dispatch.is_file())
        self.assertTrue(os.access(dispatch, os.X_OK))
        self.assertTrue((gw / "hooks" / "commit-msg").is_symlink())
        self.assertTrue((gw / "hooks" / "pre-push").is_symlink())
        self.assertTrue(include_file.is_file())

        include_text = include_file.read_text()
        self.assertIn("hooksPath", include_text)
        self.assertIn("alice@example.com", include_text)
        self.assertIn("Alice Example", include_text)

        # Second run is a silent no-op.
        second = self.run_wrapper(
            "--owner", "example-user",
            "--user-email", "alice@example.com",
            "--user-name", "Alice Example",
            "--no-claude-attribution",
            status=0,
        )
        self.assertEqual(second.stdout.strip(), "")

        # Doctor passes.
        doc = self.run_wrapper(
            "--doctor",
            "--owner", "example-user",
            "--user-email", "alice@example.com",
            "--user-name", "Alice Example",
            "--no-claude-attribution",
            status=0,
        )
        self.assertIn("ok:", doc.stdout)
        self.assertNotIn("FAIL:", doc.stdout)

    def test_accounts_file_and_env_configuration(self) -> None:
        accounts = self.root / "github-https-accounts.conf"
        accounts.write_text("# comment\nexample-user=personal\noss-org=personal\nother-org=other\n")

        self.run_wrapper(
            "--accounts-file", str(accounts),
            "--account", "personal",
            "--no-claude-attribution",
            status=0,
        )
        doc = self.run_wrapper(
            "--check",
            "--accounts-file", str(accounts),
            "--account", "personal",
            "--no-claude-attribution",
            status=0,
        )
        self.assertIn("for 2 owner(s)", doc.stdout)
        self.assertNotIn("FAIL:", doc.stdout)

        # Env-configured flagless run also works when engine does not own commit-guard.
        env_configured = dict(self.env, GROUNDWORK_COMMIT_GUARD_OWNERS="example-user,oss-org")
        self.run_wrapper("--no-claude-attribution", env=env_configured, status=0)
        doc_env = self.run_wrapper("--doctor", "--no-claude-attribution", env=env_configured, status=0)
        self.assertNotIn("FAIL:", doc_env.stdout)

    def test_coexistence_with_legacy_git_hooks_and_engine_script(self) -> None:
        gw = self.xdg_config / "groundwork"
        legacy_hooks = gw / "git-hooks"
        legacy_hooks.mkdir(parents=True)

        # Legacy $gw/git-hooks causes soft-skip even with explicit --owner.
        res = self.run_wrapper("--owner", "example-user", "--no-claude-attribution", status=0)
        self.assertIn("shared groundwork-mac engine manages commit-identity hooks", res.stderr)
        self.assertFalse((gw / "hooks").exists())
        self.assertFalse((gw / "commit-guard.gitconfig").exists())

        # Doctor notes groundwork-mac ownership and exits 0.
        doc = self.run_wrapper("--doctor", "--owner", "example-user", status=0)
        self.assertIn("managed by groundwork-mac; verify with groundwork-doctor --commit-identity", doc.stdout)

        # Remove legacy dir and test engine run_after_24-commit-identity-guard* coexistence.
        legacy_hooks.rmdir()
        engine_home = self.engine_dir / "home"
        engine_home.mkdir(parents=True)
        (engine_home / "run_after_24-commit-identity-guard.sh.tmpl").write_text("#!/usr/bin/env bash\n")

        # Both GROUNDWORK_COMMIT_GUARD_OWNERS and explicit --owner defer on install and --doctor.
        env_with_owners = dict(self.env, GROUNDWORK_COMMIT_GUARD_OWNERS="example-user")
        res_engine_env = self.run_wrapper(env=env_with_owners, status=0)
        self.assertIn("shared groundwork-mac engine manages commit-identity hooks", res_engine_env.stderr)
        self.assertFalse((gw / "hooks").exists())
        self.assertFalse((gw / "commit-guard.gitconfig").exists())

        doc_engine_env = self.run_wrapper("--doctor", env=env_with_owners, status=0)
        self.assertIn("managed by groundwork-mac; verify with groundwork-doctor --commit-identity", doc_engine_env.stdout)

        res_engine_cli = self.run_wrapper("--owner", "example-user", "--no-claude-attribution", status=0)
        self.assertIn("shared groundwork-mac engine manages commit-identity hooks", res_engine_cli.stderr)
        self.assertFalse((gw / "hooks").exists())
        self.assertFalse((gw / "commit-guard.gitconfig").exists())

        doc_engine_cli = self.run_wrapper("--doctor", "--owner", "example-user", status=0)
        self.assertIn("managed by groundwork-mac; verify with groundwork-doctor --commit-identity", doc_engine_cli.stdout)

        # Existing $gw/hooks/dispatch is not overwritten when engine owns the guard.
        hooks_dir = gw / "hooks"
        hooks_dir.mkdir(parents=True)
        dispatch = hooks_dir / "dispatch"
        sentinel = "#!/usr/bin/env bash\n# sentinel-engine-dispatch\n"
        dispatch.write_text(sentinel)
        dispatch.chmod(0o755)
        self.run_wrapper("--owner", "example-user", "--no-claude-attribution", status=0)
        self.assertEqual(dispatch.read_text(), sentinel)

    def test_doctor_delegates_to_engine_installer_when_dispatch_targets_engine(self) -> None:
        engine_cg = self.engine_dir / "core" / "commit-guard"
        engine_cg.mkdir(parents=True)
        engine_guard = engine_cg / "commit-identity-guard.sh"
        engine_guard.write_text("#!/usr/bin/env bash\nexit 0\n")
        engine_guard.chmod(0o755)

        marker = self.root / "engine-doctor-args.txt"
        engine_install = engine_cg / "install-commit-guard.sh"
        engine_install.write_text(
            f'#!/usr/bin/env bash\nprintf "%s\\n" "$@" > "{marker}"\necho "ok: engine doctor ran"\nexit 0\n'
        )
        engine_install.chmod(0o755)

        gw = self.xdg_config / "groundwork"
        hooks_dir = gw / "hooks"
        hooks_dir.mkdir(parents=True)
        dispatch = hooks_dir / "dispatch"
        original_dispatch = f"#!/usr/bin/env bash\nguard='{engine_guard.resolve()}'\n"
        dispatch.write_text(original_dispatch)
        dispatch.chmod(0o755)

        # Install defers and does not overwrite engine-owned dispatch.
        res_install = self.run_wrapper("--owner", "example-user", "--no-claude-attribution", status=0)
        self.assertIn("shared groundwork-mac engine manages commit-identity hooks", res_install.stderr)
        self.assertEqual(dispatch.read_text(), original_dispatch)

        # --doctor delegates to $engine_dir/core/commit-guard/install-commit-guard.sh --doctor.
        res_doc = self.run_wrapper("--doctor", "--owner", "example-user", "--no-claude-attribution", status=0)
        self.assertIn("ok: engine doctor ran", res_doc.stdout)
        self.assertTrue(marker.is_file())
        recorded = marker.read_text().splitlines()
        self.assertIn("--owner", recorded)
        self.assertIn("example-user", recorded)
        self.assertIn("--doctor", recorded)

    def test_leftover_legacy_hooks_with_repo_dispatch_allows_repair_and_doctor(self) -> None:
        # First install repo-owned guard cleanly.
        self.run_wrapper("--owner", "example-user", "--no-claude-attribution", status=0)
        gw = self.xdg_config / "groundwork"
        dispatch = gw / "hooks" / "dispatch"
        self.assertTrue(dispatch.is_file())

        # Create a leftover $gw/git-hooks directory alongside repo-owned $gw/hooks/dispatch.
        legacy_hooks = gw / "git-hooks"
        legacy_hooks.mkdir(parents=True)

        # Remove commit-guard.gitconfig so we can prove install repairs it rather than skipping.
        include_file = gw / "commit-guard.gitconfig"
        include_file.unlink()
        self.assertFalse(include_file.exists())

        # --doctor detects the broken repo-owned install (does not falsely defer to legacy).
        bad_doc = self.run_wrapper("--doctor", "--owner", "example-user", "--no-claude-attribution", status=1)
        self.assertIn("FAIL:", bad_doc.stdout)

        # install repairs the repo-owned install cleanly despite leftover $gw/git-hooks.
        self.run_wrapper("--owner", "example-user", "--no-claude-attribution", status=0)
        self.assertTrue(include_file.is_file())

        # --doctor now passes against $gw/hooks/dispatch.
        good_doc = self.run_wrapper("--doctor", "--owner", "example-user", "--no-claude-attribution", status=0)
        self.assertIn("ok:", good_doc.stdout)
        self.assertNotIn("FAIL:", good_doc.stdout)

    def test_env_owners_no_glob_expansion_and_account_validated_unconditionally(self) -> None:
        # Create a working directory containing a file matching 'c*' (e.g. 'core').
        work_dir = self.root / "glob-cwd"
        work_dir.mkdir()
        (work_dir / "core").write_text("")

        env_glob = dict(self.env, GROUNDWORK_COMMIT_GUARD_OWNERS="c*")
        res_glob = self.run_wrapper("--no-claude-attribution", env=env_glob, cwd=work_dir, status=64)
        self.assertIn("Invalid owner in GROUNDWORK_COMMIT_GUARD_OWNERS: c*", res_glob.stderr)
        self.assertFalse(self.xdg_config.exists())

        # Invalid GROUNDWORK_COMMIT_GUARD_ACCOUNT must exit 64 even when accounts conf is absent.
        for bad_acct in ("-bad", "bad_acct", "foo bar"):
            with self.subTest(bad_acct=bad_acct):
                env_bad_acct = dict(self.env, GROUNDWORK_COMMIT_GUARD_ACCOUNT=bad_acct)
                res_acct = self.run_wrapper("--no-claude-attribution", env=env_bad_acct, status=64)
                self.assertIn("Invalid GROUNDWORK_COMMIT_GUARD_ACCOUNT:", res_acct.stderr)
        self.assertFalse(self.xdg_config.exists())

    def test_opt_out_file_skips_silently(self) -> None:
        gw = self.xdg_config / "groundwork"
        gw.mkdir(parents=True)
        (gw / "commit-guard-off").write_text("")
        res = self.run_wrapper("--owner", "example-user", "--no-claude-attribution", status=0)
        self.assertEqual(res.stdout, "")
        self.assertEqual(res.stderr, "")
        self.assertFalse((gw / "hooks").exists())

    def test_bootstrap_wires_setup_commit_guard_without_aborting(self) -> None:
        scripts = self.root / "scripts"
        scripts.mkdir()
        bootstrap_copy = scripts / "bootstrap.sh"
        bootstrap_copy.write_text(
            (REPO / "bootstrap.sh").read_text().replace("/usr/share/omarchy", str(self.root / "no-omarchy"))
        )
        (scripts / "setup-github-https.sh").write_text("#!/usr/bin/env bash\nexit 0\n")
        marker = self.root / "commit-guard-ran"
        (scripts / "setup-commit-guard.sh").write_text(
            f'#!/usr/bin/env bash\ntouch "{marker}"\nexit "${{FAKE_COMMIT_GUARD_EXIT:-0}}"\n'
        )
        b_bin = self.root / "b-bin"
        b_bin.mkdir()
        for tool in ("bash", "dirname", "mkdir", "touch"):
            found = shutil.which(tool)
            self.assertTrue(found, tool)
            (b_bin / tool).symlink_to(found)
        for name, body in (
            ("uname", '#!/usr/bin/env bash\n[[ "$1" == -s ]] && echo Linux || echo 6.1.0-microsoft-standard-WSL2\n'),
            ("chezmoi", "#!/usr/bin/env bash\nexit 0\n"),
            ("git", '#!/usr/bin/env bash\n[[ "$1" == clone ]] && mkdir -p "${@: -1}"\nexit 0\n'),
        ):
            p = b_bin / name
            p.write_text(body)
            p.chmod(p.stat().st_mode | stat.S_IXUSR)

        base_env = {
            "PATH": str(b_bin),
            "HOME": str(self.home),
            "GROUNDWORK_ENGINE_DIR": str(self.root / "engine-prep"),
        }
        # --prepare-only must not run setup-commit-guard.sh
        prep = subprocess.run(
            [BASH, str(bootstrap_copy), "--prepare-only"],
            env=base_env,
            capture_output=True,
            text=True,
            timeout=10,
        )
        self.assertEqual(prep.returncode, 0, prep.stderr)
        self.assertFalse(marker.exists())

        # Normal apply runs setup-commit-guard.sh and does not abort even if it exits non-zero.
        apply_env = dict(
            base_env,
            GROUNDWORK_ENGINE_DIR=str(self.root / "engine-apply"),
            FAKE_COMMIT_GUARD_EXIT="1",
        )
        applied = subprocess.run(
            [BASH, str(bootstrap_copy)],
            env=apply_env,
            capture_output=True,
            text=True,
            timeout=10,
        )
        self.assertEqual(applied.returncode, 0, applied.stderr)
        self.assertTrue(marker.exists())
        self.assertIn("Warning: commit-identity guard setup did not complete", applied.stderr)


if __name__ == "__main__":
    unittest.main()
