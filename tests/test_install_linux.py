import os
from pathlib import Path
import subprocess
import sys
import tempfile
import unittest


ROOT = Path(__file__).resolve().parents[1]


class InstallerLauncherTests(unittest.TestCase):
    def setUp(self):
        self.folder = tempfile.TemporaryDirectory()
        self.addCleanup(self.folder.cleanup)
        self.home = Path(self.folder.name)
        self.installation = self.home / ".local/share/duck-hunt"
        self.installation.mkdir(parents=True)
        (self.home / ".local/bin").mkdir(parents=True)
        self.autostart = self.home / ".config/autostart/duck-hunt.desktop"
        self.application = self.home / ".local/share/applications/duck-hunt.desktop"
        script = (ROOT / "scripts/install-linux.sh").read_text()
        self.setup_script = script.split("<<'SETUP'\n", 1)[1].split("\nSETUP\n", 1)[0]

    def run_setup(self):
        env = os.environ.copy()
        env.update(HOME=str(self.home), INSTALL_DIR=str(self.installation))
        return subprocess.run(
            [sys.executable, "-c", "import subprocess\nsubprocess.run = lambda *a, **k: None\n" + self.setup_script],
            env=env, capture_output=True, text=True, check=True,
        )

    def test_creates_only_desktop_shortcut(self):
        self.run_setup()
        shortcut = self.home / "Desktop/Duck Hunt.desktop"
        self.assertIn(f'Exec="{self.installation}/launch.sh"', shortcut.read_text())
        self.assertTrue(os.access(shortcut, os.X_OK))
        self.assertFalse(self.autostart.exists())
        self.assertFalse(self.application.exists())
        self.assertEqual((self.home / ".local/bin/duck-hunt").resolve(), self.installation / "launch.sh")

    def test_removes_legacy_entries_on_reinstall(self):
        self.run_setup()
        legacy_entry = (self.home / "Desktop/Duck Hunt.desktop").read_text() + "X-GNOME-Autostart-enabled=true\n"
        for path in (self.autostart, self.application):
            path.parent.mkdir(parents=True, exist_ok=True)
            path.write_text(legacy_entry)
        self.run_setup()
        self.assertFalse(self.autostart.exists())
        self.assertFalse(self.application.exists())
        self.assertTrue((self.home / "Desktop/Duck Hunt.desktop").exists())

    def test_preserves_and_warns_about_custom_autostart(self):
        self.autostart.parent.mkdir(parents=True)
        self.autostart.write_text("custom entry\n")
        result = self.run_setup()
        self.assertEqual(self.autostart.read_text(), "custom entry\n")
        self.assertIn("Custom autostart entry left unchanged", result.stderr)


if __name__ == "__main__":
    unittest.main()
