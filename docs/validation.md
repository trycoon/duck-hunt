# Duck Hunt validation

The automated suite verifies:

* One- or two-duck waves with randomized, staggered launches and ten ducks per round
* Three shots per wave and no firing before launch or after exhaustion
* Increasing and capped round hit requirements
* Duck speed/flight limits, escaping, scoring and flawless bonuses
* Threshold evaluation only after the round's ten ducks resolve
* Score and input-mode persistence
* Camera preview, nine-point calibration, mouse-based accuracy checks, legacy
  four-corner mapping and black-screen calibration test detection
* Compact laser-cluster selection with competing red regions
* Mock laser menu activation and a hit on a moving duck
* Duplicate lightgun results and bridge disconnection handling
* Detector thresholds, perspective mapping and calibration persistence

Run the tests with:

```sh
.venv/bin/python -m unittest discover -s tests -p 'test_*.py' -v
.tools/godot --headless --path . --script tests/game_rules.gd
.tools/godot --headless --path . --script tests/menu_quit.gd
.tools/godot --headless --path . --script tests/bridge_disconnect.gd
bash -n scripts/run.sh scripts/install-linux.sh
.venv/bin/python -m compileall -q bridge scripts tests
```

The Python suite starts the real mock-camera bridge and, when `.tools/godot`
or `GODOT_BIN` is present, runs Godot through the complete HTTP/OpenCV/UDP
lightgun path. Persistence tests use `.tools/test-state` and do not overwrite
normal user data.

Not yet validated on physical hardware:

* Ubuntu installation and desktop shortcut
* USB/CSI camera exposure and focus
* Real projector/camera/laser alignment
* ESP32 BLE behavior and timing
* Raspberry Pi 5 frame rate and latency
* Linux x86_64/ARM64 export templates

Before hardware acceptance, test all projected corners and center, tune laser
thresholds, measure BLE-to-shot latency, and verify the 60 FPS target. The
prototype maps through a four-corner perspective transform; it does not
correct lens distortion.
