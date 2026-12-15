# Install MyCam USB with Xcode

Start on the [Windows PC you'll use for calls](../README.md#set-up-windows-first). It creates an Xcode project paired with that PC. You'll use the Mac to sign and install the app on your iPhone, then again when you renew or update it.

You'll need an iPhone running iOS 17 or later, a USB data cable, an Apple Account and a Mac that can run [a version of Xcode compatible with your phone](https://developer.apple.com/xcode/system-requirements). A free account is enough to install the app on your own phone.

## 1. Prepare the project on Windows

1. In the extracted MyCam folder, double-click `Prepare for Xcode.cmd`. Let the first run finish downloading the Windows dependencies.
2. Press **Win + R**, paste `%LOCALAPPDATA%\MyCam` and press Enter. You should see a folder named `Xcode`.
3. Copy that **whole folder** to a private location on your Mac, for example with a USB drive. Copying just the project icon leaves the Swift files behind.

Before you unplug the drive, check that the Mac has `MyCamUSB.xcodeproj`, `Sources`, `Assets.xcassets` and `Info.plist`. Keep the folder out of public shares and Git. Its `Sources/MyCamUSB/Pairing.swift` file contains the same secret as `usb.key` on Windows.

## 2. Sign in to Apple on the Mac

1. Install [Xcode from the Mac App Store](https://apps.apple.com/app/xcode/id497799835). Open it once, finish the initial setup and install iOS support if prompted. You can also find it under **Xcode → Settings → Components**.
2. Go to **Xcode → Settings → Apple Accounts**. Some versions call this pane **Accounts**. Click **+** or **Add Apple Account**.
3. Sign in with your Apple Account. Approve the sign-in on a trusted device and enter the verification code in Apple's prompt if asked. MyCam never needs your Apple password.
4. Select the account. With a free account, look for your name followed by **Personal Team**. If Apple asks you to complete registration, sign in at [Apple Developer](https://developer.apple.com/account/) and review the agreement there.

## 3. Pair the iPhone with the Mac

Connect the unlocked phone to the Mac. Allow the accessory on the Mac and tap **Trust** on the iPhone if asked. Enter the phone's passcode. The Mac and Windows PC each need their own trust approval.

Open `MyCamUSB.xcodeproj` from the folder you copied. In the toolbar, choose **MyCamUSB** and select your actual iPhone as the run destination. Give Xcode time to prepare the device. A simulator can't test the cable or your iPhone's lenses.

If Xcode asks for Developer Mode, open **Settings → Privacy & Security → Developer Mode** on the iPhone. Turn it on, restart, unlock and confirm the prompt. The switch can stay hidden until Xcode starts pairing. [Apple explains the security implications and confirmation steps](https://developer.apple.com/documentation/xcode/enabling-developer-mode-on-a-device).

## 4. Choose your signing team and run

1. Click the blue **MyCamUSB** project in the left sidebar. Under **Targets**, click **MyCamUSB** and open **Signing & Capabilities**.
2. Leave **Automatically manage signing** on. Choose your **Personal Team** from the **Team** menu or the **Set Up Signing** dialog. Keep the bundle identifier that Windows generated.
3. If Xcode offers **Register Device**, click it. Wait for any signing errors to clear. Xcode creates the development certificate and provisioning profile. [Apple's signing guide](https://developer.apple.com/documentation/xcode/running-your-app-on-simulated-or-physical-devices) shows these controls.
4. Choose **Product → Run** or press **⌘R**. If macOS asks for permission to use your signing key, check that the prompt is from Xcode or codesign. A login keychain prompt usually expects your Mac login password.
5. If the phone reports an untrusted developer, open **Settings → General → VPN & Device Management**. Under **Developer App**, select your own account and follow the trust or verification prompt. Keep the phone online for verification, then run again.

When **MyCam USB** opens and shows **Connect by USB**, the install worked. Click Stop in Xcode. The app stays installed.

## 5. Move the cable to Windows

Turn off **Settings → Personal Hotspot → Allow Others to Join** on the iPhone. Connect it to Windows, open Apple Devices or iTunes, then double-click `Start MyCam USB.cmd`. Open **MyCam USB** on the phone. When **Ready to stream** appears, tap **Start camera** and allow camera access.

Once the [PC monitor](http://127.0.0.1:9443/) shows **Live**, select **OBS Virtual Camera** in your video app. If the monitor still says **Waiting for iPhone**, [check the USB connection](using-mycam.md#the-pc-is-waiting-for-the-iphone).

## Renew the app

With a [free Personal Team](https://developer.apple.com/help/account/basics/about-your-developer-account), the provisioning profile lasts seven days from issue. If the phone says the app is no longer available, reconnect it to the Mac, open the same project, select the same team and iPhone, and press **⌘R** again. Keep the same bundle identifier. A weekly profile renewal doesn't require revoking a certificate.

For an app update, download the new Windows files, run `Prepare for Xcode.cmd` again and copy the new folder to the Mac. Select your team in the refreshed project. Windows reuses the pairing key and bundle identifier it saved in `%LOCALAPPDATA%\MyCam`.

## If Xcode stops you

| What you see | What to check |
| --- | --- |
| No iPhone in the destination list | Unlock the phone, confirm trust in Finder and check the cable. Check Device Hub or **Window → Devices and Simulators** in older Xcode versions. |
| Missing iOS support | Install the requested iOS platform in Xcode settings. If the phone runs a newer iOS version than Xcode supports, update Xcode. |
| Signing requires a development team | Select the app target, choose your account under **Team** and check that automatic signing is on. |
| Bundle identifier is unavailable | Choose a unique reverse-domain identifier, such as `com.yourname.mycamusb` with your own suffix. Save that value in `%LOCALAPPDATA%\MyCam\bundle-id.txt` before the next export. |
| Missing `Pairing.swift` or `Cannot find Pairing in scope` | Export from the Windows PC again and copy the entire generated folder. Opening the source package from GitHub skips pairing. |
| It installs but won't pair with the PC | Rebuild from the project generated by that PC and Windows user account. The Apple signing identity and the USB pairing key serve different purposes. |
