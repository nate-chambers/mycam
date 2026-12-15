import asyncio
import hmac
from io import BytesIO
import json
import unittest
from unittest.mock import AsyncMock, patch

import av

from PIL import Image

import mycam
from network import LocalOnly, HOST
from server import Studio
from usb import Phone, USBError, devices, packet


class USB(unittest.IsolatedAsyncioTestCase):
    async def test_usb_launch_without_browser_never_calls_tailscale(self):
        async def connected(studio):
            studio.shutdown.set()

        with (patch('sys.argv', ['mycam.py', '--usb', '--no-browser']),
              patch('mycam.already_running', return_value=False), patch('mycam.PORT', 0),
              patch('mycam.pairing_key'), patch('server.watch_usb', side_effect=connected) as watch,
              patch('network.command', side_effect=AssertionError('Unexpected Tailscale command')) as command):
            await asyncio.wait_for(mycam.main(show=False), 4)
            command.assert_not_called()
            watch.assert_awaited_once()
            self.assertIsInstance(watch.await_args.args[0].network, LocalOnly)

    async def test_only_physical_usb_devices(self):
        reply = {'DeviceList': [{'DeviceID': 1, 'Properties': {'ConnectionType': 'Network'}},
                                {'DeviceID': 2, 'Properties': {'ConnectionType': 'USB'}}]}
        with patch('usb.apple') as apple, patch('usb.mux', return_value=reply):
            apple.return_value.__aenter__.return_value = (None, None)
            self.assertEqual(await devices(), [2])

    async def test_authenticated_feed(self):
        key = bytes(range(32))
        challenge = bytes(reversed(range(32)))
        studio = Studio(LocalOnly())
        studio.camera.enabled = False
        completed = asyncio.get_running_loop().create_future()

        async def fake_iphone(reader, writer):
            async def send(data):
                if isinstance(data, dict):
                    data = json.dumps(data).encode()
                writer.write(len(data).to_bytes(4, "big") + data)
                await writer.drain()

            try:
                await send({"challenge": challenge.hex()})
                request = json.loads(await packet(reader))
                token = challenge + bytes.fromhex(request["nonce"])
                self.assertEqual(request["proof"], hmac.digest(key, b"pc" + token, "sha256").hex())
                await send({"proof": hmac.digest(key, b"phone" + token, "sha256").hex()})
                await send({"type": "state", "settings": {"point": True}})
                await send({"type": "format", "codec": "mjpeg"})
                out = BytesIO()
                Image.new("RGB", (640, 480), "green").save(out, "JPEG")
                await send(out.getvalue())
                ack = json.loads(await packet(reader))
                self.assertEqual(ack, {"type": "receiving", "width": 640, "height": 480})
                await studio.control({"type": "focus", "x": 0.75, "y": 0.25})
                self.assertEqual(json.loads(await packet(reader))["x"], 0.75)
                completed.set_result(1)
            except BaseException as exc:
                completed.set_exception(exc)
            finally:
                writer.close()

        try:
            async with await asyncio.start_server(fake_iphone, "127.0.0.1", 0) as server:
                phone = Phone(*await asyncio.open_connection("127.0.0.1", server.sockets[0].getsockname()[1]))
                await phone.pair(key)
                studio.phone = phone
                with self.assertRaises(asyncio.IncompleteReadError):
                    await asyncio.wait_for(phone.stream(studio), 4)
                await completed
                self.assertTrue(studio.status()["usb"])
                self.assertEqual(studio.video["width"], 640)
        finally:
            await studio.close()

    async def test_preview_does_not_wait_for_output_decoder(self):
        studio = Studio(LocalOnly())
        studio.video = {"codec": "h264"}
        ready = asyncio.Event()
        frames = [b"\x00\x00\x00\x01\x65", b"\x00\x00\x00\x01\x41"]
        async def preview(data):
            if data == frames[1]:
                ready.set()
        async def receive(data, forwarded):
            self.assertTrue(forwarded)
            if data == frames[0]:
                await ready.wait()
        studio.preview = AsyncMock(side_effect=preview)
        studio.receive = AsyncMock(side_effect=receive)
        reader = asyncio.StreamReader()
        for frame in frames:
            reader.feed_data(len(frame).to_bytes(4, "big") + frame)
        reader.feed_eof()
        try:
            with self.assertRaises(asyncio.IncompleteReadError):
                await asyncio.wait_for(Phone(reader, None).stream(studio), timeout=2)
            self.assertEqual(studio.preview.await_count, 2)
            self.assertEqual(studio.receive.await_count, 2)
        finally:
            await studio.close()

    async def test_video_rate_and_controls(self):
        studio = Studio(LocalOnly())
        studio.phone = AsyncMock()
        try:
            for name, value in (("exposure", 0.5), ("brightness", -21), ("contrast", 37),
                                ("resetImage", True), ("lensPosition", 0), ("lensPosition", 0.425),
                                ("lensPosition", 1), ("autoFocus", True), ("rate", 60)):
                message = {"type": name, "value": value}
                await studio.control(message)
                studio.phone.send_json.assert_awaited_with(message)
            studio.phone.send_json.reset_mock()
            for removed in ("depth", "aperture", "distance"):
                await studio.control({"type": removed, "value": True})
            studio.phone.send_json.assert_not_awaited()

            encoder = av.CodecContext.create("libx264", "w")
            encoder.width, encoder.height = 2560, 1440
            encoder.pix_fmt = "yuv420p"
            encoder.options = {"preset": "ultrafast", "tune": "zerolatency"}
            encoder.open()
            frame = av.VideoFrame(2560, 1440, "yuv420p")
            for plane in frame.planes:
                plane.update(bytes([128]) * plane.buffer_size)
            packet = bytes(encoder.encode(frame)[0])
            with patch("camera.pyvirtualcam.Camera") as output:
                for requested, expected in ((60, 60), (30, 30), (500, 30)):
                    await studio.phone_message({"type": "format", "codec": "h264", "fps": requested})
                    await studio.receive(packet)
                    self.assertEqual(studio.video["targetFps"], expected)
                    self.assertEqual(output.call_args.kwargs["fps"], expected)
                    self.assertEqual(output.call_args.args, (2560, 1440))
                    self.assertEqual(output.return_value.send.call_args.args[0].shape, (2160, 2560))
                    studio.since -= 1
                    await studio.receive(packet)
                    studio.phone.send_json.assert_awaited_with({"type": "delivered", "fps": 1})
        finally:
            await studio.close()

    async def test_threaded_preview_and_nv12(self):
        studio = Studio(LocalOnly())
        viewer = AsyncMock()
        viewer.closed = False
        studio.viewers.add(viewer)
        studio.previews.add(viewer)
        studio.camera.enabled = False
        try:
            await studio.phone_message({"type": "format", "codec": "h264", "profile": "avc1.640034", "fps": 60})
            encoder = av.CodecContext.create("libx264", "w")
            encoder.width, encoder.height = 2160, 3840
            encoder.pix_fmt = "yuv420p"
            encoder.options = {"preset": "ultrafast", "tune": "zerolatency"}
            encoder.open()
            frame = av.VideoFrame(2160, 3840, "yuv420p")
            for value, plane in zip((150, 51, 190), frame.planes):
                plane.update(bytes([value]) * plane.buffer_size)
            for i in range(6):
                frame.pts = i
                data = bytes(encoder.encode(frame)[0])
                await studio.receive(data)
                viewer.send_bytes.assert_awaited_with(data)
            self.assertEqual(viewer.send_bytes.await_count, 6)
            self.assertEqual(studio.video["height"], 3840)
            actual = studio.camera.pixels(studio.camera.frame)
            self.assertTrue((actual == studio.camera.frame.to_ndarray(format="nv12")).all())
        finally:
            await studio.close()

    async def test_hevc_and_fallback(self):
        studio = Studio(LocalOnly())
        studio.camera.enabled = False
        studio.phone = AsyncMock()
        try:
            await studio.phone_message({"type": "format", "codec": "hevc", "profile": "hev1.1.6.L153.B0", "fps": 60})
            encoder = av.CodecContext.create("libx265", "w")
            encoder.width, encoder.height = 3840, 2160
            encoder.pix_fmt = "yuv420p"
            encoder.options = {"preset": "ultrafast", "tune": "zerolatency",
                               "x265-params": "log-level=error:pools=4"}
            encoder.open()
            frame = av.VideoFrame(3840, 2160, "yuv420p")
            for plane in frame.planes:
                plane.update(bytes([128]) * plane.buffer_size)
            for i in range(7):
                frame.pts = i
                for packet in encoder.encode(frame):
                    await studio.receive(bytes(packet))
            self.assertEqual(studio.video["width"], 3840)
            self.assertEqual(studio.video["targetFps"], 60)
            with self.assertLogs(level="WARNING"):
                await studio.control({"type": "decoderError"})
            studio.phone.send_json.assert_awaited_with({"type": "fallback"})
            await studio.phone_message({"type": "format", "codec": "h264", "fps": 60})
            self.assertEqual(studio.video["codec"], "h264")
        finally:
            await studio.close()

    async def test_bad_proof(self):
        reader = asyncio.StreamReader()
        for data in ({"challenge": "11"*32}, {"proof": "00"*32}):
            message = json.dumps(data).encode()
            reader.feed_data(len(message).to_bytes(4, "big") + message)
        class Writer:
            def write(self, _): pass
            async def drain(self): pass
        with self.assertRaises(USBError):
            await Phone(reader, Writer()).pair(b"k"*32)

    async def test_oversize(self):
        reader = asyncio.StreamReader()
        reader.feed_data(b"\xff"*4)
        with self.assertRaises(USBError):
            await packet(reader)

    def test_offline(self):
        self.assertEqual(LocalOnly().role({"Host": HOST}), "pc")
        self.assertIsNone(LocalOnly().role({"Host": HOST, "X-Forwarded-For": "127.0.0.1"}))
