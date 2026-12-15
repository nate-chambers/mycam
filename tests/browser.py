"""Live integration test using a browser-generated video source, never a physical camera."""
from pathlib import Path
import os
import subprocess
import sys
import time
from urllib.request import urlopen
from playwright.sync_api import sync_playwright, expect

OUT = Path(".test-output")
OUT.mkdir(exist_ok=True)
PC = "http://127.0.0.1:19443"
PHONE = "http://localhost:19443"
venv = Path(os.environ["LOCALAPPDATA"]) / "MyCam/venv/Scripts/python.exe"
errors = []


def check(page, name):
    page.on("pageerror", lambda e: errors.append(f"{name}: {e}"))
    page.on("console", lambda entry: print(name, entry.text) if entry.type == "error" else None)
    page.set_default_timeout(8500)


def snap(page, name):
    page.screenshot(path=OUT / (name + ".png"))
    assert page.evaluate("document.body.scrollWidth <= innerWidth && document.body.scrollHeight <= innerHeight")


def go(p):
    browser = p.chromium.launch(channel="chrome", headless=True, args=[
        "--use-fake-device-for-media-stream", "--use-fake-ui-for-media-stream",
        "--disable-background-timer-throttling", "--disable-renderer-backgrounding",
        "--disable-backgrounding-occluded-windows"])
    pc = browser.new_page(viewport={"width": 1280, "height": 800})
    check(pc, "pc")
    pc.goto(PC)
    expect(pc.locator("#connection")).to_have_text("Waiting for iPhone")
    preview = any(arg in sys.argv for arg in ("--stalled-encoder", "--4k", "--1440"))
    if preview:
        pc.locator("#webcam").click()
        expect(pc.locator("#output")).to_contain_text("Preview only")
    snap(pc, "idle")
    phone = browser.new_page(viewport={"width": 390, "height": 844}, is_mobile=True, has_touch=True)
    check(phone, "phone")
    if "--stalled-encoder" in sys.argv:
        # Simulate a browser accepting H.264 configuration but never emitting a chunk.
        phone.add_init_script("""window.VideoEncoder = class {
            static async isConfigSupported() {return {supported: true}}
            configure() {this.state = 'configured'}
            encode() {}
            close() {this.state = 'closed'}
        }""")
    phone.goto(PHONE)
    expect(phone.locator("#connection")).to_have_text("PC connected")
    snap(phone, "phone")
    phone.locator("#quality").select_option("2160" if "--4k" in sys.argv else "1440" if "--1440" in sys.argv else "1080")
    phone.locator("#start").click()
    try:
        expect(pc.locator("#fps")).not_to_be_empty(timeout=10000)
        print("video", pc.locator("#hud").inner_text(), phone.locator("#size").inner_text(), pc.locator("#output").inner_text())
        expect(phone.locator("#delivery")).to_have_text("Live")
        if preview:
            if "--stalled-encoder" in sys.argv:
                expect(phone.locator("#size")).to_contain_text("JPEG")
            else:
                expect(phone.locator("#size")).to_contain_text("3840" if "--4k" in sys.argv else "2560")
                expect(phone.locator("#size")).not_to_contain_text("JPEG")
            expect(pc.locator("#preview")).to_be_visible()
            assert pc.evaluate("document.querySelector('canvas').getContext('2d').getImageData(0,0,500,500).data.some((n,i)=>i%4!==3 && n>0)")
            expect(pc.locator("#output")).to_contain_text("Preview only")
            phone.locator("#stop").click()
            expect(pc.locator("#title")).to_have_text("iPhone connected")
            assert not errors, errors
            return
        expect(pc.locator("#output")).to_contain_text("Sending video")
        snap(pc, "pc-live")
        snap(phone, "phone-live")
        probe = subprocess.run(["ffmpeg", "-hide_banner", "-loglevel", "error", "-f", "dshow",
                                "-i", "video=OBS Virtual Camera", "-frames:v", "1",
                                "-vf", "scale=4:4", "-pix_fmt", "rgb24", "-f", "rawvideo", "-"],
                               capture_output=True, timeout=15, check=True)
        pixels = probe.stdout
        assert len(pixels) == 48 and sum(pixels[1::3]) > sum(pixels[0::3]), "No green test frame from OBS"
        print("Confirmed OBS DirectShow output")
        pc.locator("#preview").click()
        if "autofocus" in pc.locator("#focusMode").inner_text():
            expect(pc.locator("#toast")).to_contain_text("automatically")
        assert pc.evaluate("document.querySelector('canvas').getContext('2d').getImageData(0,0,500,500).data.some((n,i)=>i%4!==3 && n>0)")
        assert urlopen(PC + "/frame.jpg").read(2) == b"\xff\xd8"
        pc.locator("#webcam").click()
        expect(pc.locator("#output")).to_contain_text("Preview only")
        pc.locator("#webcam").click()
        expect(pc.locator("#output")).to_contain_text("Sending video")
        pc.locator("#black").click()
        expect(phone.locator("#curtain")).to_be_visible()
        phone.wait_for_timeout(5700)
        snap(phone, "black")
        phone.locator("#curtain").click()
        expect(pc.locator("#blackText")).to_have_text("Black screen")
        phone.set_viewport_size({"width": 844, "height": 390})
        snap(phone, "landscape")
        pc.locator("#flip").click()
        phone.wait_for_timeout(1400)
        expect(pc.locator("#fps")).not_to_be_empty()
        pc.locator("#quality").select_option("1440")
        phone.wait_for_timeout(2400)
        expect(phone.locator("#quality")).to_have_value("1440")
        expect(pc.locator("#fps")).not_to_be_empty()
        print("1440", pc.locator("#hud").inner_text(), phone.locator("#size").inner_text())
        pc.locator("#stop").click()
        expect(phone.locator("#start")).to_be_visible()
        expect(pc.locator("#title")).to_have_text("iPhone connected")
        phone.evaluate("window.VideoEncoder = undefined")
        phone.locator("#quality").select_option("1080")
        phone.locator("#start").click()
        expect(phone.locator("#size")).to_contain_text("JPEG")
        expect(pc.locator("#size")).to_contain_text("1920")
        expect(pc.locator("#fps")).to_be_visible()
        expect(pc.locator("#fps")).not_to_be_empty()
        print("JPEG fallback", pc.locator("#hud").inner_text())
        phone.locator("#stop").click()
        phone.close()
        expect(pc.locator("#title")).to_have_text("Connect your iPhone")
        assert not errors, errors
    except Exception:
        print("Errors", errors)
        for page, name in [(pc, "pc"), (phone, "phone")]:
            if not page.is_closed():
                print(name, page.locator('body').inner_text())
                page.screenshot(path=OUT / (name + "-error.png"))
        raise
    finally:
        browser.close()


if __name__ == "__main__":
    with sync_playwright() as playwright:
        process = subprocess.Popen([venv, "tests/harness.py"])
        try:
            for _ in range(40):
                try:
                    urlopen(PC + "/health", timeout=1)
                    break
                except OSError:
                    time.sleep(.25)
            go(playwright)
            print("OK")
        finally:
            process.terminate()
            process.wait()
