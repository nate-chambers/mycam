"""MyCam launcher. Only the browser window is visible when launched via pythonw."""
import asyncio
import ctypes
import logging
import sys
import webbrowser

from aiohttp import ClientError, ClientSession, ClientTimeout, web
from network import HOME, PC, PORT, LocalOnly, pair
from usb import pairing_key
from server import Studio


async def already_running(usb):
    async with ClientSession(timeout=ClientTimeout(total=2)) as client:
        try:
            async with client.get(PC + "/health", allow_redirects=False) as response:
                if await response.content.read(16) != b"MyCam":
                    return False
        except (ClientError, TimeoutError):
            return False
        if usb:
            # The shortcut may be reusing an idle Wi-Fi server, even without a browser.
            async with client.ws_connect(PC + "/ws?ui=3", origin=PC) as ws:
                await ws.send_json({"type": "usb", "value": True})
        return True


async def main(show):
    usb = "--usb" in sys.argv
    if await already_running(usb):
        if show:
            webbrowser.open(PC + "/")
        return
    pairing_key()
    studio = Studio(LocalOnly())
    runner = web.AppRunner(studio.app(), access_log=None)
    await runner.setup()
    try:
        await web.TCPSite(runner, host="127.0.0.1", port=PORT).start()
        if not usb:
            await studio.use_usb(False)
        logging.info("Ready")
        if show:
            webbrowser.open(PC + "/")
        await studio.watch()
    finally:
        await studio.close()
        await runner.cleanup()
        logging.info("Stopped")


if __name__ == "__main__":
    HOME.mkdir(exist_ok=True, parents=True)
    logging.basicConfig(filename=HOME / "mycam.log", level=logging.INFO,
                        format="%(asctime)s %(levelname)s %(message)s")
    try:
        if "--usb-key" in sys.argv:
            pairing_key()
        elif "--pair" in sys.argv:
            pair()
        else:
            asyncio.run(main("--no-browser" not in sys.argv))
    except KeyboardInterrupt:
        pass
    except Exception as error:
        logging.exception("MyCam stopped")
        if sys.stderr is not None:
            raise
        ctypes.windll.user32.MessageBoxW(None, str(error), "MyCam", 0x10)
