# Using MyCam

Once the PC shows **Live**, try the rear 1× lens at 1440p and 60 fps over USB. Use 30 fps for less power draw or in dim rooms. The phone remembers your USB resolution and frame rate.

## Take photos and record on iPhone

1. Open **MyCam USB** and select **On iPhone**. If you're streaming, tap **Stop** first. This page closes the USB connection and works with the phone unplugged.
2. Choose **0.5×** for ultra wide, **1×** for the normal rear camera, **Tele** for telephoto or **Front** for selfies. Only available cameras appear. Tap the preview to lock focus, or open **Controls** for manual focus, **Auto**, exposure, brightness and contrast. Focus options depend on the lens.
3. For a still, choose **Photo** and tap the white shutter. For a clip, choose **Video**, check the microphone and tap the resolution and frame rate to change them. Tap the red button to start and the square to stop. You can still adjust the image and zoom while recording. Pick a new lens or video format between clips.
4. Allow MyCam to add items to Photos when prompted. Look for **Saved to Photos**, then open the iPhone Photos app. If a save fails, keep MyCam open and tap **Try again** to retry with the same capture.

Video mode asks for microphone access for sound. Tap the mic to record silently, or leave access off in Settings. Select the orientation before starting a clip and keep the app in the foreground. Leaving the app ends the recording and starts saving it. Returning opens the preview without starting another recording.

Choose **Stream to PC** to reconnect. If the controls fill the landscape panel, tap **Hide** first. USB and local video share the last selected resolution and frame rate.

## Set up the shot

- Click a detail in the PC preview or tap it on the iPhone to focus once and lock the distance. Choose **Auto** to resume continuous autofocus at the center. MyCam USB disables face priority.
- For manual focus, drag the slider from **Near** to **Far**. Use the arrow keys on the PC for small adjustments. The slider shows relative lens position. The ƒ-number is the lens aperture. Fixed-focus lenses have no focus slider.
- To soften the background, move a little closer to the rear 1× lens and leave space behind you. Focus on the nearer eye. If the camera can't focus that close, move it back a few inches. **Tele** gives tighter framing in good light. MyCam doesn't add artificial blur.
- **Flip** switches between front and rear cameras. Changing lenses resets digital zoom. Use the iPhone slider or the PC zoom menu to reframe.
- **Exposure** adjusts the camera's automatic exposure target in EV. **Brightness** and **Contrast** adjust the image after capture. The changes appear in both previews, the virtual camera and snapshots. **Reset** returns all three sliders to zero.

In Safari, expect autofocus. Lens and zoom options vary by phone and browser version. Use the native USB app for manual focus and image adjustments.

## Resolution and frame rate

Both modes offer 1080p, 1440p and 4K. Wi-Fi requests up to 30 fps. USB can request 60 fps. When the selected lens lacks a native 1440p mode, the phone can scale down a 4K frame to 2560 × 1440. A lens that can't deliver the requested format may fall back to 1080p or 30 fps.

Read the numbers beside **Live** to see what Windows actually decoded. Hover over the USB frame counter to compare the capture and encoder rates with Windows processing time. Your calling app may send a smaller picture or fewer frames.

For choppy video, try 1080p at 30 fps. If the picture freezes after a resolution change, reselect **OBS Virtual Camera** in your call app.

## Keep the stream running

Leave the iPhone unlocked with MyCam in the foreground. [iOS can pause the camera in the background](https://developer.apple.com/documentation/avfoundation/avcapturesession/interruptionreason/videodevicenotavailableinbackground). Safari requests a [screen wake lock](https://webkit.org/blog/16574/webkit-features-in-safari-18-4/) when available. If the phone locks, reopen MyCam and tap **Start camera** again.

**Black** on the phone or **Black screen** on the PC hides the phone's preview and controls. The camera keeps running. Tap the black screen or choose **Show screen** on the PC to bring the picture back.

**Save frame** downloads one JPEG at the received resolution. Streaming sends video only and never requests microphone access. Check your call app separately for recording and microphone settings.

## The PC is waiting for the iPhone

1. Check the mode at the top of the monitor. **USB** needs the installed **MyCam USB** app. The Safari icon is for [Wi-Fi](wifi.md). Close the phone app before changing modes.
2. Use a data cable and connect only one iPhone or iPad. Unlock it, tap **Trust** if asked, and check that Apple Devices or iTunes can see it. Leave that app running, especially with the Microsoft Store version of iTunes.
3. If the phone says **Reinstall from this PC to pair**, use the [Xcode export](xcode.md) or [Windows installer](windows-usb.md) from this Windows account. `Pair iPhone.cmd` only selects a Wi-Fi phone.
4. If iOS won't launch the app after a week, renew it using the same signing team. If it opens but can't start the camera, check **Settings → Privacy & Security → Camera** and close other camera apps.

## The preview works but my call has no picture

Close other programs sending video to the OBS driver. Switch **OBS Virtual Camera** off and back on in MyCam, then select it again in the call. If it's missing from the list, follow [OBS's Windows driver repair steps](https://obsproject.com/kb/virtual-camera-troubleshooting) and restart the calling app.

## Windows switched to my hotspot

On the iPhone, turn off **Settings → Personal Hotspot → Allow Others to Join**. Reconnect the PC to your usual Wi-Fi if needed. [Apple explains why a computer can join the hotspot when you plug the phone in](https://support.apple.com/en-us/111785). The separate Apple Mobile Device Ethernet connection can carry internet traffic even while the video stays on the cable.

## The monitor won't open

Run the launcher again. If the server is running, open [the monitor](http://127.0.0.1:9443/) in Edge or Chrome on the PC. If it still won't load, check `%LOCALAPPDATA%\MyCam\mycam.log`. Remove account names, device identifiers, paths and private network addresses before sharing an error.
