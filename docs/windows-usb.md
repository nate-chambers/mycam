# Install MyCam USB without a Mac

You can build the iPhone app in Ubuntu on Windows. [xtool](https://xtool.sh/documentation/xtool/installation-linux/) extracts Apple's iOS software development kit (SDK) from the Xcode download. You never have to open Xcode.

Finish the [Windows setup](../README.md#set-up-windows-first) first. If you have access to a Mac, you can [sign in directly through Xcode](xcode.md) and skip the Linux tools.

## 1. Install Ubuntu

Open PowerShell as administrator and run the [Windows Subsystem for Linux installer](https://learn.microsoft.com/windows/wsl/install).

```powershell
wsl --install -d Ubuntu
```

Restart if asked. Open Ubuntu and choose a Linux username and password. You'll use that password for `sudo` in Ubuntu. The MyCam launchers call the distribution named `Ubuntu`. If you already use WSL, check the names with `wsl -l -v` in PowerShell.

In Ubuntu, install the command-line tools.

```bash
sudo apt update
sudo apt install -y curl git python3 unzip usbmuxd
```

Skip USB passthrough if you see it in a general WSL guide. MyCam uses a local relay so xtool can reach the phone through Apple Devices or iTunes on Windows.

## 2. Install Swift and xtool in Ubuntu

MyCam builds on Ubuntu 24.04 with Swift 6.4.3 and xtool 1.24.0. Follow [Swift's Linux instructions](https://www.swift.org/install/linux/) to install Swiftly and the dependencies for your Ubuntu release. In Ubuntu, select Swift 6.4.3.

```bash
swiftly install 6.4.3
swiftly use 6.4.3
swift --version
```

Install [xtool 1.24.0](https://github.com/xtool-org/xtool/releases/tag/1.24.0) in your Ubuntu home folder.

```bash
mkdir -p "$HOME/.local/bin"
curl -fL "https://github.com/xtool-org/xtool/releases/download/1.24.0/xtool-$(uname -m).AppImage" \
  -o "$HOME/.local/bin/xtool"
chmod +x "$HOME/.local/bin/xtool"
export PATH="$HOME/.local/bin:$PATH"
xtool --version
```

If Ubuntu reports a missing `libfuse.so.2`, install `libfuse2t64` on Ubuntu 24.04 and try again. If a new terminal can't find xtool, repeat the `export PATH` line.

## 3. Download Xcode and sign in

1. In your Windows browser, open [Apple Developer downloads](https://developer.apple.com/download/all/?q=Xcode). Sign in with your Apple Account, complete verification and review any developer agreement Apple presents.
2. Download the **Xcode 27.1** `.xip` archive for this toolchain. For other releases, check [xtool's version requirements](https://github.com/xtool-org/xtool/blob/main/Documentation/xtool.docc/Installation-Linux.md) before downloading. Keep the archive intact.
3. In Ubuntu, run `xtool setup`. You'll sign in a second time so xtool can sign the app.

With a free Apple Account, choose **Password**. Type your Apple Account email, password and two-factor code into the local prompts. Choose your **Personal Team** if asked. Password mode uses private Apple APIs and may contact a third-party device identification service. Use a separate development account if you prefer. With a paid membership, xtool also supports an [App Store Connect team API key](https://developer.apple.com/documentation/appstoreconnectapi/creating-api-keys-for-app-store-connect-api).

When xtool asks for the archive, supply the Linux path. For example, a file saved at `C:\Users\Alex\Downloads\Xcode_27.1.xip` appears in Ubuntu as `/mnt/c/Users/Alex/Downloads/Xcode_27.1.xip`. Replace the username and filename with yours.

Wait for extraction to finish. Check both the account and the SDK.

```bash
xtool auth status
xtool sdk status
swift sdk list
```

Look for a signed-in account, an installed Darwin SDK and `darwin` in the last command's output. Keep the account and team details out of screenshots. If only the SDK is missing, run `xtool sdk install "/mnt/c/Users/Alex/Downloads/Xcode_27.1.xip" --slim` with your own path.

## 4. Install on the phone

1. Turn off **Personal Hotspot → Allow Others to Join** on the iPhone. Connect just that iPhone to Windows with a data cable. Unlock it, tap **Trust** and leave Apple Devices or iTunes open.
2. From the extracted MyCam folder in Windows, double-click `Install or Renew MyCam USB.cmd`. On the first run, check the active team before answering **y**. MyCam remembers the team for future installs.
3. If xtool offers to revoke a development certificate, check which projects use it before agreeing. Revoking one can affect other apps. Cancel if you don't recognize it.
4. If iOS requests [Developer Mode](https://developer.apple.com/documentation/xcode/enabling-developer-mode-on-a-device), turn it on under **Settings → Privacy & Security**, restart the phone and confirm. If prompted to trust the developer, go to **Settings → General → VPN & Device Management** and verify your own account. Keep the phone online until Apple finishes verification.

When the installer finishes, open **MyCam USB** on the iPhone and tap **Start camera**. You should see live video in the [PC monitor](http://127.0.0.1:9443/). [Select OBS Virtual Camera](../README.md#start-a-call) in your video app.

## Renew the app

A [free Personal Team profile](https://developer.apple.com/help/account/basics/about-your-developer-account) lasts seven days. Connect the unlocked iPhone and run `Install or Renew MyCam USB.cmd` again. Leave the SDK and original project files in place. If the login has expired, `Sign in to xtool.cmd` opens the password login. For an API key, use `xtool auth login --mode key` in Ubuntu.

If MyCam reports a different team, check `xtool auth status` and sign back in with the original team. The installer saves its choice in `%LOCALAPPDATA%\MyCam\xtool-team.txt`. For other connection problems, see [USB troubleshooting](using-mycam.md#the-pc-is-waiting-for-the-iphone).
