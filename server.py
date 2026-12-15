import asyncio
from concurrent.futures import ThreadPoolExecutor
from io import BytesIO
import json
import logging
from pathlib import Path
import subprocess
import time

import av
from aiohttp import web, WSMsgType
import qrcode

from camera import Camera
from network import LocalOnly, Network, PC
from usb import watch_usb

WEB = Path(__file__).parent / "web"
SHARED = {"app.css", "common.js", "icon.png", "manifest.webmanifest"}
FILES = {"pc": {"pc.js", "pc.html"}, "phone": {"phone.js", "phone.html", "encoder.js"}}


class Studio:
    def __init__(self, network):
        self.network = network
        self.camera = Camera()
        self.worker = ThreadPoolExecutor(max_workers=1)
        self.phone = None
        self.viewers = set()
        self.previews = set()
        self.shutdown = asyncio.Event()
        self.capture = {}
        self.video = {}
        self.last_frame = 0
        self.generation = 0
        self.transport_lock = asyncio.Lock()
        self.usb_task = None
        self.usb_hint = "Connect your iPhone using a USB data cable."

    @property
    def usb_mode(self):
        return not self.network.url

    async def run(self, method, *args):
        return await asyncio.get_running_loop().run_in_executor(self.worker, method, *args)

    def status(self):
        return {"type": "status", "connected": bool(self.phone), "capture": self.capture,
                "video": self.video, "url": self.network.url,
                "webcam": self.camera.enabled, "sending": bool(self.camera.output),
                "error": self.camera.error, "usb": self.usb_mode, "usbHint": self.usb_hint}

    async def broadcast(self, message):
        for viewer in self.viewers.copy():
            try:
                await asyncio.wait_for(viewer.send_json(message), timeout=1)
            except (ConnectionError, TimeoutError):
                self.viewers.discard(viewer)

    async def reset(self):
        self.generation += 1
        self.capture = {}
        self.video = {}
        self.last_frame = 0
        await self.run(self.camera.reset)
        await self.broadcast(self.status())

    async def phone_message(self, msg):
        kind = msg.get("type")
        if kind == "stop":
            await self.reset()
        elif kind == "state":
            self.capture = msg.get("settings", {})
            await self.broadcast(self.status())
        elif kind == "rates" and self.usb_mode and self.video:
            self.video.update(captureFps=msg.get("camera"), encodedFps=msg.get("encoded"),
                              usbSkips=msg.get("usbSkips"), encoderSkips=msg.get("encoderSkips"), drops=msg.get("drops"),
                              compressed=msg.get("compressed"), thermal=msg.get("thermal"))
        elif kind == "format" and msg.get("codec") in ("h264", "hevc", "mjpeg"):
            self.generation += 1
            self.video = {}
            self.last_frame = time.monotonic()
            self.fallback_requested = False
            self.packets = 0
            fps = 60 if msg.get("fps") == 60 and msg["codec"] in ("h264", "hevc") else 30
            logging.info("Phone selected %s at %s fps", msg["codec"], fps)
            large_video = msg["codec"] == "hevc" or msg.get("profile") == "avc1.640034"
            self.processing = 0
            await self.run(self.camera.configure, msg["codec"], fps, large_video)
            self.video = {"codec": msg["codec"], "profile": msg.get("profile", ""),
                          "generation": self.generation, "targetFps": fps}
            await self.broadcast(self.status())
        elif kind in ("notice", "focused"):
            await self.broadcast(msg)

    async def fallback(self, reason):
        if self.phone and self.video.get("codec") in ("hevc", "h264") and not self.fallback_requested:
            self.fallback_requested = True
            logging.warning("Falling back from %s: %s, packets received: %s", self.video["codec"], reason, self.packets)
            await self.phone.send_json({"type": "fallback"})
            await self.broadcast({"type": "notice", "text": "Switching to compatibility mode…"})

    async def receive(self, packet, *, forwarded=False):
        if not self.video:
            return
        generation = self.generation
        self.packets += 1
        try:
            start = time.perf_counter()
            size = await self.run(self.camera.push, packet)
            self.processing += time.perf_counter() - start
        except av.error.FFmpegError:
            await self.fallback("decoder error")
            return
        if generation != self.generation:
            return
        if not size:
            # Frame threading delays the first decoded picture. The browser
            # decoder still needs the initial keyframe and reference frames.
            if not forwarded and self.video["codec"] in ("h264", "hevc"):
                await self.preview(packet)
            return
        now = time.perf_counter()
        if self.video.get("width") != size[0] or self.video.get("height") != size[1]:
            self.video.update(width=size[0], height=size[1])
            logging.info("Decoded %s %sx%s", self.video["codec"], *size)
            if self.phone:
                await self.phone.send_json({"type": "receiving", "width": size[0], "height": size[1]})
            self.since, self.count, self.processing = now, 0, 0
            await self.broadcast(self.status())
        else:
            self.count += 1
        self.last_frame = time.monotonic()
        if now - self.since >= 1:
            self.video.update(fps=round(self.count / (now - self.since)),
                              processingMs=round(self.processing * 1000 / max(self.count, 1), 2),
                              monitors=len(self.previews))
            self.processing = 0
            if self.usb_mode and self.phone:
                await self.phone.send_json({"type": "delivered", "fps": self.video["fps"]})
            self.since, self.count = now, 0
            await self.broadcast(self.status())

        if not forwarded:
            await self.preview(packet)

    async def preview(self, packet):
        # Forward original frames for a full-size PC preview without transcoding.
        for viewer in self.previews.copy():
            try:
                if not viewer.closed:
                    async with asyncio.timeout(0.25):
                        await viewer.send_bytes(packet)
            except (ConnectionError, TimeoutError):
                self.previews.discard(viewer)
                asyncio.create_task(viewer.close())

    async def stop_usb(self):
        if self.usb_task:
            self.usb_task.cancel()
            await asyncio.gather(self.usb_task, return_exceptions=True)
            self.usb_task = None

    async def use_usb(self, enabled):
        async with self.transport_lock:
            if self.usb_mode == enabled or self.phone or self.shutdown.is_set():
                return
            if enabled:
                # Stop accepting Wi-Fi requests before releasing our Serve route.
                wifi, self.network = self.network, LocalOnly()
                await asyncio.to_thread(wifi.close)
            else:
                await self.stop_usb()
                try:
                    self.network = await asyncio.to_thread(Network.start)
                except (OSError, RuntimeError, ValueError, subprocess.TimeoutExpired):
                    logging.warning("Wi-Fi unavailable. Staying on USB.", exc_info=True)
                    await self.broadcast({"type": "notice", "text":
                        "Wi-Fi unavailable. Check Tailscale and iPhone pairing. USB is still available."})
            if self.usb_mode:
                self.usb_task = asyncio.create_task(watch_usb(self))
            await self.broadcast(self.status())

    async def control(self, msg):
        kind = msg.get("type")
        if kind == "quality" and msg.get("value") not in ("1080", "1440", "2160"):
            return
        if kind == "usb":
            await self.use_usb(bool(msg.get("value")))
        elif kind == "webcam":
            await self.run(self.camera.toggle, bool(msg.get("value")))
            await self.broadcast(self.status())
        elif self.phone and self.usb_mode and kind == "decoderError" and self.video.get("codec") == "hevc":
            await self.fallback("monitor cannot decode HEVC")
        elif self.phone and self.usb_mode and kind == "codec" and msg.get("value") in ("h264", "hevc"):
            await self.phone.send_json(msg)
        elif self.phone and self.usb_mode and kind in ("rate", "lensPosition", "autoFocus", "exposure", "brightness", "contrast", "resetImage"):
            await self.phone.send_json(msg)
        elif self.phone and kind in ("stop", "flip", "lens", "quality", "focus", "zoom", "black", "keyframe"):
            await self.phone.send_json(msg)

    async def socket(self, request):
        phone = request[ROLE] == "phone"
        if phone and (self.phone or self.usb_mode):
            raise web.HTTPConflict(text="Close the other camera tab first.")
        ws = web.WebSocketResponse(heartbeat=8, max_msg_size=16 * 1024 * 1024, compress=False)
        await ws.prepare(request)
        try:
            if phone:
                if self.phone or self.usb_mode:
                    await ws.close(code=4001)
                    return ws
                self.phone = ws
                logging.info("Phone connected")
                await ws.send_json({"type": "ready"})
                await self.broadcast(self.status())
            else:
                self.viewers.add(ws)
                await ws.send_json(self.status())
                if request.query.get("ui") != "3":
                    await ws.send_json({"type": "notice", "text": "Refresh this tab to load the updated MyCam controls."})
            async for message in ws:
                if message.type == WSMsgType.TEXT and len(message.data) < 16384:
                    msg = json.loads(message.data)
                    if isinstance(msg, dict):
                        if not phone and msg.get("type") == "preview":
                            # Background tabs still receive controls and status, never video.
                            if msg.get("value") is True:
                                self.previews.add(ws)
                                if self.phone:
                                    await self.phone.send_json({"type": "keyframe"})
                            else:
                                self.previews.discard(ws)
                        else:
                            await (self.phone_message(msg) if phone else self.control(msg))
                elif phone and message.type == WSMsgType.BINARY:
                    await self.receive(message.data)
        except (ConnectionError, ValueError):
            pass
        finally:
            if self.phone is ws:
                logging.info("Phone disconnected, close code %s", ws.close_code)
                self.phone = None
                await self.reset()
            self.viewers.discard(ws)
            self.previews.discard(ws)
        return ws

    async def watch(self):
        if self.usb_mode and not self.usb_task:
            self.usb_task = asyncio.create_task(watch_usb(self))
        while not self.shutdown.is_set():
            await asyncio.sleep(1)
            if self.network.process and self.network.process.poll() is not None:
                logging.error("Tailscale Serve stopped")
                self.shutdown.set()
                return
            phone = self.phone
            if not phone:
                continue
            if not self.usb_mode and not await self.network.on_wifi():
                logging.warning("Lost direct Wi-Fi path")
                await phone.close(code=4003, message=b"Join the same Wi-Fi as your PC.")
            elif self.phone is phone and self.last_frame:
                delay = time.monotonic() - self.last_frame
                if delay > 9:
                    logging.warning("Frame timeout, packets received: %s", self.packets)
                    await phone.close(code=4004, message=b"No frames received. Try 1080p or 720p.")
                elif delay > 1.5:
                    await self.fallback("no decoded frames")

    async def close(self):
        self.shutdown.set()
        async with self.transport_lock:
            await self.stop_usb()
            self.network.close()
        for ws in self.viewers.copy() | ({self.phone} if self.phone else set()):
            await ws.close(code=1001)
        await self.run(self.camera.reset)
        self.worker.shutdown()

    async def index(self, request):
        role = request[ROLE]
        name = request.match_info.get("name") or role + ".html"
        if name in FILES[role] | SHARED:
            file = web.FileResponse(WEB / name)
            if name == "manifest.webmanifest":
                file.content_type = "application/manifest+json"
            return file
        if role != "pc":
            raise web.HTTPForbidden()
        if name == "qr.png" and self.network.url:
            image = BytesIO()
            qrcode.make(self.network.url + "/", box_size=9, border=4).save(image, "PNG")
            return web.Response(body=image.getvalue(), content_type="image/png")
        if name == "frame.jpg":
            image = await self.run(self.camera.snapshot)
            if image:
                return web.Response(body=image, content_type="image/jpeg")
            raise web.HTTPNotFound()
        if name == "health":
            return web.Response(text="MyCam")
        raise web.HTTPNotFound()

    async def quit(self, request):
        if request[ROLE] != "pc":
            raise web.HTTPForbidden()
        asyncio.get_running_loop().call_later(0.2, self.shutdown.set)
        return web.Response(text="Closing MyCam")

    @web.middleware
    async def restrict(self, request, handler):
        network = self.network
        role = network.role(request.headers)
        if not role:
            if request.headers.get("X-Forwarded-Host") == network.host and request.headers.get("X-Forwarded-Proto") == "https":
                raise web.HTTPForbidden(text="This link is for the paired iPhone. Use MyCam on the PC desktop to open the monitor.")
            raise web.HTTPForbidden(text="This device is not paired with MyCam.")
        origin = network.url if role == "phone" else PC
        if request.path == "/ws" or request.method != "GET":
            if request.headers.get("Origin") != origin:
                raise web.HTTPForbidden()
        elif request.headers.get("Sec-Fetch-Site") == "cross-site" and request.headers.get("Sec-Fetch-Mode") != "navigate":
            raise web.HTTPForbidden()
        if role == "phone" and not await network.on_wifi():
            # First contact may use a relay for a moment before the direct link forms.
            if request.path == "/":
                for _ in range(3):
                    await asyncio.sleep(0.75)
                    if network is not self.network:
                        raise web.HTTPForbidden()
                    if await network.on_wifi():
                        break
                else:
                    return web.FileResponse(WEB / "wifi.html", status=403)
            else:
                raise web.HTTPForbidden(text="Use the same Wi-Fi as this PC.")
        if role == "phone" and network is not self.network:
            raise web.HTTPForbidden()
        request[ROLE] = role
        request[HOST_KEY] = network.host
        return await handler(request)

    def app(self):
        app = web.Application(middlewares=[self.restrict])
        app.router.add_get("/ws", self.socket)
        app.router.add_post("/quit", self.quit)
        app.router.add_get("/{name:.*}", self.index, allow_head=False)
        app.on_response_prepare.append(headers)
        return app


async def headers(request, response):
    response.headers.update({
        "Cache-Control": "no-store",
        "X-Content-Type-Options": "nosniff",
        "X-Frame-Options": "DENY",
        "Referrer-Policy": "no-referrer",
        "Permissions-Policy": "camera=(self), microphone=(), geolocation=()",
        "Content-Security-Policy": "default-src 'self'; connect-src 'self' "
            + ("wss://" + request[HOST_KEY] if request.get(ROLE) == "phone" else PC.replace("http:", "ws:"))
            + "; object-src 'none'; base-uri 'none'; frame-ancestors 'none'; img-src 'self' blob:; media-src 'self' blob:",
    })


ROLE = web.RequestKey("role", str)
HOST_KEY = web.RequestKey("host", str)
