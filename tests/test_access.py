import asyncio
import ipaddress
import unittest
from unittest.mock import AsyncMock, Mock, patch

from aiohttp.test_utils import AioHTTPTestCase
from multidict import CIMultiDict

import mycam
from network import HOST, PC, Network, same_wifi
from server import Studio


class Wifi(unittest.TestCase):
    def test_route(self):
        wifi = [ipaddress.ip_network('192.168.1.0/24')]
        self.assertTrue(same_wifi('192.168.1.10:41641', wifi))
        for endpoint in (None, '', '192.168.2.4:41641', '198.51.100.2:41641', 'relay'):
            self.assertFalse(same_wifi(endpoint, wifi))


class Access(AioHTTPTestCase):
    async def get_application(self):
        network = Network.__new__(Network)
        network.process = None
        network.host = 'camera.example.ts.net:9443'
        network.url = 'https://' + network.host
        network.ips = {'100.64.0.2', 'fd7a:115c:a1e0::2'}
        network.on_wifi = AsyncMock(return_value=True)
        self.studio = Studio(network)
        self.pc = {'Host': HOST}
        self.phone = {'X-Forwarded-Host': network.host, 'X-Forwarded-Proto': 'https',
                      'X-Forwarded-For': '100.64.0.2'}
        return self.studio.app()

    async def tearDownAsync(self):
        await self.studio.close()
        await super().tearDownAsync()

    async def test_roles(self):
        role = self.studio.network.role
        self.assertEqual(role(CIMultiDict(self.pc)), 'pc')
        self.assertEqual(role(CIMultiDict(self.phone)), 'phone')
        self.assertEqual(role(CIMultiDict({**self.phone, 'X-Forwarded-For': 'fd7a:115c:a1e0::2'})), 'phone')
        for bad in [{'X-Forwarded-For': '100.64.0.3'}, {'X-Forwarded-For': '100.64.0.2, 100.64.0.3'},
                    {'Tailscale-Funnel-Request': '1'}, {'X-Forwarded-Host': 'unexpected.example'},
                    {'X-Forwarded-Proto': 'http'}]:
            self.assertIsNone(role(CIMultiDict({**self.pc, **self.phone, **bad})))

    async def test_pages(self):
        for headers, endpoint, status in (
            (self.phone, '/phone.js', 200), (self.phone, '/pc.js', 403),
            (self.phone, '/qr.png', 403), (self.phone, '/frame.jpg', 403),
            (self.pc, '/pc.js', 200), (self.pc, '/phone.js', 404), (self.pc, '/qr.png', 200),
            (self.pc, '/server.py', 404), ({'Host': 'evil.example'}, '/', 403),
            ({**self.pc, 'Origin': 'https://evil.example'}, '/ws', 403)):
            async with self.client.get(endpoint, headers=headers) as resp:
                self.assertEqual(resp.status, status, endpoint)
                await resp.read()

    async def test_wifi_required(self):
        self.studio.network.on_wifi.return_value = False
        async with self.client.get('/phone.js', headers=self.phone) as resp:
            self.assertEqual(resp.status, 403)

    async def test_usb_shortcut_reuses_server_and_releases_wifi(self):
        wifi = self.studio.network
        wifi.process = Mock()
        wifi.process.poll.return_value = None
        pc = str(self.client.make_url('/')).rstrip('/')
        with (patch('network.HOST', pc.removeprefix('http://')),
              patch('mycam.PC', pc), patch('server.PC', pc),
              patch('server.watch_usb') as watch, patch('network.command') as command):
            self.assertTrue(await mycam.already_running(usb=True))
            await asyncio.sleep(0)
            watch.assert_awaited_once_with(self.studio)
            wifi.process.terminate.assert_called_once()
            command.assert_not_called()
            self.assertTrue(self.studio.usb_mode)
            self.assertEqual(self.studio.status()['url'], '')
            async with self.client.get('/qr.png') as response:
                self.assertEqual(response.status, 404)
            async with self.client.get('/phone.js', headers=self.phone) as response:
                self.assertEqual(response.status, 403)

    async def test_wifi_is_opt_in_from_usb_and_can_retry(self):
        wifi = self.studio.network
        with patch('server.watch_usb'), patch('server.Network.start') as start:
            await self.studio.use_usb(True)
            start.assert_not_called()
            start.side_effect = FileNotFoundError('Tailscale unavailable')
            with self.assertLogs(level='WARNING'):
                await self.studio.use_usb(False)
            self.assertTrue(self.studio.usb_mode)
            self.assertIsNotNone(self.studio.usb_task)
            start.side_effect = None
            wifi.host = 'new.example.ts.net:9443'
            wifi.url = 'https://' + wifi.host
            start.return_value = wifi
            await self.studio.use_usb(False)
            self.assertFalse(self.studio.usb_mode)
            self.assertIsNone(self.studio.usb_task)
            async with self.client.get('/', headers={**self.phone, 'X-Forwarded-Host': wifi.host}) as response:
                self.assertEqual(response.status, 200)
                self.assertIn('wss://' + wifi.host, response.headers['Content-Security-Policy'])

    async def test_cannot_stop_from_phone_or_cross_site(self):
        for h in ({**self.phone, 'Origin': self.studio.network.url}, self.pc,
                  {**self.pc, 'Origin': 'https://wrong.example'}):
            async with self.client.post('/quit', headers=h) as resp:
                self.assertEqual(resp.status, 403)

    async def test_controls(self):
        viewer = await self.client.ws_connect('/ws?ui=3', headers=self.pc, origin=PC)
        self.assertFalse((await viewer.receive_json())['connected'])
        phone = await self.client.ws_connect('/ws', headers=self.phone, origin=self.studio.network.url)
        self.assertEqual((await phone.receive_json())['type'], 'ready')
        self.assertTrue((await viewer.receive_json())['connected'])
        # Manual focus commands are specific to the USB camera.
        await viewer.send_json({'type': 'lensPosition', 'value': 0.4})
        await viewer.send_json({'type': 'autoFocus'})
        for message in ({'type': 'focus', 'x': 0.1, 'y': 0.8}, {'type': 'zoom', 'value': 2}):
            await viewer.send_json(message)
            self.assertEqual(await phone.receive_json(timeout=1), message)
        await viewer.send_json({'type': 'preview', 'value': True})
        self.assertEqual(await phone.receive_json(timeout=1), {'type': 'keyframe'})
        await self.studio.preview(b'frame')
        self.assertEqual(await viewer.receive_bytes(timeout=1), b'frame')
        await viewer.send_json({'type': 'preview', 'value': False})
        await viewer.send_json({'type': 'quality', 'value': '720'})
        await viewer.send_json({'type': 'quality', 'value': '1440'})
        self.assertEqual(await phone.receive_json(timeout=1), {'type': 'quality', 'value': '1440'})
        self.assertFalse(self.studio.previews)
        await phone.close()
        await viewer.close()
