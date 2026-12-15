"""Run xtool through the Windows Apple device service, using only loopback and WSL pipes."""
import asyncio
import os
from pathlib import Path
import subprocess
import sys


def windows_pipe():
    import socket
    import threading
    import msvcrt
    for fd in [0, 1]:
        msvcrt.setmode(fd, os.O_BINARY)
    with socket.create_connection(("127.0.0.1", 27015), 4) as conn:
        conn.settimeout(None)

        def writer():
            try:
                while data := os.read(0, 65536):
                    conn.sendall(data)
            except OSError:
                pass
            finally:
                try:
                    conn.shutdown(socket.SHUT_RDWR)
                except OSError:
                    pass

        threading.Thread(target=writer, daemon=True).start()
        try:
            while data := conn.recv(65536):
                sys.stdout.buffer.write(data)
                sys.stdout.buffer.flush()
        except OSError:
            pass


async def pipe(reader, writer):
    try:
        while data := await reader.read(65536):
            writer.write(data)
            await writer.drain()
    except (ConnectionError, OSError):
        pass


async def run():
    script = subprocess.check_output(["wslpath", "-w", str(Path(__file__).resolve())], text=True).strip()
    # Use the same Windows Python that the launcher configured, wherever it lives.
    python = os.environ.get("MYCAM_WINDOWS_PYTHON")
    if not python or not Path(python).is_file():
        raise SystemExit("Run Install or Renew MyCam USB.cmd from Windows to set up the USB relay.")

    clients = set()
    async def relay(reader, writer):
        current = asyncio.current_task()
        clients.add(current)
        current.add_done_callback(clients.discard)
        proc = await asyncio.create_subprocess_exec(
            python, "-u", script, "--pipe",
            stdin=asyncio.subprocess.PIPE, stdout=asyncio.subprocess.PIPE)
        try:
            tasks = [asyncio.create_task(pipe(reader, proc.stdin)),
                     asyncio.create_task(pipe(proc.stdout, writer))]
            await asyncio.wait(tasks, return_when=asyncio.FIRST_COMPLETED)
        finally:
            writer.close()
            proc.stdin.close()
            for task in tasks:
                task.cancel()
            await asyncio.gather(*tasks, return_exceptions=True)
            await proc.wait()

    async with await asyncio.start_server(relay, "127.0.0.1", 0) as server:
        port = server.sockets[0].getsockname()[1]
        env = dict(os.environ, USBMUXD_SOCKET_ADDRESS=f"127.0.0.1:{port}")
        tool = await asyncio.create_subprocess_exec(*sys.argv[1:], env=env)
        result = await tool.wait()
        server.close()
        if clients:
            await asyncio.wait(list(clients), timeout=3)
        return result


if __name__ == "__main__":
    if os.name == "nt" and sys.argv[1:] == ["--pipe"]:
        windows_pipe()
    else:
        sys.exit(asyncio.run(run()))
