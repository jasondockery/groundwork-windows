"""Hermetic tests for setup-github-https.sh (groundwork-core v0.16.0 git-credential wiring).

Protects:
- setup-github-https.sh delegating to core/git-credential/setup-github-https.sh
  (including --install-gh-wrapper ~/.local/bin) and check-github-https.sh with a
  temp HOME and fake gh (never touching real HOME or network);
- owner-routed gh wrapper installation, PATH precedence doctor check, non-Groundwork
  gh refusal, and pass-through of gh auth and explicit GH_TOKEN/GITHUB_TOKEN;
- skipping cleanly when gh is missing or a mapped account is not logged in, without
  leaving the owner helper active (no quit=1 on existing pushes) and without aborting;
- no SSH-to-HTTPS insteadOf or pushInsteadOf rewrites written anywhere.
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
WRAPPER = REPO / "setup-github-https.sh"
BASH = shutil.which("bash")

FAKE_GH = """#!/usr/bin/env python3
import json, os, pathlib, sys

state_file = pathlib.Path(os.environ["FAKE_GH_STATE"])
state = json.loads(state_file.read_text()) if state_file.exists() else {}
tokens = state.get("tokens", {})
active = state.get("active", "")
args = sys.argv[1:]

if args[:2] == ["config", "get"] and len(args) >= 3:
    val = state.get("config", {}).get(args[2], "")
    if val:
        print(val)
        sys.exit(0)
    sys.exit(1)

if args[:2] == ["config", "set"] and len(args) >= 4:
    state.setdefault("config", {})[args[2]] = args[3]
    state_file.write_text(json.dumps(state))
    sys.exit(0)

if args[:2] == ["auth", "token"]:
    user = active
    i = 2
    while i < len(args):
        if args[i] in ("-u", "--user") and i + 1 < len(args):
            user = args[i + 1]
            i += 2
        else:
            i += 1
    tok = tokens.get(user, "")
    if tok:
        print(tok)
        sys.exit(0)
    sys.exit(1)

if args[:2] == ["auth", "status"]:
    if not tokens:
        print("You are not logged into any GitHub hosts.", file=sys.stderr)
        sys.exit(1)
    for user in tokens:
        print(f"  Logged in to github.com account {user} (keyring)")
    sys.exit(0)

if args[:2] == ["auth", "git-credential"]:
    op = args[2] if len(args) > 2 else ""
    if op == "get":
        sys.stdin.read()
        tok = tokens.get(active, "")
        if active and tok:
            print(f"username={active}")
            print(f"password={tok}")
    sys.exit(0)

if args[:2] == ["pr", "list"] or args[:1] == ["api"]:
    print(json.dumps({
        "args": args,
        "gh_token": os.environ.get("GH_TOKEN", ""),
        "github_token": os.environ.get("GITHUB_TOKEN", ""),
    }))
    sys.exit(0)

