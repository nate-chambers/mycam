# How MyCam works

[mycam.py](../mycam.py) starts the PC monitor on `127.0.0.1:9443`. [server.py](../server.py) relays controls and video. [camera.py](../camera.py) decodes frames with PyAV and feeds NV12 video to the installed OBS Virtual Camera driver. Only the local PC can use the monitor, download snapshots or quit the server.

## USB

[usb.py](../usb.py) connects to Apple's local device service on `127.0.0.1:27015`. It asks for a physical USB device and opens a channel to the [iPhone listener](../ios/Sources/MyCamUSB/Cable.swift) on the phone's loopback port 47441. Both sides prove they hold the same 32-byte pairing key using HMAC-SHA256. The handshake authenticates the two ends. It adds no encryption to the video.

The phone sends H.264 for most presets. At 4K60 it can use HEVC, with H.264 as a fallback. The PC forwards compressed frames to visible preview tabs while decoding for the virtual camera. The USB preview buffers about 30 ms. Hiding a browser tab pauses its preview without stopping the Windows camera.

`Start MyCam USB.cmd` skips Tailscale. Switching from Wi-Fi to USB shuts down MyCam's Serve process. Neither path changes Windows routing or the phone's hotspot settings.

## On iPhone

The native app closes the USB listener on the **On iPhone** page. [Camera.swift](../ios/Sources/MyCamUSB/Camera.swift) shares its physical lens selection, focus, exposure and zoom between modes. [LocalCapture.swift](../ios/Sources/MyCamUSB/LocalCapture.swift) uses the still-photo output for photos. For video, it writes the same adjusted frames used for preview and optional microphone samples to a temporary movie. The app requests add-only Photos access before capture and removes the temporary movie after a successful save or explicit discard.

## Wi-Fi

[Tailscale Serve](https://tailscale.com/docs/features/tailscale-serve) forwards HTTPS and WebSocket requests to the loopback server. [network.py](../network.py) checks the forwarded host and the paired phone's Tailscale IP addresses, rejects Funnel requests and periodically checks the direct endpoint against the Windows Wi-Fi subnet. It doesn't compare network names. If the direct path disappears, MyCam disconnects the phone.

The browser sender falls back to JPEG if H.264 stalls. **Sending…** means the phone has opened its camera. The PC confirms **Live** after decoding a frame.

## Local files

On Windows, paste `%LOCALAPPDATA%\MyCam` into File Explorer. The launchers create these files as needed.

| Path | Purpose |
| --- | --- |
| `venv` | Windows Python packages |
| `mycam.log` | Startup, connection and decoder diagnostics |
| `phone.txt` | Paired Tailscale device ID |
| `usb.key` | Secret shared by this PC and the native app |
| `bundle-id.txt` | Stable app identifier for both build routes |
| `xtool-team.txt` | Apple team selected for Windows renewals |
| `Xcode` | Generated Mac project, including the private pairing key |
| `MyCamUSB.ipa` | Local xtool build with the pairing key embedded |

[stage.py](../ios/stage.py) copies the Swift sources and generates `Pairing.swift` outside the repository. Xcode uses [the project template](../ios/project.pbxproj). The WSL installer uses [Package.swift](../ios/Package.swift) in `~/mycam-build`. Keep both build directories private. Never attach a generated project, app archive, signing certificate, key or provisioning profile to a GitHub issue.

If the USB key leaks, quit MyCam, move `usb.key` out of the data folder and build a fresh app from Windows. The launcher generates a new key. Replace the old iPhone install and any exported project that contains the old key.

## Tests

From PowerShell in the repository, run the Windows tests with the same interpreter as the launcher.

```powershell
.\setup.cmd
& "$env:LOCALAPPDATA\MyCam\venv\Scripts\python.exe" -m unittest discover -s tests -v
```

The unit tests use synthetic frames and temporary pairing data. The [GitHub checks](../.github/workflows/check.yml) also build the generated Xcode project without signing. A physical iPhone is still needed to test camera permissions, lens changes and USB streaming.

For a local capture check, unplug the iPhone and try each available lens in both **Photo** and **Video**. Compare a neutral shot with one taken after adjusting exposure, brightness and contrast. Verify tap focus, manual focus and **Auto** on supported lenses. Play back portrait and landscape clips with the mic on and off. Check that leaving the app during recording saves one clip, that plugging in the cable keeps the PC idle, and that **Stream to PC** can then reconnect and stream.

For the browser checks, install Chrome and Playwright. These commands use a separate test environment and a loopback fixture on port 19443.

```powershell
py -3.12 -m venv .venv
.\.venv\Scripts\python.exe -m pip install playwright
.\.venv\Scripts\python.exe tests/controls.py
.\.venv\Scripts\python.exe tests/browser.py --1440
```

For a full driver test, install FFmpeg on your PATH, close video calls and stop other virtual camera senders first. Running `.\.venv\Scripts\python.exe tests/browser.py` sends a synthetic green test picture through OBS Virtual Camera and reads it back via DirectShow.
