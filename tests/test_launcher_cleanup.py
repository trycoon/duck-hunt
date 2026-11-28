import os
from pathlib import Path
import subprocess
import sys
import tempfile
import unittest


ROOT = Path(__file__).resolve().parents[1]


class LauncherCleanupTests(unittest.TestCase):
    def test_waits_for_its_bridge_to_stop(self):
        with tempfile.TemporaryDirectory() as folder:
            home = Path(folder)
            installation = home / ".local/share" / ROOT.name
            for directory in (installation / ".venv/bin", installation / ".tools",
                              home / ".local/bin", home / ".local/share/applications",
                              home / ".config/autostart"):
                directory.mkdir(parents=True, exist_ok=True)
            bridge = installation / ".venv/bin/python"
            bridge.write_text(
                "#!/usr/bin/env bash\n"
                "trap 'sleep .2; touch \"$HOME/stopped\"; exit' TERM\n"
                "touch \"$HOME/ready\"\n"
                "while :; do sleep .05; done\n"
            )
            bridge.chmod(0o755)
            godot = installation / ".tools/godot"
            godot.write_text("#!/usr/bin/env bash\nwhile [ ! -e \"$HOME/ready\" ]; do sleep .05; done\n")
            godot.chmod(0o755)
            script = (ROOT / "scripts/install-linux.sh").read_text()
            setup = script.split("<<'SETUP'\n", 1)[1].split("\nSETUP\n", 1)[0]
            env = os.environ.copy()
            env.update(HOME=str(home), INSTALL_DIR=str(installation))
            subprocess.run(
                [sys.executable, "-c", "import subprocess\nsubprocess.run = lambda *a, **k: None\n" + setup],
                env=env, capture_output=True, text=True, check=True,
            )
            subprocess.run([str(installation / "launch.sh")], env=env, check=True, timeout=5)
            self.assertTrue((home / "stopped").exists(), "launcher exited before bridge cleanup finished")


if __name__ == "__main__":
    unittest.main()
