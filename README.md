# Duck Hunt

An original, Duck Hunt-inspired arcade game for Godot 4. Hunt unpredictable
waves of ducks with a mouse or calibrated laser lightgun, and
meet the growing hit requirement to advance. The scenery and animated birds
use generated photorealistic artwork; this project is not a ROM or an
asset-for-asset recreation.

## Play

Mouse input works without the camera bridge:

```sh
python3 scripts/download_godot.py
.tools/godot --headless --path . --editor --import
bash scripts/run.sh
```

* Left click: shoot.
* Escape: pause/resume or return to menu.
* F11: fullscreen/windowed.
* Each wave has one or two ducks and three shots. Escaped and hit ducks both
  count as resolved; shots are available once a duck is flying.
* Ten ducks make a round. Round 1 requires six hits; the requirement rises by
  one every two rounds and caps at ten.
* Ducks move faster and remain airborne for less time in later rounds.
* Ducks take off from behind the reeds at random times and in independently
  random directions.
* Score depends on duck color and round. Clearing adds a round bonus; hitting
  every duck adds a flawless bonus.
* Three misses do not immediately end a run. The threshold is checked only
  after all ten ducks have resolved.

## Mouse and simulated lightgun

Choose **Mouse** or **Lightgun** from the menu. For a no-hardware camera test:

```sh
python3 -m venv .venv
.venv/bin/python -m pip install -r bridge/requirements.txt
.venv/bin/python bridge/bridge.py --mock
```

Start Godot separately. In **Calibration**, click each yellow target in the
camera preview. For edge targets click the screen's outer edge; for interior
targets click the center. Save all nine points, then use **Check Accuracy** to
compare fresh mouse clicks against the saved and four-corner mappings.
Use **Test Calibration** to see a blue circle at the detected laser position
against a black display; press Escape or click to return. Select Lightgun, place the mouse
where a shot should land and press F8. The mock camera, detector, normalized
mapping and UDP protocol then drive the real lightgun path.

The bridge requests a 30 ms black display after a trigger, allowing the camera
to capture the red laser against a controlled background. A shot result uses
the same normalized coordinates as mouse aiming and menus support lightgun
activation.

## Linux installation

Targets are Ubuntu Desktop 26.04 on x86_64 and Raspberry Pi 5, using the
Compatibility renderer. Install system prerequisites and run the per-user
installer:

```sh
sudo apt update
sudo apt install python3-venv python3-opencv python3-numpy bluez libgl1 libegl1 \
  libx11-6 libxcursor1 libxinerama1 libxrandr2 libxi6 libasound2t64 libpulse0
# Pi CSI camera:
sudo apt install python3-picamera2 rpicam-apps

bash scripts/install-linux.sh opencv
# or: bash scripts/install-linux.sh picamera2
```

The installer places the game under `~/.local/share/duck-hunt`, configuration
under `~/.config/duck-hunt`, and logs under `~/.local/state/duck-hunt`. Launch
with the desktop shortcut or `~/.local/bin/duck-hunt`.
The installed launcher stops and waits for its own bridge when the game exits.
Both games use the same local ports and camera, so do not run them concurrently;
stop any manually started bridge before launching either game.

See [camera setup](docs/camera.md), [BLE protocol](docs/protocol.md) and
[validation status](docs/validation.md) for hardware and testing details.

## Hardware bridge

The included ESP32 gun firmware advertises `Gunslinger-ESP32`; the compatible
lightgun bridge protocol was deliberately retained so one calibrated gun can
be reused across games. The Python bridge accepts BLE triggers, captures the
laser point, applies a stored perspective transform, and sends one UDP shot
result to Godot.

The HTTP and UDP endpoints bind to `127.0.0.1` only:

* UDP 4242: bridge status/shot events
* UDP 4243: mock trigger commands
* HTTP 4244: frames, calibration, detector settings and black-screen capture

Laser class, exposure, wiring and projection safety still require validation
with the actual hardware. Use a rated laser module and follow the wiring
warnings in the protocol document.

## Verification

```sh
.venv/bin/python -m unittest discover -s tests -p 'test_*.py' -v
.tools/godot --headless --path . --editor --import
.tools/godot --headless --path . --script tests/game_rules.gd
.tools/godot --headless --path . --script tests/menu_quit.gd
.tools/godot --headless --path . --script tests/bridge_disconnect.gd
```

High scores and the selected input mode use Godot's `user://` storage, normally
`~/.local/share/godot/app_userdata/Duck Hunt/` on Linux.
