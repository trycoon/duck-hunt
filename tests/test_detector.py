import json
import struct
import sys
import tempfile
import unittest
from pathlib import Path
import cv2
import numpy as np

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "bridge"))
from detector import Mapper, SCREEN_POINTS, detect, validate_corners
from bridge import load_config, parse_trigger
from camera import Camera, MOCK_CORNERS
from laser_detector import find_laser_cluster, find_laser_dot

class DetectorTests(unittest.TestCase):
    def setUp(self):
        self.background = np.zeros((240, 320, 3), dtype=np.uint8)

    def test_red_laser_with_white_core(self):
        frame = self.background.copy()
        cv2.circle(frame, (150, 110), 4, (0, 0, 255), -1)
        cv2.circle(frame, (150, 110), 1, (255, 255, 255), -1)
        point = detect(frame, self.background)
        self.assertIsNotNone(point)
        self.assertAlmostEqual(point.x, 150 / 319, places=3)
        self.assertAlmostEqual(point.y, 110 / 239, places=3)

    def test_rejects_white_blue_and_large_red_regions(self):
        for color in [(255, 255, 255), (255, 0, 0), (0, 255, 0)]:
            frame = self.background.copy()
            cv2.circle(frame, (150, 110), 5, color, -1)
            self.assertIsNone(detect(frame, self.background))
        frame = self.background.copy()
        cv2.rectangle(frame, (20, 20), (100, 100), (0, 0, 255), -1)
        self.assertIsNone(detect(frame, self.background))

    def test_static_red_scene_content_is_rejected(self):
        cv2.circle(self.background, (30, 30), 5, (0, 0, 255), -1)
        self.assertIsNone(detect(self.background.copy(), self.background))
        frame = self.background.copy()
        cv2.circle(frame, (200, 100), 4, (0, 0, 250), -1)
        point = detect(frame, self.background)
        self.assertAlmostEqual(point.x, 200 / 319, places=3)

    def test_brightest_valid_candidate_wins(self):
        frame = self.background.copy()
        cv2.circle(frame, (50, 50), 4, (0, 0, 220), -1)
        cv2.circle(frame, (250, 150), 4, (0, 0, 255), -1)
        self.assertAlmostEqual(detect(frame, self.background).x, 250 / 319, places=3)

    def test_perspective_corners_and_center(self):
        mapper = Mapper(MOCK_CORNERS)
        for source, expected in zip(MOCK_CORNERS, [(0,0), (1,0), (1,1), (0,1)]):
            self.assertTrue(np.allclose(mapper.project(source), expected, atol=1e-5))
        inverse = np.linalg.inv(mapper.matrix)
        camera = cv2.perspectiveTransform(np.array([[[.5, .5]]], dtype=np.float32), inverse)[0,0]
        self.assertTrue(np.allclose(mapper.project(camera), (.5, .5), atol=1e-5))
        self.assertIsNone(mapper.project((0, 0)))

    def test_nine_points_reduce_noisy_calibration_error(self):
        screen_to_camera = cv2.getPerspectiveTransform(SCREEN_POINTS[:4], np.asarray(MOCK_CORNERS, dtype=np.float32))
        camera_points = cv2.perspectiveTransform(SCREEN_POINTS.reshape(1, -1, 2), screen_to_camera)[0]
        noisy = camera_points.copy()
        noisy[0] += [.015, .012]
        four = Mapper(noisy[:4])
        nine = Mapper(noisy)
        test_screen = np.array([[[.25, .25], [.75, .25], [.75, .75], [.25, .75]]], dtype=np.float32)
        test_camera = cv2.perspectiveTransform(test_screen, screen_to_camera)[0]
        four_error = sum(np.linalg.norm(np.asarray(four.project(p)) - target) for p, target in zip(test_camera, test_screen[0]))
        nine_error = sum(np.linalg.norm(np.asarray(nine.project(p)) - target) for p, target in zip(test_camera, test_screen[0]))
        self.assertLess(nine_error, four_error)
        self.assertLess(nine_error / 4, .01)

    def test_invalid_nine_point_fit_is_rejected(self):
        points = SCREEN_POINTS.copy()
        points[4] = points[7]
        with self.assertRaises(ValueError):
            Mapper(points)
        points = SCREEN_POINTS.copy()
        points[[4, 6]] = points[[6, 4]]
        with self.assertRaises(ValueError):
            Mapper(points)

    def test_shot_detector_selects_one_compact_red_cluster(self):
        frame = np.zeros((480, 640, 3), dtype=np.uint8)
        cv2.circle(frame, (100, 100), 4, (0, 0, 240), -1)
        cv2.circle(frame, (500, 300), 4, (0, 0, 255), -1)
        point = find_laser_cluster(frame)
        self.assertIsNotNone(point)
        self.assertAlmostEqual(point.x, 500 / 639, places=3)
        self.assertAlmostEqual(point.y, 300 / 479, places=3)
        cv2.rectangle(frame, (300, 10), (400, 80), (0, 0, 255), -1)
        point = find_laser_cluster(frame)
        self.assertAlmostEqual(point.x, 500 / 639, places=3)
        self.assertAlmostEqual(point.y, 300 / 479, places=3)

    def test_laser_detectors_use_actual_frame_dimensions(self):
        for width, height in [(320, 240), (640, 480), (1280, 720)]:
            with self.subTest(width=width, height=height):
                frame = np.zeros((height, width, 3), dtype=np.uint8)
                frame[height - 1, width - 2:width] = (0, 0, 255)
                dot = find_laser_dot(frame)
                cluster = find_laser_cluster(frame)
                self.assertIsNotNone(dot)
                self.assertIsNotNone(cluster)
                self.assertAlmostEqual(dot.x, (width - 2) / (width - 1))
                self.assertEqual(dot.y, 1.0)
                self.assertAlmostEqual(cluster.x, (width - 1.5) / (width - 1))
                self.assertEqual(cluster.y, 1.0)

    def test_invalid_frame_dimensions_are_reported(self):
        for shape in [(1, 320, 3), (240, 1, 3), (240, 320), (240, 320, 4)]:
            with self.subTest(shape=shape), self.assertLogs(level="WARNING"):
                frame = np.zeros(shape, dtype=np.uint8)
                self.assertIsNone(find_laser_dot(frame))
                self.assertIsNone(find_laser_cluster(frame))

    def test_shot_mapping_with_nondefault_mock_camera_resolution(self):
        camera = Camera({"backend": "mock", "width": 320, "height": 240})
        camera.trigger_mock(.36, .61)
        laser = find_laser_cluster(camera._mock_frame())
        self.assertIsNotNone(laser)
        point = Mapper(MOCK_CORNERS).project((laser.x, laser.y))
        self.assertIsNotNone(point)
        self.assertAlmostEqual(point[0], .36, delta=.01)
        self.assertAlmostEqual(point[1], .61, delta=.01)

    def test_outside_projection_does_not_beat_inside_laser(self):
        frame = self.background.copy()
        cv2.circle(frame, (3, 3), 4, (0, 0, 255), -1)
        cv2.circle(frame, (150, 110), 4, (0, 0, 225), -1)
        point = detect(frame, self.background, mapper=Mapper(MOCK_CORNERS))
        self.assertAlmostEqual(point.x, 150 / 319, places=3)

    def test_invalid_calibration_is_rejected(self):
        for corners in [[], [[0,0]] * 4, [[0,0],[1,1],[1,0],[0,1]], [[0,0],[.01,0],[.01,.01],[0,.01]], [[-1,0],[1,0],[1,1],[0,1]]]:
            with self.assertRaises(ValueError): validate_corners(corners)

    def test_ble_protocol(self):
        self.assertEqual(parse_trigger(struct.pack("<BBI", 1, 1, 42)), 42)
        self.assertEqual(parse_trigger(struct.pack("<BBI", 1, 1, 0xffffffff)), 0xffffffff)
        for payload in [b"1", struct.pack("<BBI", 2, 1, 42), struct.pack("<BBI", 1, 2, 42)]:
            with self.assertRaises(ValueError): parse_trigger(payload)

    def test_config_defaults_and_roundtrip(self):
        with tempfile.TemporaryDirectory() as folder:
            path = Path(folder) / "bridge.json"
            self.assertEqual(load_config(path)["camera"]["width"], 640)
            path.write_text(json.dumps({"camera":{"backend":"mock"}, "corners":MOCK_CORNERS}))
            self.assertEqual(load_config(path)["camera"]["backend"], "mock")
            self.assertEqual(load_config(path)["camera"]["fps"], 30)

if __name__ == "__main__": unittest.main()
