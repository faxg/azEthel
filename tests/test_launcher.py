import json
import os
import shutil
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path


@unittest.skipUnless(os.name == "posix" and shutil.which("bash"), "Linux/macOS Bash is required")
class LauncherTests(unittest.TestCase):
    def setUp(self):
        temporary = tempfile.TemporaryDirectory(prefix="azethel launcher ")
        self.addCleanup(temporary.cleanup)
        self.root = Path(temporary.name)
        shutil.copy2(Path(__file__).resolve().parents[1] / "azethel", self.root / "azethel")
        host_python = self.root / ".venv" / "bin" / "python"
        host_python.parent.mkdir(parents=True)
        host_python.write_text("#!/usr/bin/env bash\nprintf 'host environment\\n'\n", encoding="utf-8")
        host_python.chmod(0o755)

    def launch(self, interpreter=None):
        environment = {**os.environ}
        environment.pop("AZETHEL_PYTHON", None)
        if interpreter is not None:
            environment["AZETHEL_PYTHON"] = str(interpreter)
        return subprocess.run(
            ["bash", str(self.root / "azethel"), "az", "account", "show"],
            env=environment, capture_output=True, text=True, check=False,
        )

    def test_explicit_interpreter_bypasses_host_venv_and_preserves_arguments(self):
        interpreter = self.root / "container python"
        interpreter.write_text(
            '#!/usr/bin/env bash\nprintf "%s\\n" "$PWD" "$@"\n', encoding="utf-8",
        )
        interpreter.chmod(0o755)
        result = self.launch(interpreter)
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(
            result.stdout.splitlines(), [str(self.root), "-m", "azethel", "az", "account", "show"],
        )

    def test_invalid_explicit_interpreter_fails_without_using_host_venv(self):
        result = self.launch(self.root / "missing python")
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("AZETHEL_PYTHON is not executable", result.stderr)
        self.assertEqual(result.stdout, "")

    def test_without_explicit_interpreter_uses_checkout_venv(self):
        result = self.launch()
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(result.stdout, "host environment\n")


@unittest.skipUnless(os.name == "posix" and shutil.which("bash"), "Linux/macOS Bash is required")
class ContainerSetupTests(unittest.TestCase):
    def setUp(self):
        temporary = tempfile.TemporaryDirectory(prefix="azethel setup ")
        self.addCleanup(temporary.cleanup)
        self.directory = Path(temporary.name)
        self.bin = self.directory / "bin"
        self.bin.mkdir()
        self.log = self.directory / "commands.jsonl"
        fake = self.bin / "python3.12"
        fake.write_text(
            f"#!{sys.executable}\n"
            "import json, os, shutil, sys\n"
            "from pathlib import Path\n"
            "args = sys.argv[1:]\n"
            "with open(os.environ['AZETHEL_TEST_LOG'], 'a') as log:\n"
            "    log.write(json.dumps([Path(sys.argv[0]).name, *args]) + '\\n')\n"
            "if args[:2] == ['-m', 'venv']:\n"
            "    target = Path(args[2]) / 'bin' / 'python'\n"
            "    target.parent.mkdir(parents=True, exist_ok=True)\n"
            "    shutil.copy2(sys.argv[0], target)\n"
            "elif args[:3] == ['-m', 'pip', 'install'] and os.environ.get('AZETHEL_TEST_FAIL'):\n"
            "    print('Dependency installation failed', file=sys.stderr)\n"
            "    sys.exit(23)\n",
            encoding="utf-8",
        )
        fake.chmod(0o755)
        self.root = Path(__file__).resolve().parents[1]
        self.interpreter = self.directory / "container venv" / "bin" / "python"

    def run_hook(self, fail=False):
        config = json.loads((self.root / ".devcontainer" / "devcontainer.json").read_text(encoding="utf-8"))
        environment = {
            **os.environ,
            "PATH": str(self.bin) + os.pathsep + os.environ.get("PATH", ""),
            "AZETHEL_PYTHON": str(self.interpreter),
            "AZETHEL_TEST_LOG": str(self.log),
            "AZETHEL_TEST_FAIL": "1" if fail else "",
        }
        result = subprocess.run(
            config["postCreateCommand"],
            cwd=self.root, env=environment, capture_output=True, text=True, check=False,
        )
        commands = [json.loads(line) for line in self.log.read_text(encoding="utf-8").splitlines()]
        return result, commands

    def test_create_hook_sets_up_the_container_environment_and_checks_cli_help(self):
        result, commands = self.run_hook()
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(commands[0], ["python3.12", "-m", "venv", str(self.interpreter.parent.parent)])
        self.assertIn([
            "python", "-m", "pip", "install", "--requirement",
            str(self.root / "requirements.lock"), "--editable", str(self.root),
        ], commands)
        self.assertEqual(commands[-2:], [
            ["python", "-m", "pip", "check"],
            ["python", "-m", "azethel", "--help"],
        ])

    def test_create_hook_reports_installation_failure_without_continuing(self):
        result, commands = self.run_hook(fail=True)
        self.assertEqual(result.returncode, 23)
        self.assertIn("Dependency installation failed", result.stderr)
        self.assertEqual(len(commands), 2)
