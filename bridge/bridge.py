#!/usr/bin/env python3
"""Local camera/BLE bridge. Bind every endpoint to loopback only."""
import argparse
import asyncio
from collections import deque
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
import json
import logging
import math
from pathlib import Path
import socket
import signal
import struct
import threading
import time
import uuid

import cv2

from camera import Camera, MOCK_CORNERS
from detector import Mapper, detect, validate_corners
from laser_detector import find_laser_cluster

SERVICE_UUID = "02f8b7a0-14b9-4e9e-9f6c-7d6054301000"
TRIGGER_UUID = "02f8b7a0-14b9-4e9e-9f6c-7d6054301001"
DEFAULTS = {
    "camera": {"backend": "opencv", "device": 0, "width": 640, "height": 480, "fps": 30},
    "ble": {"name": "Gunslinger-ESP32", "address": "", "enabled": True},
    "detector": {}, "corners": [],
}


def parse_trigger(payload):
    if len(payload) != 6:
        raise ValueError("Expected a six-byte trigger packet")
    version, kind, sequence = struct.unpack("<BBI", payload)
    if version != 1 or kind != 1:
        raise ValueError("Unsupported trigger version or event")
    return sequence


def load_config(path):
    result = json.loads(json.dumps(DEFAULTS))
    if path.exists():
        supplied = json.loads(path.read_text())
        if not isinstance(supplied, dict):
            raise ValueError("Configuration must be a JSON object")
        for key in ("camera", "ble", "detector"):
            if key in supplied:
                if not isinstance(supplied[key], dict):
                    raise ValueError(f"{key} configuration must be an object")
                result[key].update(supplied[key])
        result["corners"] = supplied.get("corners", [])
        if result["corners"]:
            validate_corners(result["corners"])
    return result


