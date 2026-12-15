"""Draw the MyCam icons for Windows, Xcode and the iPhone Home Screen."""
from pathlib import Path
from PIL import Image, ImageDraw

base = Path(__file__).parent
ink = "#171819"


def icon(scale):
    def box(*coords):
        return tuple(x * scale for x in coords)

    image = Image.new("RGB", box(512, 512), "#ff8049")
    for _ in range(4):
        draw = ImageDraw.Draw(image)
        draw.rounded_rectangle(box(82, 82, 215, 123), radius=20 * scale, fill=ink)
        draw.rounded_rectangle(box(82, 82, 123, 215), radius=20 * scale, fill=ink)
        draw.arc(box(82, 82, 183, 183), start=180, end=270, fill=ink, width=42 * scale)
        image = image.transpose(Image.Transpose.ROTATE_90)
    draw = ImageDraw.Draw(image)
    draw.ellipse(box(163, 163, 349, 349), fill=ink)
    return image


if __name__ == "__main__":
    image = icon(1)
    image.save(base / "web/icon.png")
    image.save(base / "MyCam.ico")
    icon(2).save(base / "ios/Assets.xcassets/AppIcon.appiconset/AppIcon.png")
