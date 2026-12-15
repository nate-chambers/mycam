# Connect over Wi-Fi

The Wi-Fi version runs in Safari. It needs Tailscale on both devices and a direct connection over the same Wi-Fi network. You can skip Xcode, Apple signing and the USB installer.

## Pair the phone

1. Finish the [Windows setup](../README.md#set-up-windows-first). Install [Tailscale](https://tailscale.com/download) on Windows and the iPhone. Sign in to the same Tailscale network on both devices. Allow local network access on the iPhone when prompted.
2. In the Tailscale admin console, check **DNS**. Enable MagicDNS and [HTTPS certificates](https://tailscale.com/docs/how-to/set-up-https-certificates). A certificate makes the machine's full Tailscale DNS name visible in public certificate logs. The camera page stays private.
3. Join the same Wi-Fi on both devices. Double-click `Start MyCam.cmd` on Windows. MyCam automatically pairs the only iOS device on a Tailscale network. If you have several, click **Quit**, run `Pair iPhone.cmd`, type the list number beside your iPhone's name and relaunch.
4. In the [PC monitor](http://127.0.0.1:9443/), choose **Wi-Fi** if USB is selected. Scan the QR code with the iPhone Camera and open the link in Safari. Tap **Start camera** and allow camera access.
5. Once **Live** appears on the PC, select **OBS Virtual Camera** in your call app.

For quicker access, use **Share → Add to Home Screen** in Safari. Leave **Open as Web App** on if shown. Close the Safari camera page before opening the saved icon. You can reuse the icon when your router assigns a new address. Scan a new code if you rename the PC in Tailscale or change Tailscale networks.

## If the QR code or picture is missing

- If the monitor opens in USB mode, confirm Tailscale is running and signed in on the PC. Select **Wi-Fi** again. Check `%LOCALAPPDATA%\MyCam\mycam.log` if the switch fails.
- If the link says to join the same Wi-Fi, avoid isolated guest networks. MyCam checks that the phone's direct Tailscale endpoint belongs to the PC's Wi-Fi subnet. It rejects relay-only paths. The Windows adapter must be named `Wi-Fi` unless you adjust `wifi_networks()` in [network.py](../network.py).
- If you replaced the phone, quit MyCam and run `Pair iPhone.cmd` again. This pairing is separate from the USB key.
- If port 9443 is in use, inspect `tailscale serve status` in PowerShell. MyCam leaves existing Serve and Funnel routes alone. You don't need a public Funnel or router port forwarding.

Close the phone page before switching the monitor to USB. Switching to USB or clicking **Quit** stops MyCam's temporary [Tailscale Serve](https://tailscale.com/docs/features/tailscale-serve) process.