class Bridge:
    def __init__(self, config, config_path):
        self.config = config
        self.config_path = config_path
        self.config_lock = threading.Lock()
        self.mapper = Mapper(config["corners"]) if config["corners"] else None
        self.camera = Camera(config["camera"])
        self.output = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
        self.triggers = asyncio.Queue(maxsize=16)
        self.ble_state = "BLE disabled" if not config["ble"]["enabled"] else "BLE searching"
        self.session = uuid.uuid4().hex
        self.trigger_sequence = 0
        self.stopping = asyncio.Event()
        self.http = None
        self.transport = None
        self.loop = None
        self.pending_black_screen_event = None  # For black-screen laser detection protocol

    def send(self, data):
        data["sent_at"] = time.time()
        self.output.sendto(json.dumps(data).encode(), ("127.0.0.1", 4242))

    def status_message(self):
        latest = self.camera.latest()
        if self.camera.error:
            return self.camera.error
        if latest is None or time.monotonic() - latest.timestamp > .5:
            return "Camera frames stale"
        return f"{self.camera.backend} camera | {self.ble_state} | " + ("calibrated" if self.mapper else "calibrate first")

    def enqueue(self, identifier):
        self.trigger_sequence += 1
        event = {"id": f"{self.session}:{identifier}:{self.trigger_sequence}",
                 "received": time.monotonic(), "fired_at": time.time()}
        try:
            self.triggers.put_nowait(event)
        except asyncio.QueueFull:
            # Never silently swallow a shot: resolve overflow as a miss.
            self.send({"type": "shot", "id": event["id"], "found": False,
                       "fired_at": event["fired_at"], "reason": "trigger queue full"})

    async def capture_on_black_screen(self, identifier):
        """Capture and detect laser dot when game signals black screen is ready.
        
        Called by HTTP endpoint when game POSTs /shot/black-screen.
        Uses simple red-dot detection (no complex OpenCV) on pure black background.
        """
        mapper = self.mapper
        pending = self.pending_black_screen_event
        fired_at = pending["fired_at"] if pending and pending["id"] == identifier else time.time()
        if mapper is None:
            self.send({"type": "shot", "id": identifier, "found": False,
                       "fired_at": fired_at, "reason": "not calibrated"})
            return
        
        # Capture latest frame (should be pure black with red dot)
        latest = self.camera.latest()
        if latest is None:
            self.send({"type": "shot", "id": identifier, "found": False,
                       "fired_at": fired_at, "reason": "no camera frame"})
            return
        
        frame = latest.image
        
        # Detect laser dot on pure black background
        laser = await asyncio.to_thread(find_laser_cluster, frame)
        
        if laser is None:
            self.send({"type": "shot", "id": identifier, "found": False,
                       "fired_at": fired_at, "reason": "laser not detected"})
            return
        
        # Project camera coordinates to screen coordinates
        screen_point = mapper.project((laser.x, laser.y))
        
        result = {"type": "shot", "id": identifier, "found": screen_point is not None,
                  "fired_at": fired_at,
                  "latency_ms": round((time.time() - fired_at) * 1000, 1)}
        if screen_point:
            result.update(x=screen_point[0], y=screen_point[1])
        else:
            result["reason"] = "laser outside calibration area"
        
        self.send(result)
        logging.info("Black screen shot %s (brightness=%d)", result, laser.brightness)

    async def consume(self):
        while not self.stopping.is_set():
            event = await self.triggers.get()
            try:
                # New black-screen protocol: send trigger notification to game
                # Game will render black screen and POST back to /shot/black-screen endpoint
                self.pending_black_screen_event = event
                self.send({"type": "lightgun_trigger", "id": event["id"], "fired_at": event["fired_at"]})
                # Wait up to 100ms for game to call back with black screen ready
                # If timeout, fallback to sending miss (or could use old resolve() method)
            finally:
                self.triggers.task_done()

    async def status_loop(self):
        while not self.stopping.is_set():
            self.send({"type": "status", "message": self.status_message()})
            await asyncio.sleep(1)

    async def bluetooth(self):
        from bleak import BleakClient, BleakScanner
        settings = self.config["ble"]
        while not self.stopping.is_set():
            try:
                self.ble_state = "BLE searching"
                address = settings.get("address", "")
                if address:
                    device = await BleakScanner.find_device_by_address(address, timeout=5)
                else:
                    name = settings["name"]
                    device = await BleakScanner.find_device_by_filter(
                        lambda device, advertisement: advertisement.local_name == name or device.name == name,
                        timeout=5)
                if device is None:
                    await asyncio.sleep(2)
                    continue
                seen = deque(maxlen=64)
                def notification(_characteristic, data):
                    try:
                        sequence = parse_trigger(bytes(data))
                    except ValueError as exc:
                        logging.warning("Ignoring BLE packet: %s", exc)
                        return
                    if sequence not in seen:
                        seen.append(sequence)
                        self.enqueue(str(sequence))
                async with BleakClient(device) as client:
                    await client.start_notify(TRIGGER_UUID, notification)
                    self.ble_state = "BLE connected"
                    while client.is_connected and not self.stopping.is_set():
                        await asyncio.sleep(.2)
            except Exception as exc:
                self.ble_state = "BLE disconnected"
                logging.warning("Bluetooth: %s", exc)
                await asyncio.sleep(3)

    def save_calibration(self, corners):
        points = validate_corners(corners).tolist()
        mapper = Mapper(points)
        with self.config_lock:
            updated = json.loads(json.dumps(self.config))
            updated["corners"] = points
            self.config_path.parent.mkdir(parents=True, exist_ok=True)
            temporary = self.config_path.with_suffix(".tmp")
            temporary.write_text(json.dumps(updated, indent=2) + "\n")
            temporary.replace(self.config_path)
            self.config = updated
            self.mapper = mapper
        return {"corners": points}

    def measure_calibration(self, point):
        mapper = self.mapper
        if mapper is None:
            raise ValueError("Save a calibration before testing accuracy")
        if not isinstance(point, list) or len(point) != 2:
            raise ValueError("Expected a camera point")
        x, y = (float(value) for value in point)
        if not math.isfinite(x) or not math.isfinite(y) or not (0 <= x <= 1 and 0 <= y <= 1):
            raise ValueError("Camera point must be inside the image")
        projected = mapper.project_unbounded((x, y))
        four_point = Mapper(mapper.corners[:4]).project_unbounded((x, y))
        if projected is None or four_point is None:
            raise ValueError("Could not project camera point")
        return {"screen_point": projected, "four_point_screen_point": four_point}

    def save_detector_settings(self, settings):
        with self.config_lock:
            updated = json.loads(json.dumps(self.config))
            updated["detector"].update(settings)
            self.config_path.parent.mkdir(parents=True, exist_ok=True)
            temporary = self.config_path.with_suffix(".tmp")
            temporary.write_text(json.dumps(updated, indent=2) + "\n")
            temporary.replace(self.config_path)
            self.config = updated
        return {"detector": self.config["detector"]}

    def get_detection_preview(self):
        """Get latest frame with detection marked."""
        latest = self.camera.latest()
        if latest is None or time.monotonic() - latest.timestamp > .5:
            return None
        
        frame = latest.image.copy()
        result = detect(frame, background=None, 
                       settings=self.config.get("detector", {}), 
                       mapper=self.mapper)
        
        height, width = frame.shape[:2]
        
        if result:
            px = int(result.x * (width - 1))
            py = int(result.y * (height - 1))
            cv2.circle(frame, (px, py), 20, (0, 255, 0), 2)
            cv2.circle(frame, (px, py), 1, (0, 255, 255), -1)
            
            if self.mapper:
                proj = self.mapper.project((result.x, result.y))
                if proj:
                    screen_px = int(proj[0] * (width - 1))
                    screen_py = int(proj[1] * (height - 1))
                    cv2.circle(frame, (screen_px, screen_py), 25, (255, 0, 0), 2)
        
        ok, encoded = cv2.imencode(".jpg", frame, [cv2.IMWRITE_JPEG_QUALITY, 85])
        return encoded.tobytes() if ok else None

    def get_calibration_detection(self):
        mapper = self.mapper
        if mapper is None:
            raise ValueError("Save a calibration first")
        frames = self.camera.snapshots()
        now = time.monotonic()
        if not frames or now - frames[-1].timestamp > .5:
            raise RuntimeError("No fresh camera frame")
        for frame in reversed(frames):
            if now - frame.timestamp > .3:
                break
            laser = find_laser_cluster(frame.image)
            if laser is not None:
                point = mapper.project((laser.x, laser.y))
                if point is None:
                    return {"found": False}
                return {"found": True, "x": point[0], "y": point[1]}
        return {"found": False}

    def start_http(self):
        bridge = self
        class Handler(BaseHTTPRequestHandler):
            def log_message(self, *_args):
                pass
            def reply(self, code, payload, content_type="application/json"):
                if isinstance(payload, dict):
                    payload = json.dumps(payload).encode()
                self.send_response(code)
                self.send_header("Content-Type", content_type)
                self.send_header("Content-Length", str(len(payload)))
                self.send_header("Cache-Control", "no-store")
                self.end_headers()
                try:
                    self.wfile.write(payload)
                except (BrokenPipeError, ConnectionResetError):
                    pass
            def do_GET(self):
                if self.path == "/frame.jpg":
                    frame = bridge.camera.latest()
                    if frame is None or time.monotonic() - frame.timestamp > .5:
                        self.reply(503, {"error": "No fresh camera frame"})
                        return
                    ok, image = cv2.imencode(".jpg", frame.image, [cv2.IMWRITE_JPEG_QUALITY, 80])
                    self.reply(200, image.tobytes(), "image/jpeg") if ok else self.reply(503, {"error": "JPEG encoding failed"})
                elif self.path == "/calibration":
                    self.reply(200, {
                        "corners": bridge.config["corners"],
                        "detector": bridge.config.get("detector", {})
                    })
                elif self.path == "/calibration/preview.jpg":
                    preview = bridge.get_detection_preview()
                    if preview is None:
                        self.reply(503, {"error": "No fresh camera frame"})
                        return
                    self.reply(200, preview, "image/jpeg")
                elif self.path == "/calibration/detection":
                    try:
                        self.reply(200, bridge.get_calibration_detection())
                    except ValueError as exc:
                        self.reply(409, {"error": str(exc)})
                    except RuntimeError as exc:
                        self.reply(503, {"error": str(exc)})
                elif self.path == "/detector/settings":
                    self.reply(200, {"detector": bridge.config.get("detector", {})})
                elif self.path == "/camera/exposure":
                    exposure = bridge.camera.get_exposure()
                    self.reply(200, {"exposure_us": exposure} if exposure is not None else {"error": "Exposure control not supported"})
                elif self.path == "/status":
                    self.reply(200, {"message": bridge.status_message(), "calibrated": bridge.mapper is not None})
                else:
                    self.reply(404, {"error": "Unknown endpoint"})
            def do_POST(self):
                if self.path == "/calibration":
                    try:
                        size = int(self.headers.get("Content-Length", "0"))
                        if not 0 < size < 4096:
                            raise ValueError("Invalid calibration payload size")
                        body = json.loads(self.rfile.read(size))
                        self.reply(200, bridge.save_calibration(body["corners"]))
                    except (ValueError, KeyError, TypeError) as exc:
                        self.reply(400, {"error": str(exc)})
                    except OSError as exc:
                        self.reply(500, {"error": f"Could not save calibration: {exc}"})
                elif self.path == "/calibration/measure":
                    try:
                        size = int(self.headers.get("Content-Length", "0"))
                        if not 0 < size < 512:
                            raise ValueError("Invalid measurement payload size")
                        body = json.loads(self.rfile.read(size))
                        self.reply(200, bridge.measure_calibration(body["point"]))
                    except (ValueError, KeyError, TypeError) as exc:
                        self.reply(400, {"error": str(exc)})
                elif self.path == "/detector/settings":
                    try:
                        size = int(self.headers.get("Content-Length", "0"))
                        if not 0 < size < 2048:
                            raise ValueError("Invalid settings payload size")
                        body = json.loads(self.rfile.read(size))
                        self.reply(200, bridge.save_detector_settings(body))
                    except (ValueError, KeyError, TypeError) as exc:
                        self.reply(400, {"error": str(exc)})
                    except OSError as exc:
                        self.reply(500, {"error": f"Could not save settings: {exc}"})
                elif self.path == "/camera/exposure":
                    try:
                        size = int(self.headers.get("Content-Length", "0"))
                        if not 0 < size < 512:
                            raise ValueError("Invalid exposure payload size")
                        body = json.loads(self.rfile.read(size))
                        exposure_us = int(body.get("exposure_us", 5000))
                        if not 100 <= exposure_us <= 100000:
                            raise ValueError("Exposure must be 100-100000 microseconds")
                        if bridge.camera.set_exposure(exposure_us):
                            self.reply(200, {"exposure_us": exposure_us})
                        else:
                            self.reply(400, {"error": "Camera does not support exposure control"})
                    except (ValueError, KeyError, TypeError) as exc:
                        self.reply(400, {"error": str(exc)})
                elif self.path == "/shot/black-screen":
                    try:
                        size = int(self.headers.get("Content-Length", "0"))
                        if not 0 < size < 512:
                            raise ValueError("Invalid payload size")
                        body = json.loads(self.rfile.read(size))
                        identifier = body.get("id", "")
                        if not identifier:
                            raise ValueError("Missing shot identifier")
                        # Trigger async capture on black screen
                        if bridge.loop is None:
                            raise RuntimeError("Event loop is unavailable")
                        asyncio.run_coroutine_threadsafe(
                            bridge.capture_on_black_screen(identifier), bridge.loop
                        )
                        self.reply(200, {"status": "capturing"})
                    except (ValueError, KeyError, TypeError) as exc:
                        self.reply(400, {"error": str(exc)})
                else:
                    self.reply(404, {"error": "Unknown endpoint"})
        self.http = ThreadingHTTPServer(("127.0.0.1", 4244), Handler)
        self.http.daemon_threads = True
        threading.Thread(target=self.http.serve_forever, daemon=True).start()

    async def run(self):
        self.loop = asyncio.get_running_loop()
        self.camera.start()
        self.start_http()
        bridge = self
        class Commands(asyncio.DatagramProtocol):
            def datagram_received(self, data, _address):
                if bridge.camera.backend != "mock":
                    return
                try:
                    command = json.loads(data)
                    if command.get("type") == "simulate":
                        x, y = float(command["x"]), float(command["y"])
                        if not math.isfinite(x) or not math.isfinite(y):
                            return
                        bridge.camera.trigger_mock(x, y)
                        bridge.enqueue("mock")
                except (ValueError, KeyError, TypeError, AttributeError):
                    logging.warning("Ignoring malformed simulation command")
        self.loop.add_signal_handler(signal.SIGTERM, self.stopping.set)
        self.transport, _protocol = await self.loop.create_datagram_endpoint(Commands, local_addr=("127.0.0.1", 4243))
        tasks = [asyncio.create_task(self.consume()), asyncio.create_task(self.status_loop())]
        if self.config["ble"]["enabled"]:
            tasks.append(asyncio.create_task(self.bluetooth()))
        try:
            await self.stopping.wait()
        finally:
            for task in tasks:
                task.cancel()
            await asyncio.gather(*tasks, return_exceptions=True)

    def close(self):
        if self.transport:
            self.transport.close()
        if self.http:
            self.http.shutdown()
            self.http.server_close()
        self.camera.close()
        self.output.close()


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--config", type=Path)
    parser.add_argument("--camera", choices=["opencv", "picamera2", "mock"])
    parser.add_argument("--mock", action="store_true", help="Simulated camera, disabled BLE; F8 triggers shots")
    parser.add_argument("--no-ble", action="store_true")
    options = parser.parse_args()
    mock = options.mock or options.camera == "mock"
    path = options.config or Path.home() / ".config/duck-hunt" / ("mock.json" if mock else "bridge.json")
    config = load_config(path)
    if options.camera:
        config["camera"]["backend"] = options.camera
    if mock:
        config["camera"]["backend"] = "mock"
        config["ble"]["enabled"] = False
    if options.no_ble:
        config["ble"]["enabled"] = False
    logging.basicConfig(level=logging.INFO, format="%(asctime)s %(message)s")
    bridge = Bridge(config, path)
    try:
        asyncio.run(bridge.run())
    except KeyboardInterrupt:
        pass
    finally:
        bridge.close()

if __name__ == "__main__":
    main()
