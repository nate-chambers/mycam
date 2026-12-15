"""Talk to MyCam over Apple's Windows USB multiplexer. No LAN sockets."""
import asyncio
import hashlib
import hmac
import json
import logging
import os
import plistlib
import socket
import struct
from contextlib import asynccontextmanager

from network import HOME

PORT = 47441  # loopback on the iPhone
KEY = HOME / "usb.key"
MAX_FRAME = 16 * 1024 * 1024


def pairing_key():
    HOME.mkdir(parents=True, exist_ok=True)
    if not KEY.exists():
        with KEY.open("xb") as file:
            file.write(os.urandom(32))
    key = KEY.read_bytes()
    if len(key) != 32:
        raise ValueError("Invalid MyCam USB pairing key.")
    return key


class USBError(Exception):
    pass


async def mux(reader, writer, message, **params):
    """A plist request to Apple Mobile Device Service, followed by a direct stream."""
    body = plistlib.dumps(dict(MessageType=message, ClientVersionString="MyCam 1.0",
                               ProgName="MyCam", kLibUSBMuxVersion=3, **params))
    writer.write(struct.pack("<4I", 16 + len(body), 1, 8, 1) + body)
    await writer.drain()
    size, version, typ, tag = struct.unpack("<4I", await reader.readexactly(16))
    if (version, typ, tag) != (1, 8, 1) or not 16 < size < 4 * 1024 * 1024:
        raise USBError("Check Apple Devices on Windows and reconnect the USB cable.")
    return plistlib.loads(await reader.readexactly(size - 16))


@asynccontextmanager
async def apple():
    try:
        reader, writer = await asyncio.open_connection("127.0.0.1", 27015)
    except OSError as exc:
        raise USBError("Plug in your iPhone, unlock it and open iTunes or Apple Devices on this PC.") from exc
    try:
        yield reader, writer
    finally:
        writer.close()


def start_apple_service():
    # The Microsoft Store version runs AppleMobileDeviceProcess with iTunes.
    try:
        with socket.create_connection(("127.0.0.1", 27015), 0.2):
            return
    except OSError:
        try:
            os.startfile(r"shell:AppsFolder\AppleInc.iTunes_nzyj5cx40ttqa!iTunes", show_cmd=7)
        except OSError:
            logging.info("Open Apple Devices or iTunes to enable USB.")


async def devices():
    async with apple() as (reader, writer):
        reply = await mux(reader, writer, "ListDevices")
        return [d["DeviceID"] for d in reply.get("DeviceList", [])
                if d.get("Properties", {}).get("ConnectionType") == "USB"]


async def packet(reader):
    length = int.from_bytes(await reader.readexactly(4), "big")
    if not 0 < length <= MAX_FRAME:
        raise USBError("Unexpected USB frame. Reopen MyCam USB on the iPhone.")
    return await reader.readexactly(length)


class Phone:
    def __init__(self, reader, writer):
        self.reader, self.writer = reader, writer

    async def send_json(self, msg):
        data = json.dumps(msg, separators=(",", ":")).encode()
        self.writer.write(len(data).to_bytes(4, "big") + data)
        await self.writer.drain()

    async def close(self, **_):
        self.writer.close()

    async def pair(self, key):
        hello = json.loads(await packet(self.reader))
        challenge = bytes.fromhex(hello["challenge"])
        if len(challenge) != 32:
            raise USBError("Invalid USB handshake.")
        nonce = os.urandom(32)
        def proof(role):
            return hmac.new(key, role + challenge + nonce, hashlib.sha256).hexdigest()
        await self.send_json({"nonce": nonce.hex(), "proof": proof(b"pc")})
        response = json.loads(await packet(self.reader))
        if not hmac.compare_digest(response.get("proof", ""), proof(b"phone")):
            raise USBError("Install MyCam USB from this PC to pair your iPhone.")

    async def stream(self, studio):
        # Preview compressed frames immediately, while the previous picture is
        # still decoding for OBS. Keep one ordered decode in flight, never an
        # unbounded video queue. Drain before applying a format or state change.
        decoding = None
        try:
            while studio.usb_mode and not studio.shutdown.is_set():
                async with asyncio.timeout(12):
                    body = await packet(self.reader)
                preview = bool(studio.video) and body.startswith(b"\x00\x00")
                if preview:
                    await studio.preview(body)
                if decoding is not None:
                    pending, decoding = decoding, None
                    await pending
                if body.startswith(b"{"):
                    if len(body) > 16384:
                        raise USBError("Invalid USB message.")
                    message = json.loads(body)
                    if message.get("type") == "ping":
                        await self.send_json({"type": "pong"})
                    else:
                        await studio.phone_message(message)
                elif preview:
                    decoding = asyncio.create_task(studio.receive(body, forwarded=True))
                elif body.startswith(b"\xff\xd8"):
                    await studio.receive(body)
        finally:
            if decoding is not None:
                await decoding


async def connect(studio):
    async with asyncio.timeout(4):
        ids = await devices()
    if not ids:
        raise USBError("Use a data cable, unlock your iPhone and tap Trust if asked.")
    if len(ids) != 1:
        raise USBError("Leave only your iPhone connected by USB.")
    async with apple() as (reader, writer):
        async with asyncio.timeout(5):
            response = await mux(reader, writer, "Connect", DeviceID=ids[0], PortNumber=socket.htons(PORT))
            if response.get("Number") != 0:
                raise USBError("Open the native MyCam USB app on the connected iPhone.")
            phone = Phone(reader, writer)
            await phone.pair(pairing_key())
        if not studio.usb_mode or studio.phone:
            return
        studio.phone = phone
        try:
            logging.info("USB phone paired")
            await studio.broadcast(studio.status())
            await phone.send_json({"type": "ready"})
            await phone.stream(studio)
        finally:
            if studio.phone is phone:
                studio.phone = None
                await studio.reset()


async def watch_usb(studio):
    await asyncio.to_thread(start_apple_service)
    while studio.usb_mode and not studio.shutdown.is_set():
        try:
            await connect(studio)
            continue
        except USBError as exc:
            hint = str(exc)
        except (OSError, asyncio.IncompleteReadError, KeyError, ValueError, plistlib.InvalidFileException):
            hint = "Reconnect the cable and open MyCam USB on your iPhone."
        if hint != studio.usb_hint:
            studio.usb_hint = hint
            await studio.broadcast(studio.status())
        await asyncio.sleep(1.5)
