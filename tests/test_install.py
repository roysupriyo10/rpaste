import os
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile
import unittest

REPO = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(REPO))

from rpaste_common import load_agents

DROPIN = "sshd_config.d/50-rpaste.conf"
DECLARED = "modules core ssh shell tmux\nagents claude codex agy\n"


class InstallTests(unittest.TestCase):
    """Runs install.sh with a temporary home, SSH directory and system tools."""

    def setUp(self):
        self.directory = tempfile.TemporaryDirectory(prefix="rpaste-install-test-")
        self.root = Path(self.directory.name).resolve()
        self.addCleanup(self.directory.cleanup)
        self.home = self.root / "home"
        self.home.mkdir()
        self.config = self.root / "rpaste.conf"
        self.config.write_text(DECLARED)
        self.ssh = self.root / "ssh"
        (self.ssh / "sshd_config.d").mkdir(parents=True)
        (self.ssh / "sshd_config").write_text(
            f"Include {self.ssh}/sshd_config.d/*.conf\n"
        )
        (self.ssh / "ssh_host_ed25519_key").touch()
        self.calls = self.root / "calls"
        self.binaries = self.root / "bin"
        self.binaries.mkdir()
        programs = {
            # Runs the command as this user, so nothing here needs root.
            "sudo": 'while [ "$1" = -n ]; do shift; done\nexec "$@"\n',
            "install": 'shift 6\nexec /bin/cp "$@"\n',
            "sshd": 'exit "${SSHD_EXIT:-0}"\n',
            "systemctl": f'echo "systemctl $*" >> "{self.calls}"\n',
            # No running tmux server is ever touched.
            "tmux": "exit 1\n",
        }
        for manager in ("pacman", "dnf", "brew", "yay"):
            programs[manager] = f'echo "{manager} $*" >> "{self.calls}"\nexit 1\n'
        for name, body in programs.items():
            self.program(name, body)
        self.env = os.environ.copy()
        for key in ("WAYLAND_DISPLAY", "DISPLAY", "XDG_CONFIG_HOME", "TMUX", "RPASTE_SKIP"):
            self.env.pop(key, None)
        self.env.update(
            HOME=str(self.home),
            SHELL="/bin/zsh",
            PATH=str(self.binaries) + os.pathsep + self.env["PATH"],
            XDG_STATE_HOME=str(self.root / "state"),
            RPASTE_ETC_SSH=str(self.ssh),
        )

    def program(self, name, body):
        path = self.binaries / name
        path.write_text("#!/bin/sh\n" + body)
        path.chmod(0o700)

    def run_install(self, *arguments, **environment):
        return subprocess.run(
            ["/bin/bash", str(REPO / "install.sh"), "--config", str(self.config), *arguments],
            env={**self.env, **environment},
            capture_output=True,
            text=True,
        )

    def call(self, function, *arguments):
        script = 'source "$1"; shift; "$@"'
        return subprocess.run(
            ["/bin/bash", "-c", script, "test", str(REPO / "install.sh"), function, *arguments],
            env=self.env,
            capture_output=True,
            text=True,
        )

    def add_hooks(self):
        (self.home / ".zshrc").write_text(". ~/.config/rpaste/shell.sh\n")
        (self.home / ".tmux.conf").write_text(
            "source-file -q ~/.config/rpaste/tmux.conf\n"
        )

    def snapshot(self):
        return sorted(
            (str(path), os.readlink(path) if path.is_symlink() else path.stat().st_mtime_ns)
            for path in self.root.rglob("*")
            if path != self.calls
        )

    def test_check_reports_problems_and_changes_nothing(self):
        before = self.snapshot()
        result = self.run_install("--check")
        self.assertEqual(result.returncode, 1, result.stdout)
        self.assertIn("MISSING  SSH server setting", result.stderr)
        self.assertIn("MISSING  not loaded; add to", result.stderr)
        self.assertEqual(self.snapshot(), before)
        self.assertFalse(self.calls.exists())

    def test_install_sets_up_what_is_declared_and_can_be_repeated(self):
        self.add_hooks()
        result = self.run_install()
        self.assertEqual(result.returncode, 0, result.stderr)
        for source, target in {
            "rpaste": ".local/bin/rpaste",
            "modules/ssh/ssh": ".local/bin/ssh",
            "modules/ssh/rssh": ".local/bin/rssh",
            "modules/tmux/tmux.conf": ".config/rpaste/tmux.conf",
            "modules/shell/shell.sh": ".config/rpaste/shell.sh",
            "agents/claude.conf": ".config/rpaste/agents/claude.conf",
            "agents/agy.conf": ".config/rpaste/agents/agy.conf",
        }.items():
            self.assertEqual(os.readlink(self.home / target), str(REPO / source))
        # kitty was not declared.
        self.assertFalse((self.home / ".config/rpaste/kitty.sh").exists())
        self.assertIn("AcceptEnv RPASTE_SOCKET", (self.ssh / DROPIN).read_text())
        before = self.snapshot()
        self.assertEqual(self.run_install().returncode, 0)
        self.assertEqual(self.run_install("--check").returncode, 0)
        self.assertEqual(self.snapshot(), before)

    def test_agents_no_longer_declared_are_turned_off_but_own_files_stay(self):
        self.add_hooks()
        self.assertEqual(self.run_install().returncode, 0)
        own = self.home / ".config/rpaste/agents/kiro.conf"
        own.write_text("delivery = path\n")
        self.config.write_text("modules core ssh shell tmux\nagents claude codex\n")
        check = self.run_install("--check")
        self.assertEqual(check.returncode, 1)
        self.assertIn("agy is still on but no longer declared", check.stderr)
        result = self.run_install()
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertFalse((self.home / ".config/rpaste/agents/agy.conf").exists())
        self.assertTrue((self.home / ".config/rpaste/agents/claude.conf").is_symlink())
        self.assertEqual(own.read_text(), "delivery = path\n")
        self.assertIn("kiro: your own agent file", result.stdout)

    def test_unknown_names_are_reported(self):
        self.add_hooks()
        self.config.write_text("modules core nope\nagents claude kiro\n")
        result = self.run_install("--check")
        self.assertEqual(result.returncode, 1)
        self.assertIn("there is no module named nope", result.stderr)
        self.assertIn("there is no agent file agents/kiro.conf", result.stderr)

    def test_skipped_and_unfitting_modules_are_left_out(self):
        self.add_hooks()
        self.config.write_text(
            "modules core shell tmux native-linux native-macos\nagents claude\n"
        )
        native = "native-macos" if sys.platform == "darwin" else "native-linux"
        result = self.run_install("--list", "--skip", "tmux")
        self.assertEqual(result.returncode, 0, result.stderr)
        lines = {line.split()[0]: line for line in result.stdout.splitlines()[1:]}
        self.assertIn("off: skipped", lines["tmux"])
        self.assertIn(" on ", lines[native] + " ")
        path_only = self.run_install("--list", "--path-only")
        path_only_lines = {line.split()[0]: line for line in path_only.stdout.splitlines()[1:]}
        self.assertIn("off: skipped", path_only_lines[native])
        self.assertIn("off: not declared", lines["ssh"])
        other = "Linux" if sys.platform == "darwin" else "Darwin"
        unfitting = "native-linux" if sys.platform == "darwin" else "native-macos"
        self.assertIn(f"off: only for {other}", lines[unfitting])
        self.assertIn(" on ", lines["shell"] + " ")
        self.run_install("--skip", "tmux", "--path-only")
        self.assertFalse((self.home / ".config/rpaste/tmux.conf").exists())
        self.assertTrue((self.home / ".config/rpaste/shell.sh").is_symlink())

    def test_deps_names_the_packages_for_this_package_manager(self):
        result = self.run_install("--deps")
        self.assertEqual(result.returncode, 0, result.stderr)
        manager = "brew" if sys.platform == "darwin" else "pacman"
        self.assertIn(f"using {manager}", result.stdout)
        self.assertRegex(result.stdout, r"\n  python +python +(installed|missing)")

    def test_links_from_the_old_setup_are_replaced(self):
        self.add_hooks()
        binaries = self.home / ".local/bin"
        binaries.mkdir(parents=True)
        (binaries / "ssh").symlink_to(self.root / "dotfiles/.local/bin/ssh")
        self.assertEqual(self.run_install().returncode, 0)
        self.assertEqual(os.readlink(binaries / "ssh"), str(REPO / "modules/ssh/ssh"))

    def test_a_separate_file_is_reported_and_never_replaced(self):
        self.add_hooks()
        binaries = self.home / ".local/bin"
        binaries.mkdir(parents=True)
        (binaries / "ssh").write_text("mine")
        result = self.run_install()
        self.assertEqual(result.returncode, 1)
        self.assertIn("is a separate file", result.stderr)
        self.assertEqual((binaries / "ssh").read_text(), "mine")

    def test_rejected_server_setting_is_undone(self):
        self.add_hooks()
        # Reject the configuration only once the new file is in place.
        self.program("sshd", f'grep -qs RPASTE_SOCKET "{self.ssh / DROPIN}" && exit 1\nexit 0\n')
        for previous in (None, "# previous version\n"):
            with self.subTest(previous=previous):
                if previous:
                    (self.ssh / DROPIN).write_text(previous)
                result = self.run_install()
                self.assertEqual(result.returncode, 1)
                self.assertIn("undoing it", result.stderr)
                if previous:
                    self.assertEqual((self.ssh / DROPIN).read_text(), previous)
                else:
                    self.assertFalse((self.ssh / DROPIN).exists())

    def test_already_broken_server_is_left_alone(self):
        self.add_hooks()
        result = self.run_install(SSHD_EXIT="1")
        self.assertEqual(result.returncode, 1)
        self.assertFalse((self.ssh / DROPIN).exists())

    def test_machine_without_a_server_needs_no_setting(self):
        self.add_hooks()
        (self.ssh / "ssh_host_ed25519_key").unlink()
        result = self.run_install()
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertFalse((self.ssh / DROPIN).exists())

    def test_package_names_follow_the_package_manager(self):
        for dependency, expected in {
            "xvfb": ["xorg-server-xvfb", "xorg-x11-server-Xvfb", "xorg-server"],
            "python": ["python", "python3", "python"],
            "ssh": ["openssh", "openssh-clients"],
            "clang": [],
        }.items():
            with self.subTest(dependency=dependency):
                packages = [
                    self.call("dep_package", dependency, manager).stdout.strip()
                    for manager in ("pacman", "dnf", "brew")
                ]
                self.assertEqual([p for p in packages if p], expected)

    def test_dependency_labels_are_complete(self):
        for dependency, label in {
            "python": "Python 3.9 or newer",
            "ssh": "OpenSSH client",
            "tmux": "tmux",
            "clang": "Apple command-line tools (run: xcode-select --install)",
        }.items():
            with self.subTest(dependency=dependency):
                self.assertEqual(self.call("dep_label", dependency).stdout, label)

    def test_failed_package_install_is_reported(self):
        # Every package manager in this environment fails.
        script = (
            'source "$1"; dep_present() { return 1; }; '
            "install_dep xclip && echo installed || echo failed"
        )
        result = subprocess.run(
            ["/bin/bash", "-c", script, "test", str(REPO / "install.sh")],
            env=self.env,
            capture_output=True,
            text=True,
        )
        self.assertEqual(result.stdout.splitlines()[-1], "failed", result.stderr)
        expected = "brew install" if sys.platform == "darwin" else "pacman -S"
        self.assertIn(expected, self.calls.read_text())

    def test_every_module_loads_and_names_known_dependencies(self):
        for module in sorted(path.name for path in (REPO / "modules").iterdir()):
            with self.subTest(module=module):
                script = (
                    'source "$1"; load_module "$2"; [ -n "$DESCRIPTION" ] || exit 3; '
                    'for d in $NEEDS; do dep_known "$d" || exit 4; done; '
                    'for p in $LINKS; do [ -e "$ROOT/${p%%=*}" ] || exit 5; done'
                )
                result = subprocess.run(
                    ["/bin/bash", "-c", script, "test", str(REPO / "install.sh"), module],
                    env=self.env,
                    capture_output=True,
                    text=True,
                )
                self.assertEqual(result.returncode, 0, result.stderr)

    def test_hooks_load_in_each_shell_and_in_tmux(self):
        binaries = self.home / ".local/bin"
        binaries.mkdir(parents=True)
        (binaries / "ssh").symlink_to(REPO / "modules/ssh/ssh")
        config = self.home / ".config/rpaste"
        config.mkdir(parents=True)
        for with_kitty in (False, True):
            if with_kitty:
                (config / "kitty.sh").symlink_to(REPO / "modules/kitty/kitty.sh")
            for shell in ("bash", "zsh"):
                if not shutil.which(shell):
                    continue
                with self.subTest(shell=shell, kitty=with_kitty):
                    result = subprocess.run(
                        [shell, "-c", '. "$0"; type ssh; type kssh', str(REPO / "modules/shell/shell.sh")],
                        env=self.env,
                        capture_output=True,
                        text=True,
                    )
                    self.assertIn("function", result.stdout.split("\n")[0])
                    self.assertEqual("kssh" in result.stdout and result.returncode == 0, with_kitty)
        tmux = shutil.which("tmux", path=os.environ["PATH"])
        if tmux:
            name = "rpaste-hooks-" + self.root.name[-8:]
            env = {**self.env, "PATH": os.environ["PATH"]}
            command = [tmux, "-L", name, "-f", str(REPO / "modules/tmux/tmux.conf")]
            try:
                subprocess.run(command + ["new-session", "-d", "sleep 30"], env=env, check=True)
                keys = subprocess.check_output(command + ["list-keys"], env=env, text=True)
                self.assertEqual(keys.count("rpaste tmux-paste"), 3)
                variables = subprocess.check_output(
                    command + ["show", "-g", "update-environment"], env=env, text=True
                )
                self.assertIn("RPASTE_SOCKET", variables)
            finally:
                subprocess.run(command + ["kill-server"], env=env, capture_output=True)


class AgentFileTests(unittest.TestCase):
    def write(self, text):
        directory = tempfile.TemporaryDirectory(prefix="rpaste-agents-test-")
        self.addCleanup(directory.cleanup)
        (Path(directory.name) / "example.conf").write_text(text)
        return directory.name

    def test_shipped_agents(self):
        agents = load_agents(REPO / "agents")
        self.assertEqual(sorted(agents), ["agy", "claude", "codex"])
        self.assertEqual(agents["agy"]["delivery"], "clipboard")
        self.assertEqual(agents["agy"]["path_format"], "mention")
        self.assertEqual(agents["claude"]["path_format"], "quoted")

    def test_settings_default_to_path_delivery(self):
        agents = load_agents(self.write("# nothing special\n"))
        self.assertEqual(
            agents["example"],
            {"delivery": "path", "path_format": "quoted", "hide_ssh": "no"},
        )

    def test_unknown_settings_and_values_are_rejected(self):
        for text in ("delivery = fax\n", "colour = red\n", "hide_ssh\n"):
            with self.subTest(text=text), self.assertRaisesRegex(ValueError, "example.conf:1"):
                load_agents(self.write(text))


if __name__ == "__main__":
    unittest.main()
