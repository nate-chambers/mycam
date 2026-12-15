"""Run a private fixture on loopback only, without any Tailscale service."""
import sys
from pathlib import Path
sys.path.insert(0, str(Path(__file__).resolve().parents[1]))

import asyncio
from aiohttp import web
from network import LocalOnly
import server


class Fixture(LocalOnly):
    host = "localhost:19443"
    process = None
    url = "http://" + host

    def role(self, headers):
        return {"127.0.0.1:19443": "pc", self.host: "phone"}.get(headers.get("Host"))

    async def on_wifi(self):
        return True


async def main():
    server.PC = "http://127.0.0.1:19443"
    studio = server.Studio(Fixture())
    runner = web.AppRunner(studio.app(), access_log=None)
    await runner.setup()
    await web.TCPSite(runner, "127.0.0.1", 19443).start()
    try:
        await studio.watch()
    finally:
        await studio.close()
        await runner.cleanup()


if __name__ == "__main__":
    asyncio.run(main())
