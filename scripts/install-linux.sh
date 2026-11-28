#!/usr/bin/env bash
# Per-user installation on Ubuntu 26.04 LTS. No root application process.
set -euo pipefail
if [[ "$(uname -s)" != Linux ]]; then echo 'Run this installer on Linux.' >&2; exit 1; fi
project_dir="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)"
install_dir="$HOME/.local/share/duck-hunt"
config_dir="$HOME/.config/duck-hunt"
camera_backend="${1:-opencv}"
case "$camera_backend" in opencv|picamera2|mock) ;; *) echo 'Use opencv, picamera2 or mock.' >&2; exit 1;; esac
/usr/bin/python3 -c 'import cv2, numpy' || { echo 'Install python3-opencv python3-numpy first (see README).' >&2; exit 1; }
if [[ "$camera_backend" == picamera2 ]]; then /usr/bin/python3 -c 'import picamera2'; fi
if [[ ! -x "$project_dir/.tools/godot" ]] || ! "$project_dir/.tools/godot" --headless --version >/dev/null 2>&1; then
  /usr/bin/python3 "$project_dir/scripts/download_godot.py"
fi
mkdir -p "$install_dir" "$config_dir" "$HOME/.local/bin" "$HOME/.config/autostart" "$HOME/.local/share/applications"
for item in project.godot scenes scripts bridge assets; do cp -R "$project_dir/$item" "$install_dir/"; done
mkdir -p "$install_dir/.tools"
cp -L "$project_dir/.tools/godot" "$install_dir/.tools/godot"
chmod +x "$install_dir/.tools/godot" "$install_dir/scripts/run.sh"
/usr/bin/python3 -m venv --system-site-packages "$install_dir/.venv"
"$install_dir/.venv/bin/python" -m pip install 'bleak>=1.0,<4'
"$install_dir/.tools/godot" --headless --path "$install_dir" --editor --import
configure_args=()
if (( $# > 0 )); then configure_args+=(--backend "$camera_backend"); fi
/usr/bin/python3 "$install_dir/scripts/configure_bridge.py" "$config_dir/bridge.json" \
  "$install_dir/bridge/config.example.json" "${configure_args[@]}"
INSTALL_DIR="$install_dir" /usr/bin/python3 - <<'SETUP'
import os
import subprocess
from pathlib import Path
installation = Path(os.environ['INSTALL_DIR'])
launcher = installation / 'launch.sh'
launcher.write_text("""#!/usr/bin/env bash
set -euo pipefail
install_dir="$(dirname -- "$(readlink -f -- "${BASH_SOURCE[0]}")")"
mkdir -p "$HOME/.local/state/duck-hunt"
"$install_dir/.venv/bin/python" "$install_dir/bridge/bridge.py" >"$HOME/.local/state/duck-hunt/bridge.log" 2>&1 &
bridge_pid=$!
cleanup() { kill "$bridge_pid" 2>/dev/null || true; }
trap cleanup EXIT INT TERM
"$install_dir/.tools/godot" --path "$install_dir" --fullscreen
""")
launcher.chmod(0o755)
quoted = str(launcher).replace('\\', '\\\\').replace('"', '\\"').replace('$', '\\$').replace('`', '\\`')
icon = installation / 'assets' / 'duck-hunt-icon.svg'
entry = '[Desktop Entry]\nType=Application\nName=Wetland Hunt\nComment=Original mouse and lightgun duck shooting game\nExec="' + quoted + '"\nIcon=' + str(icon) + '\nTerminal=false\nCategories=Game;\nStartupWMClass=Godot Engine\nX-GNOME-Autostart-enabled=true\n'
for directory in (Path.home()/'.config/autostart', Path.home()/'.local/share/applications'):
    (directory/'duck-hunt.desktop').write_text(entry)
desktop = Path.home()/'.local/share/applications/duck-hunt.desktop'
desktop_dir = Path.home()/'Desktop'
desktop_dir.mkdir(exist_ok=True)
desktop_shortcut = desktop_dir/'Wetland Hunt.desktop'
desktop_shortcut.write_text(desktop.read_text())
desktop_shortcut.chmod(0o755)
subprocess.run(["gio", "set", str(desktop_shortcut), "metadata::trusted", "true"],
               check=False, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
command = Path.home()/'.local/bin/duck-hunt'
if command.is_symlink(): command.unlink()
command.symlink_to(launcher)
SETUP
echo "Installed in $install_dir. Launch with $HOME/.local/bin/duck-hunt."
echo 'Autostart runs at graphical login; enable Ubuntu automatic login for boot-to-game.'
