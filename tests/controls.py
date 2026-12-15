"""Exercise the desktop USB controls without opening a camera or an OBS driver."""
import json
import subprocess
import time
from urllib.request import urlopen

from playwright.sync_api import sync_playwright, expect

from browser import PC, venv, snap, check, errors


def test_controls(p):
    browser = p.chromium.launch(channel="chrome", headless=True)
    pc = browser.new_page(viewport={"width": 1280, "height": 800})
    check(pc, "USB")
    settings = dict(quality="1080", rate=60, exposure=0, brightness=0, contrast=0, evMin=-2, evMax=2,
                    manualFocus=True, autoFocus=True, focusMode="auto", lensPosition=0.625, fNumber=1.5,
                    side="environment", current="wide", point=True, zoom=dict(min=1, max=10, value=1),
                    devices=[dict(id=name, label=name, short=label, front=False)
                             for name, label in (("wide", "1×"), ("ultra", "0.5×"), ("tele", "Tele"))])
    status = dict(type="status", connected=True, usb=True, url="", webcam=True, sending=True,
                  capture=settings, video=dict(width=1920, height=1080, fps=60, codec="mjpeg", generation=1))

    def connect(ws):
        def receive(message):
            msg = json.loads(message)
            key = msg["type"]
            if key == "resetImage":
                settings.update(exposure=0, brightness=0, contrast=0)
            elif key == "focus":
                assert abs(msg["x"] - 0.5) < 0.01 and abs(msg["y"] - 0.5) < 0.01
                settings.update(focusMode="focusing")
                ws.send(json.dumps(status))
                settings.update(focusMode="locked", lensPosition=0.359)
            elif key == "lensPosition":
                settings.update(focusMode="locked", lensPosition=msg["value"])
            elif key == "autoFocus":
                settings.update(focusMode="auto", lensPosition=0.625)
            elif key == "lens":
                settings.update(current=msg["value"], focusMode="auto", fNumber=2.8)
            elif key == "flip":
                settings.update(side="user", current="front", point=False, autoFocus=False,
                                manualFocus=False, focusMode="fixed", fNumber=2.2)
                settings["devices"].append(dict(id="front", label="Front", short="Front", front=True))
            else:
                settings[key] = msg["value"]
            ws.send(json.dumps(status))
        ws.on_message(receive)
        ws.send(json.dumps(status))

    pc.route_web_socket("**/ws**", connect)
    pc.goto(PC)
    expect(pc.locator("#adjustments")).to_be_visible()
    expect(pc.locator("#fps")).to_have_text("60 fps")
    expect(pc.locator("#depth, #aperture, #distance")).to_have_count(0)
    expect(pc.locator("#focusMode")).to_have_text("ƒ/1.5 · Click to lock focus")
    expect(pc.locator("#lensPosition")).to_have_value("0.625")
    expect(pc.locator("#autoFocus")).to_have_attribute("aria-pressed", "true")
    pc.locator("#preview").click()
    expect(pc.locator("#focusMode")).to_contain_text("Focus locked")
    expect(pc.locator("#lensPosition")).to_have_value("0.359")
    expect(pc.locator("#autoFocus")).to_have_attribute("aria-pressed", "false")
    pc.locator("#lensPosition").fill("0.413")
    expect(pc.locator("#lensPosition")).to_have_attribute("aria-valuetext", "41.3% from near to far")
    pc.locator("#lensPosition").press("ArrowRight")
    expect(pc.locator("#lensPosition")).to_have_value("0.414")
    pc.locator("#autoFocus").click()
    expect(pc.locator("#autoFocus")).to_have_attribute("aria-pressed", "true")
    expect(pc.locator("#lensPosition")).to_have_value("0.625")
    for name, value in (("brightness", "20"), ("contrast", "-15"), ("exposure", "0.5")):
        pc.locator("#" + name).fill(value)
        expect(pc.locator("#" + name + "Value")).to_contain_text(value)
    pc.get_by_role("button", name="tele", exact=True).click()
    pc.get_by_role("button", name="30 fps").click()
    expect(pc.locator("[data-fps='30']")).to_have_attribute("aria-pressed", "true")
    assert [settings[key] for key in ("current", "brightness", "contrast", "exposure", "rate")] == ["tele", 20, -15, 0.5, 30]
    assert pc.locator("#quality option").all_text_contents() == ["1080p", "1440p", "4K (2160p)"]
    pc.locator("#quality").select_option("1440")
    expect(pc.locator("#quality")).to_have_value("1440")
    pc.get_by_role("button", name="60 fps").click()
    pc.locator("#lensPosition").fill("0.472")
    expect(pc.locator("#focusMode")).to_have_text("ƒ/2.8 · Focus locked")
    assert (settings["lensPosition"], settings["quality"], settings["rate"]) == (0.472, "1440", 60)
    snap(pc, "usb-controls")
    pc.locator("#resetImage").click()
    for key in ("brightness", "contrast", "exposure"):
        expect(pc.locator("#" + key)).to_have_value("0")
    expect(pc.locator("#lensPosition")).to_have_value("0.472")
    pc.set_viewport_size({"width": 970, "height": 610})
    snap(pc, "usb-small")
    pc.locator("#flip").click()
    expect(pc.locator("#focusMode")).to_have_text("ƒ/2.2 · Fixed focus")
    expect(pc.locator("#focusControl")).to_be_hidden()
    assert not errors, errors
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
            test_controls(playwright)
            print("USB controls OK")
        finally:
            process.terminate()
            process.wait()
