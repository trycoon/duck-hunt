"""Actual subprocess -> mock camera -> OpenCV -> calibration -> UDP integration."""
import json
from pathlib import Path
import socket
import subprocess
import sys
import tempfile
import time
import unittest
import urllib.error
import urllib.request

import cv2
import numpy as np

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "bridge"))
from camera import MOCK_CORNERS
from detector import SCREEN_POINTS

ROOT = Path(__file__).resolve().parents[1]

class PipelineTests(unittest.TestCase):
    def setUp(self):
        self.folder = tempfile.TemporaryDirectory()
        self.config = Path(self.folder.name) / "config.json"
        if hasattr(self, "camera_settings"):
            self.config.write_text(json.dumps({"camera": self.camera_settings}))
        self.receiver = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
        self.receiver.bind(("127.0.0.1", 4242))
        self.receiver.settimeout(.5)
        self.sender = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
        self.process = subprocess.Popen([sys.executable, str(ROOT / "bridge/bridge.py"), "--mock", "--config", str(self.config)], stdout=subprocess.DEVNULL, stderr=subprocess.PIPE)
        deadline = time.monotonic() + 8
        while time.monotonic() < deadline:
            try:
                with urllib.request.urlopen("http://127.0.0.1:4244/frame.jpg", timeout=.2) as response:
                    if response.status == 200: break
            except (urllib.error.URLError, OSError): pass
            if self.process.poll() is not None:
                self.fail(self.process.stderr.read().decode())
            time.sleep(.05)
        else: self.fail("Mock camera did not start")
        time.sleep(.3)  # Fill pre-trigger background buffer.

    def tearDown(self):
        self.process.terminate()
        try: self.process.wait(timeout=3)
        except subprocess.TimeoutExpired:
            self.process.kill()
            self.process.wait()
        self.process.stderr.close()
        self.receiver.close()
        self.sender.close()
        self.folder.cleanup()

    def calibrate(self, points=MOCK_CORNERS):
        request = urllib.request.Request("http://127.0.0.1:4244/calibration", json.dumps({"corners":points}).encode(), {"Content-Type":"application/json"}, method="POST")
        with urllib.request.urlopen(request, timeout=2) as response: return json.load(response)

    def trigger(self, x, y):
        self.sender.sendto(json.dumps({"type":"simulate", "x":x, "y":y}).encode(), ("127.0.0.1", 4243))
        deadline = time.monotonic() + 2
        while time.monotonic() < deadline:
            try: event = json.loads(self.receiver.recv(4096))
            except socket.timeout: continue
            if event.get("type") == "lightgun_trigger":
                time.sleep(.035)
                request = urllib.request.Request(
                    "http://127.0.0.1:4244/shot/black-screen",
                    json.dumps({"id": event["id"]}).encode(),
                    {"Content-Type": "application/json"},
                    method="POST",
                )
                with urllib.request.urlopen(request, timeout=2):
                    pass
            if event.get("type") == "shot": return event
        self.fail("No shot event received")

    def test_uncalibrated_trigger_is_a_miss(self):
        event = self.trigger(.5, .5)
        self.assertFalse(event["found"])
        self.assertEqual(event["reason"], "not calibrated")

    def test_calibration_test_detects_mapped_laser_and_clears(self):
        url = "http://127.0.0.1:4244/calibration/detection"
        with self.assertRaises(urllib.error.HTTPError) as error:
            urllib.request.urlopen(url, timeout=2)
        self.assertEqual(error.exception.code, 409)
        error.exception.close()
        self.calibrate()
        with urllib.request.urlopen(url, timeout=2) as response:
            self.assertFalse(json.load(response)["found"])
        self.sender.sendto(json.dumps({"type": "simulate", "x": .36, "y": .61}).encode(), ("127.0.0.1", 4243))
        deadline = time.monotonic() + 2
        while time.monotonic() < deadline:
            with urllib.request.urlopen(url, timeout=2) as response:
                detection = json.load(response)
            if detection["found"]:
                break
            time.sleep(.02)
        self.assertTrue(detection["found"])
        self.assertAlmostEqual(detection["x"], .36, delta=.01)
        self.assertAlmostEqual(detection["y"], .61, delta=.01)
        self.sender.sendto(json.dumps({"type": "simulate", "x": .73, "y": .28}).encode(), ("127.0.0.1", 4243))
        deadline = time.monotonic() + 2
        while time.monotonic() < deadline:
            with urllib.request.urlopen(url, timeout=2) as response:
                detection = json.load(response)
            if detection["found"] and abs(detection["x"] - .73) < .01:
                break
            time.sleep(.02)
        self.assertTrue(detection["found"])
        self.assertAlmostEqual(detection["x"], .73, delta=.01)
        self.assertAlmostEqual(detection["y"], .28, delta=.01)
        time.sleep(.8)
        with urllib.request.urlopen(url, timeout=2) as response:
            self.assertFalse(json.load(response)["found"])

    def test_calibration_persists_and_full_pipeline_maps_shot(self):
        self.calibrate()
        self.assertTrue(self.config.exists())
        with urllib.request.urlopen("http://127.0.0.1:4244/calibration") as response:
            self.assertEqual(len(json.load(response)["corners"]), 4)
        event = self.trigger(.36, .61)
        self.assertTrue(event["found"], event)
        self.assertAlmostEqual(event["x"], .36, delta=.01)
        self.assertAlmostEqual(event["y"], .61, delta=.01)
        self.assertLess(event["latency_ms"], 250)

    def test_invalid_calibration_does_not_replace_saved_map(self):
        self.calibrate()
        before = self.config.read_text()
        with self.assertRaises(urllib.error.HTTPError) as error:
            self.calibrate([[0,0]] * 4)
        self.assertEqual(error.exception.code, 400)
        self.assertEqual(before, self.config.read_text())

    def test_accuracy_measurement_uses_saved_mapping_without_clipping(self):
        self.calibrate()
        request = urllib.request.Request(
            "http://127.0.0.1:4244/calibration/measure",
            json.dumps({"point": [0, 0]}).encode(),
            {"Content-Type": "application/json"}, method="POST")
        with urllib.request.urlopen(request, timeout=2) as response:
            result = json.load(response)
            point = result["screen_point"]
        self.assertLess(point[0], 0)
        self.assertLess(point[1], 0)
        self.assertEqual(point, result["four_point_screen_point"])

    def test_accuracy_measurement_compares_nine_and_four_point_fits(self):
        screen_to_camera = cv2.getPerspectiveTransform(SCREEN_POINTS[:4], np.asarray(MOCK_CORNERS, dtype=np.float32))
        camera_points = cv2.perspectiveTransform(SCREEN_POINTS.reshape(1, -1, 2), screen_to_camera)[0]
        camera_points[0] += [.015, .012]
        self.calibrate(camera_points.tolist())
        target = np.array([[[.25, .25]]], dtype=np.float32)
        camera_point = cv2.perspectiveTransform(target, screen_to_camera)[0, 0].tolist()
        request = urllib.request.Request(
            "http://127.0.0.1:4244/calibration/measure",
            json.dumps({"point": camera_point}).encode(),
            {"Content-Type": "application/json"}, method="POST")
        with urllib.request.urlopen(request, timeout=2) as response:
            result = json.load(response)
        nine_error = np.linalg.norm(np.asarray(result["screen_point"]) - target[0, 0])
        four_error = np.linalg.norm(np.asarray(result["four_point_screen_point"]) - target[0, 0])
        self.assertLess(nine_error, four_error)

    def test_red_point_outside_calibrated_image_is_a_miss(self):
        self.calibrate([[.3,.3],[.7,.3],[.7,.7],[.3,.7]])
        event = self.trigger(.05, .05)
        self.assertFalse(event["found"])

class AlternateResolutionPipelineTests(unittest.TestCase):
    camera_settings = {"width": 320, "height": 240}
    setUp = PipelineTests.setUp
    tearDown = PipelineTests.tearDown
    calibrate = PipelineTests.calibrate
    trigger = PipelineTests.trigger

    def test_calibrated_shot_at_nondefault_camera_resolution(self):
        self.calibrate()
        event = self.trigger(.36, .61)
        self.assertTrue(event["found"], event)
        self.assertAlmostEqual(event["x"], .36, delta=.01)
        self.assertAlmostEqual(event["y"], .61, delta=.01)

if __name__ == "__main__": unittest.main()