sys.exit(1)
"""


class GitCredentialWrapperTests(unittest.TestCase):
    def setUp(self) -> None:
        self.temp = tempfile.TemporaryDirectory(prefix="groundwork-git-cred-")
        self.addCleanup(self.temp.cleanup)
        self.root = Path(self.temp.name)
        self.home = self.root / "home"
        self.home.mkdir()
        self.xdg_config = self.home / ".config"
        self.xdg_data = self.home / ".local" / "share"
        self.bin = self.root / "bin"
        self.bin.mkdir()
        self.gh_state = self.root / "gh-state.json"

        self.fake_gh = self.bin / "gh"
        self.fake_gh.write_text(FAKE_GH)
        self.fake_gh.chmod(self.fake_gh.stat().st_mode | stat.S_IXUSR)

        self.env = {
            "HOME": str(self.home),
            "XDG_CONFIG_HOME": str(self.xdg_config),
            "XDG_DATA_HOME": str(self.xdg_data),
            "PATH": f"{self.home / '.local' / 'bin'}:{self.bin}:/usr/local/bin:/usr/bin:/bin",
            "GROUNDWORK_GH": str(self.fake_gh),
            "GROUNDWORK_GH_TRUSTED_PATHS": "",
            "FAKE_GH_STATE": str(self.gh_state),
            "GIT_CONFIG_NOSYSTEM": "1",
            "GIT_TERMINAL_PROMPT": "0",
            "GIT_ASKPASS": "true",
            "GCM_INTERACTIVE": "never",
            "HTTP_PROXY": "http://127.0.0.1:1",
            "HTTPS_PROXY": "http://127.0.0.1:1",
            "NO_PROXY": "",
        }

    def set_gh_state(self, tokens: dict[str, str], active: str = "") -> None:
        import json

        self.gh_state.write_text(json.dumps({"tokens": tokens, "active": active, "config": {}}))

    def run_wrapper(self, *args: str, env: dict[str, str] | None = None, status: int = 0) -> subprocess.CompletedProcess[str]:
        res = subprocess.run(
            [BASH, str(WRAPPER), *args],
            env=env if env is not None else self.env,
            capture_output=True,
            text=True,
            timeout=20,
        )
        self.assertEqual(res.returncode, status, f"stdout:\n{res.stdout}\nstderr:\n{res.stderr}")
        return res

    def credential_fill(self, path: str) -> subprocess.CompletedProcess[str]:
        return subprocess.run(
            ["git", "credential", "fill"],
            input=f"protocol=https\nhost=github.com\npath={path}\n\n",
            cwd="/",
            env=self.env,
            capture_output=True,
            text=True,
            timeout=10,
        )

    def assert_no_instead_of(self) -> None:
        owned = self.xdg_config / "groundwork" / "github-https.gitconfig"
        if owned.exists():
            text = owned.read_text().lower()
            self.assertNotIn("insteadof", text)
            self.assertNotIn("pushinsteadof", text)
        cfg = subprocess.run(
            ["git", "config", "--global", "--includes", "--list"],
            cwd="/",
            env=self.env,
            capture_output=True,
            text=True,
            timeout=10,
        )
        self.assertNotIn("insteadof", cfg.stdout.lower())

    def test_help_and_invalid_args_have_no_side_effects(self) -> None:
        self.run_wrapper("--help", status=0)
        self.run_wrapper("-h", status=0)

        # Seed a valid owned file first, then verify invalid inputs never mutate or delete it
        # (even when gh is logged out or another mapped account is logged in).
        self.set_gh_state(tokens={"jasondockery": "tok-personal-123"}, active="jasondockery")
        self.run_wrapper(status=0)
        owned = self.xdg_config / "groundwork" / "github-https.gitconfig"
        before_bytes = owned.read_bytes()

        non_exec_helper = self.root / "not-executable-helper"
        non_exec_helper.write_text("#!/usr/bin/env bash\n")
        non_exec_helper.chmod(0o644)

        invalid_invocations = [
            ("--unknown-flag",),
            ("--map", "missing-equals"),
            ("--map", "owner="),
            ("--map", "=account"),
            ("--map", "bad_owner=bad_acct"),
            ("--map", "1owner=account"),
            ("--map", "jasondockery=-flag"),
            ("--map", "jasondockery=a=b"),
            ("--map", "jasondockery=jasondockery", "--map", "bad_owner=bad_acct"),
            ("--map", "jasondockery=jasondockery", "--map", "JASONDOCKERY=unlogged"),
            ("--helper", ""),
            ("--helper", "relative/path"),
            ("--helper", "/path with spaces/helper"),
            ("--helper", str(non_exec_helper)),
            ("--install-gh-wrapper", ""),
            ("--install-gh-wrapper", "relative/bin"),
            ("--install-gh-wrapper", "/path with spaces/bin"),
            ("--check", "--map", "jasondockery=jasondockery"),
            ("--check", "--helper", ""),
            ("--check", "--install-gh-wrapper", str(self.home / ".local" / "bin")),
            ("--check", "--root", ""),
        ]
        # Verify while logged in and while logged out.
        for tokens in ({"jasondockery": "tok-personal-123"}, {}):
            self.set_gh_state(tokens=tokens, active="jasondockery" if tokens else "")
            for args in invalid_invocations:
                with self.subTest(logged_in=bool(tokens), args=args):
                    self.run_wrapper(*args, status=64)
                    self.assertTrue(owned.exists())
                    self.assertEqual(owned.read_bytes(), before_bytes)

    def test_logged_in_setup_idempotency_doctor_and_no_instead_of(self) -> None:
        self.set_gh_state(tokens={"jasondockery": "tok-personal-123"}, active="jasondockery")
        code_dir = self.home / "code"
        repo_dir = code_dir / "demo-repo"
        repo_dir.mkdir(parents=True)
        subprocess.run(["git", "init", "-q", str(repo_dir)], env=self.env, check=True)
        subprocess.run(
            ["git", "-C", str(repo_dir), "remote", "add", "origin", "https://github.com/jasondockery/demo-repo.git"],
            env=self.env,
            check=True,
        )

        first = self.run_wrapper()
        self.assertIn("wrote", first.stdout)
        owned = self.xdg_config / "groundwork" / "github-https.gitconfig"
        self.assertTrue(owned.exists())
        self.assert_no_instead_of()

        # Wrapper is installed to ~/.local/bin/gh and owned config records the real gh.
        installed_wrapper = self.home / ".local" / "bin" / "gh"
        self.assertTrue(installed_wrapper.exists())
        self.assertTrue(os.access(installed_wrapper, os.X_OK))
        self.assertIn("# groundwork-gh-owner-wrapper", installed_wrapper.read_text()[:128])
        self.assertIn(f"!{self.fake_gh} auth git-credential", owned.read_text())

        # Real git credential fill returns the mapped account and token.
        fill = self.credential_fill("jasondockery/demo-repo.git")
        self.assertEqual(fill.returncode, 0, fill.stderr)
        self.assertIn("username=jasondockery", fill.stdout)
        self.assertIn("password=tok-personal-123", fill.stdout)

        # Second run is a no-op even with the wrapper first on PATH.
        second = self.run_wrapper()
        self.assertIn("nothing changed", second.stdout)

        # Doctor passes with default --root ~/code and confirms the gh wrapper is first on PATH.
        doc = self.run_wrapper("--doctor")
        self.assertIn("ok:", doc.stdout)
        self.assertIn("owner-routed gh wrapper is installed and first on PATH", doc.stdout)
        self.assertNotIn("FAIL:", doc.stdout)

    def test_gh_wrapper_routes_by_owner_and_preserves_env_tokens_and_auth(self) -> None:
        import json

        self.set_gh_state(
            tokens={"jasondockery": "tok-personal-123", "work-acct": "tok-work-456"},
            active="jasondockery",
        )
        self.run_wrapper(
            "--map", "jasondockery=jasondockery",
            "--map", "work-org=work-acct",
            status=0,
        )

        # Remove GROUNDWORK_GH from PATH-based invocation? Keep it so fake_gh is found
        # as the real gh while PATH resolves `gh` to ~/.local/bin/gh first.
        routed = subprocess.run(
            ["gh", "pr", "list", "-R", "work-org/demo"],
            cwd="/",
            env=self.env,
            capture_output=True,
            text=True,
            timeout=10,
        )
        self.assertEqual(routed.returncode, 0, routed.stderr)
        self.assertEqual(json.loads(routed.stdout)["gh_token"], "tok-work-456")

        # Explicit GH_TOKEN passes through untouched.
        env_gh_tok = dict(self.env, GH_TOKEN="explicit-gh-token")
        explicit = subprocess.run(
            ["gh", "pr", "list", "-R", "work-org/demo"],
            cwd="/",
            env=env_gh_tok,
            capture_output=True,
            text=True,
            timeout=10,
        )
        self.assertEqual(explicit.returncode, 0, explicit.stderr)
        self.assertEqual(json.loads(explicit.stdout)["gh_token"], "explicit-gh-token")

        # Explicit GITHUB_TOKEN passes through untouched without setting GH_TOKEN.
        env_github_tok = dict(self.env, GITHUB_TOKEN="explicit-github-token")
        explicit_github = subprocess.run(
            ["gh", "pr", "list", "-R", "work-org/demo"],
            cwd="/",
            env=env_github_tok,
            capture_output=True,
            text=True,
            timeout=10,
        )
        self.assertEqual(explicit_github.returncode, 0, explicit_github.stderr)
        payload = json.loads(explicit_github.stdout)
        self.assertEqual(payload["gh_token"], "")
        self.assertEqual(payload["github_token"], "explicit-github-token")

        # gh auth ... passes through directly to the real gh.
        auth = subprocess.run(
            ["gh", "auth", "status"],
            cwd="/",
            env=self.env,
            capture_output=True,
            text=True,
            timeout=10,
        )
        self.assertEqual(auth.returncode, 0, auth.stderr)
        self.assertIn("Logged in to github.com account jasondockery", auth.stdout)

    def test_refuses_to_overwrite_non_groundwork_gh_and_doctor_reports_states(self) -> None:
        self.set_gh_state(tokens={"jasondockery": "tok-personal-123"}, active="jasondockery")
        wrapper_path = self.home / ".local" / "bin" / "gh"
        wrapper_path.parent.mkdir(parents=True, exist_ok=True)
        sentinel = "#!/usr/bin/env bash\necho custom-gh\n"
        wrapper_path.write_text(sentinel)
        wrapper_path.chmod(0o755)

        # Core refuses to overwrite a non-Groundwork gh and leaves it untouched.
        refused = self.run_wrapper(status=1)
        self.assertIn("refusing to overwrite existing non-Groundwork file", refused.stderr)
        self.assertEqual(wrapper_path.read_text(), sentinel)

        # Doctor reports FAIL for non-Groundwork gh in ~/.local/bin/gh.
        doc_non_gw = self.run_wrapper("--doctor", status=1)
        self.assertIn("FAIL:", doc_non_gw.stdout)
        self.assertIn("is not the Groundwork gh wrapper", doc_non_gw.stdout)
        self.assertIn("fix:", doc_non_gw.stdout)

        # Remove the sentinel and install normally.
        wrapper_path.unlink()
        self.run_wrapper(status=0)
        self.assertIn("# groundwork-gh-owner-wrapper", wrapper_path.read_text()[:128])

        # Doctor reports FAIL when another gh appears earlier on PATH.
        shadowed_env = dict(
            self.env,
            PATH=f"{self.bin}:{self.home / '.local' / 'bin'}:/usr/local/bin:/usr/bin:/bin",
        )
        doc_shadowed = self.run_wrapper("--doctor", env=shadowed_env, status=1)
        self.assertIn("FAIL:", doc_shadowed.stdout)
        self.assertIn("is shadowed on PATH by", doc_shadowed.stdout)
        self.assertIn("fix:", doc_shadowed.stdout)

        # Doctor reports FAIL when the wrapper is missing.
        wrapper_path.unlink()
        doc_missing = self.run_wrapper("--doctor", status=1)
        self.assertIn("FAIL:", doc_missing.stdout)
        self.assertIn("owner-routed gh wrapper is not installed", doc_missing.stdout)
        self.assertIn("fix:", doc_missing.stdout)

    def test_not_logged_in_skips_cleanly_without_activating_helper(self) -> None:
        self.set_gh_state(tokens={}, active="")
        res = self.run_wrapper(status=0)
        self.assertIn("not logged in", res.stderr)
        self.assertFalse((self.xdg_config / "groundwork" / "github-https.gitconfig").exists())
        self.assert_no_instead_of()

        # Helper must not be active or return quit=1.
        fill = self.credential_fill("jasondockery/some-repo.git")
        self.assertNotIn("told us to quit", fill.stderr)
        self.assertNotIn("quit=1", fill.stdout)

        # Doctor reports FAIL when setup is not active.
        doc = self.run_wrapper("--check", status=1)
        self.assertIn("FAIL:", doc.stdout)

    def test_logged_out_after_previous_setup_deactivates_stale_owned_file(self) -> None:
        # First run: logged in -> activates helper.
        self.set_gh_state(tokens={"jasondockery": "tok-personal-123"}, active="jasondockery")
        self.run_wrapper(status=0)
        owned = self.xdg_config / "groundwork" / "github-https.gitconfig"
        self.assertTrue(owned.exists())

        # Later: account is logged out, setup reruns -> must remove stale owned file so
        # git does not receive quit=1 on existing pushes.
        self.set_gh_state(tokens={}, active="")
        res = self.run_wrapper(status=0)
        self.assertIn("not logged in", res.stderr)
        self.assertFalse(owned.exists())

        fill = self.credential_fill("jasondockery/some-repo.git")
        self.assertNotIn("told us to quit", fill.stderr)
        self.assertNotIn("quit=1", fill.stdout)

    def test_partial_login_activates_only_logged_in_owner(self) -> None:
        self.set_gh_state(tokens={"jasondockery": "tok-personal-123"}, active="jasondockery")
        res = self.run_wrapper(
            "--map", "jasondockery=jasondockery",
            "--map", "work-org=work-acct",
            status=0,
        )
        self.assertIn("skipping work-org=work-acct", res.stderr)
        owned = self.xdg_config / "groundwork" / "github-https.gitconfig"
        content = owned.read_text()
        self.assertIn("jasondockery = jasondockery", content)
        self.assertNotIn("work-org", content)
        self.assert_no_instead_of()

        # Mapped logged-in owner works; unmapped skipped owner does not quit=1.
        fill_personal = self.credential_fill("jasondockery/repo.git")
        self.assertEqual(fill_personal.returncode, 0, fill_personal.stderr)
        self.assertIn("username=jasondockery", fill_personal.stdout)
        fill_work = self.credential_fill("work-org/repo.git")
        self.assertNotIn("told us to quit", fill_work.stderr)

    def test_missing_gh_skips_cleanly_without_aborting(self) -> None:
        isolated_bin = self.root / "no-gh-bin"
        isolated_bin.mkdir()
        for tool in ("bash", "git", "tr", "sed", "dirname", "mkdir", "rm", "env"):
            found = shutil.which(tool)
            self.assertTrue(found, tool)
            (isolated_bin / tool).symlink_to(found)
        env = dict(self.env)
        env.pop("GROUNDWORK_GH", None)
        env["PATH"] = str(isolated_bin)

        res = self.run_wrapper(env=env, status=0)
        self.assertIn("gh not found", res.stderr)
        self.assertFalse((self.xdg_config / "groundwork" / "github-https.gitconfig").exists())

        # Also pin stale-file cleanup (and dangling symlink cleanup) when gh is missing.
        owned = self.xdg_config / "groundwork" / "github-https.gitconfig"
        owned.parent.mkdir(parents=True, exist_ok=True)
        owned.write_text("[ghaccount]\n\tjasondockery = jasondockery\n")
        res_stale = self.run_wrapper(env=env, status=0)
        self.assertIn("removed stale", res_stale.stderr)
        self.assertFalse(owned.exists())

        owned.symlink_to(self.root / "nonexistent-target")
        res_symlink = self.run_wrapper(env=env, status=0)
        self.assertIn("removed stale", res_symlink.stderr)
        self.assertFalse(owned.is_symlink())

    def test_path_lookup_uses_wrapper_dir_anchor_and_fails_closed(self) -> None:
        self.set_gh_state(tokens={"jasondockery": "tok-personal-123"}, active="jasondockery")
        isolated_bin = self.root / "sys-no-gh-bin"
        isolated_bin.mkdir()
        for tool in (
            "bash", "sh", "git", "tr", "sed", "dirname", "mkdir", "rm", "env",
            "dd", "mktemp", "ln", "cmp", "mv", "cat", "chmod", "cp", "grep",
            "cut", "sort", "od", "python3",
        ):
            found = shutil.which(tool)
            self.assertTrue(found, tool)
            (isolated_bin / tool).symlink_to(found)

        wrapper_dir = self.home / ".local" / "bin"
        owned = self.xdg_config / "groundwork" / "github-https.gitconfig"

        # Forward-only PATH scan: gh appearing BEFORE wrapper_dir is ignored (fail closed).
        before_env = dict(self.env)
        before_env.pop("GROUNDWORK_GH", None)
        before_env["PATH"] = f"{self.bin}:{wrapper_dir}:{isolated_bin}"
        res_before = self.run_wrapper(env=before_env, status=0)
        self.assertIn("gh not found", res_before.stderr)
        self.assertFalse(owned.exists())

        # When gh appears AFTER wrapper_dir on PATH, setup passes --after-dir to core
        # and resolves it even before the wrapper has been installed.
        after_env = dict(self.env)
        after_env.pop("GROUNDWORK_GH", None)
        after_env["PATH"] = f"{wrapper_dir}:{self.bin}:{isolated_bin}"
        res_after = self.run_wrapper(env=after_env, status=0)
        self.assertIn("wrote", res_after.stdout)
        self.assertTrue(owned.exists())
        self.assertIn(f"!{self.fake_gh} auth git-credential", owned.read_text())
        self.assertTrue((wrapper_dir / "gh").exists())

    def test_default_rerun_preserves_existing_multi_owner_mappings(self) -> None:
        self.set_gh_state(
            tokens={"jasondockery": "tok-personal-123", "work-acct": "tok-work-456"},
            active="jasondockery",
        )
        self.run_wrapper(
            "--map", "jasondockery=jasondockery",
            "--map", "example-org=work-acct",
            status=0,
        )
        owned = self.xdg_config / "groundwork" / "github-https.gitconfig"
        self.assertIn("example-org = work-acct", owned.read_text())

        # Rerunning with no --map (as bootstrap.sh does) preserves both logged-in mappings.
        rerun = self.run_wrapper(status=0)
        self.assertIn("nothing changed", rerun.stdout)
        content = owned.read_text()
        self.assertIn("jasondockery = jasondockery", content)
        self.assertIn("example-org = work-acct", content)

        # If work-acct later logs out, rerunning with no --map drops work-acct cleanly
        # while keeping jasondockery active.
        self.set_gh_state(tokens={"jasondockery": "tok-personal-123"}, active="jasondockery")
        after_logout = self.run_wrapper(status=0)
        self.assertIn("skipping example-org=work-acct", after_logout.stderr)
        content_after = owned.read_text()
        self.assertIn("jasondockery = jasondockery", content_after)
        self.assertNotIn("example-org", content_after)

    def test_flagless_rerun_preserves_custom_helper(self) -> None:
        self.set_gh_state(tokens={"jasondockery": "tok-personal-123"}, active="jasondockery")
        custom_helper = self.root / "custom-helper.sh"
        shutil.copy2(REPO / "core" / "git-credential" / "owner-credential-helper.sh", custom_helper)
        custom_helper.chmod(0o755)

        self.run_wrapper("--helper", str(custom_helper), status=0)
        owned = self.xdg_config / "groundwork" / "github-https.gitconfig"
        self.assertIn(f"helper = {custom_helper}", owned.read_text())

        rerun = self.run_wrapper(status=0)
        self.assertIn("nothing changed", rerun.stdout)
        self.assertIn(f"helper = {custom_helper}", owned.read_text())

    def test_core_setup_failure_rolls_back_fresh_and_existing_configs(self) -> None:
        self.set_gh_state(tokens={"jasondockery": "tok-personal-123"}, active="jasondockery")
        owned = self.xdg_config / "groundwork" / "github-https.gitconfig"
        broken_helper = self.root / "broken-helper.sh"
        broken_helper.write_text("#!/usr/bin/env bash\nexit 0\n")
        broken_helper.chmod(0o755)

        # 1. Fresh HOME: broken helper fails core verification -> owned file, wrapper, and include.path are rolled back.
        self.run_wrapper("--helper", str(broken_helper), status=1)
        self.assertFalse(owned.exists())
        self.assertFalse((self.home / ".local" / "bin" / "gh").exists())
        includes = subprocess.run(
            ["git", "config", "--global", "--get-all", "include.path"],
            cwd="/",
            env=self.env,
            capture_output=True,
            text=True,
            timeout=10,
        )
        self.assertNotIn(str(owned), includes.stdout)

        # 2. Existing working HOME: broken helper fails core verification -> prior owned file is restored.
        self.run_wrapper(status=0)
        before_bytes = owned.read_bytes()
        self.run_wrapper("--helper", str(broken_helper), status=1)
        self.assertTrue(owned.exists())
        self.assertEqual(owned.read_bytes(), before_bytes)
        fill = self.credential_fill("jasondockery/demo.git")
        self.assertEqual(fill.returncode, 0, fill.stderr)
        self.assertIn("username=jasondockery", fill.stdout)

        # 3. Lock contention: wrapper must NOT roll back or delete owned_file when lock is held.
        lock_file = Path(f"{owned}.lock")
        lock_file.write_text("other-process")
        try:
            lock_res = self.run_wrapper(status=1)
            self.assertIn(".lock exists:", lock_res.stderr)
            self.assertTrue(owned.exists())
            self.assertEqual(owned.read_bytes(), before_bytes)
        finally:
            lock_file.unlink(missing_ok=True)

        # 4. Shadowed ~/.gitconfig.local on fresh HOME -> rolls back owned file so logout does not quit=1.
        owned.unlink()
        subprocess.run(
            ["git", "config", "--global", "--unset-all", "include.path"],
            cwd="/",
            env=self.env,
            check=True,
        )
        local_cfg = self.home / ".gitconfig.local"
        local_cfg.write_text('[credential "https://github.com"]\n\thelper = store\n')
        (self.home / ".gitconfig").write_text(
            f"[include]\n\tpath = {owned}\n[include]\n\tpath = {local_cfg}\n"
        )
        shadow_res = self.run_wrapper(status=1)
        self.assertIn("shadows", shadow_res.stderr)
        self.assertFalse(owned.exists())

    def test_bootstrap_wires_setup_github_https_without_aborting(self) -> None:
        scripts = self.root / "scripts"
        scripts.mkdir()
        bootstrap_copy = scripts / "bootstrap.sh"
        bootstrap_copy.write_text(
            (REPO / "bootstrap.sh").read_text().replace("/usr/share/omarchy", str(self.root / "no-omarchy"))
        )
        marker = self.root / "github-https-ran"
        (scripts / "setup-github-https.sh").write_text(
            f'#!/usr/bin/env bash\ntouch "{marker}"\nexit "${{FAKE_SETUP_EXIT:-0}}"\n'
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
        # --prepare-only must not run setup-github-https.sh
        prep = subprocess.run([BASH, str(bootstrap_copy), "--prepare-only"], env=base_env, capture_output=True, text=True, timeout=10)
        self.assertEqual(prep.returncode, 0, prep.stderr)
        self.assertFalse(marker.exists())

        # Normal apply runs setup-github-https.sh and does not abort even if it exits non-zero.
        apply_env = dict(base_env, GROUNDWORK_ENGINE_DIR=str(self.root / "engine-apply"), FAKE_SETUP_EXIT="1")
        applied = subprocess.run([BASH, str(bootstrap_copy)], env=apply_env, capture_output=True, text=True, timeout=10)
        self.assertEqual(applied.returncode, 0, applied.stderr)
        self.assertTrue(marker.exists())
        self.assertIn("Warning: GitHub HTTPS credential setup did not complete", applied.stderr)


if __name__ == "__main__":
    unittest.main()
