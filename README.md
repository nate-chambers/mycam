# MyCam

MyCam turns your iPhone into a Windows webcam. You can see the shot on your PC and click the preview to lock focus over USB. In your call app, choose **OBS Virtual Camera** and keep your usual microphone. MyCam only sends video.

The installed **MyCam USB** app also has an [**On iPhone** camera](docs/using-mycam.md#take-photos-and-record-on-iphone). Take photos or record video with optional sound straight to Photos. Once installed, the camera works without a cable or a running PC.

## Which setup should I use?

| What you have | Installation guide | Camera options |
| --- | --- | --- |
| A Windows PC and access to a Mac | [Install with Xcode](docs/xcode.md) | USB video, manual focus and up to 4K at 60 fps on supported lenses |
| A Windows PC without a Mac | [Install with WSL and xtool](docs/windows-usb.md) | The same USB app, built in Ubuntu on Windows |
| An iPhone and PC on the same Wi-Fi | [Connect with Safari and Tailscale](docs/wifi.md) | Up to 30 fps. No app signing or weekly reinstall |

For USB, you need an iPhone running iOS 17 or later and a cable that carries data. A free Apple Account works. [Personal Team profiles expire after seven days](https://developer.apple.com/help/account/basics/about-your-developer-account), so you'll need access to your build machine again to renew the app.

**USB works offline after setup.** Turn off **Settings → Personal Hotspot → Allow Others to Join** before plugging in. Windows can [use the iPhone's cellular connection over USB](https://support.apple.com/en-us/111785) for downloads, calls and other internet traffic. The camera feed travels directly over the cable. You can leave Tailscale off.

## Set up Windows first

1. [Download the ZIP](https://github.com/nate-chambers/mycam/archive/refs/heads/main.zip) and choose **Extract All**. Open the folder that contains `Start MyCam USB.cmd`. If you use Git, run `git clone https://github.com/nate-chambers/mycam.git` instead.
2. Install [Python 3.12 for Windows](https://www.python.org/downloads/release/python-31210/). Choose **Windows installer (64-bit)** and include the Python launcher. In PowerShell, run `py -3.12 --version`. You should see `Python 3.12.x`.
3. Install [OBS Studio for Windows](https://obsproject.com/download) for its virtual camera driver. Close OBS or leave **Start Virtual Camera** off. MyCam sends video straight to the driver.
4. For USB, install [Apple Devices](https://apps.microsoft.com/detail/9np83lwlpz9k) or use iTunes for Windows if it already recognizes your iPhone. Unlock the phone, connect it and tap **Trust** if asked. Check that it appears in the Apple app.

Continue with [Xcode](docs/xcode.md), [Windows and xtool](docs/windows-usb.md) or [Safari](docs/wifi.md). Keep the extracted folder together. The setup scripts download the Python packages into `%LOCALAPPDATA%\MyCam\venv` on first use.

## Start a call

1. For USB, open `Start MyCam USB.cmd` and launch **MyCam USB** on the connected iPhone. For Wi-Fi, open `Start MyCam.cmd` and use the Safari link or Home Screen icon.
2. For USB, select **Stream to PC**. Tap **Start camera** and allow camera access. Leave the app open and the iPhone unlocked. **Live** means the PC has decoded a frame.
3. In the [PC monitor](http://127.0.0.1:9443/), make sure **OBS Virtual Camera** is on. Select that camera in your call or recording app.

Start with the rear 1× lens. If the room is dim or the phone gets hot, try 1080p at 30 fps.

**Black screen** hides the iPhone preview while the camera keeps sending video. Use **Stop** to release the camera. Click **Quit** on the PC to shut down MyCam. Closing the browser tab leaves it running.

## Help

- [Camera controls, picture quality and troubleshooting](docs/using-mycam.md)
- [Xcode signing and renewal](docs/xcode.md#renew-the-app)
- [Windows-only renewal](docs/windows-usb.md#renew-the-app)
- [How the connection works, where files live and how to run tests](docs/development.md)

Keep your generated Xcode folder, `usb.key` and iPhone builds private. They contain the secret that pairs your phone with your PC.
