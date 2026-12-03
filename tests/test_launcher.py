import os
import shutil
import subprocess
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
