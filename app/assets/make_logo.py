"""Draws the app's logo everywhere it's needed: a briefcase made of list rows, with one picked out. Run from app/ (needs Pillow)."""
import sys
from PIL import Image, ImageDraw

BACK, CASE, PICK = "#173029", "#F3F0E8", "#7FB3A0"
ROWS, H, R = [(31, 41.5, 42), (36, 53.5, 42), (31, 65.5, 42)], 10.5, 2.6  # x, y, width on a 108-unit square
CX = 52  # middle of the case, where the handle sits
RES = "android/app/src/main/res/"


def bar(x, y, w, color):
    return (f'<path android:fillColor="{color}" android:pathData="M{x + R},{y}h{w - 2 * R}a{R},{R} 0 0 1 {R},{R}v{H - 2 * R}a{R},{R} 0 0 1 -{R},{R}'
            f'h-{w - 2 * R}a{R},{R} 0 0 1 -{R},-{R}v-{H - 2 * R}a{R},{R} 0 0 1 {R},-{R}z"/>')


def vector(name, case, pick, size=108, view=108, dx=0, dy=0):
    handle = (f'<path android:strokeColor="{case}" android:strokeWidth="4.4" android:strokeLineJoin="round" '
              f'android:pathData="M{CX - 8.5},42.5v-5.5a4,4 0 0 1 4,-4h9a4,4 0 0 1 4,4v5.5"/>')
    parts = [handle] + [bar(*row, pick if i == 1 else case) for i, row in enumerate(ROWS)]
    with open(RES + f"drawable/{name}.xml", "w") as f:
        f.write(f'<vector xmlns:android="http://schemas.android.com/apk/res/android" android:width="{size}dp" android:height="{size}dp" '
                f'android:viewportWidth="{view}" android:viewportHeight="{view}">\n  <group android:translateX="{dx}" android:translateY="{dy}">\n    '
                + "\n    ".join(parts) + "\n  </group>\n</vector>\n")


def picture(px, shape="round", case=CASE, pick=PICK, box=(18, 18, 90)):
    n = px * 8
    s = n / (box[2] - box[0])
    img = Image.new("RGBA", (n, n), (0, 0, 0, 0))
    d = ImageDraw.Draw(img)
    back = BACK if shape else (0, 0, 0, 0)
    if shape:
        d.rounded_rectangle((0, 0, n - 1, n - 1), radius=n * (0.5 if shape == "circle" else 0.23), fill=BACK)
    at = lambda *p: tuple((v - box[i % 2]) * s for i, v in enumerate(p))  # noqa: E731
    d.rounded_rectangle(at(CX - 10.7, 30.8, CX + 10.7, 50), radius=6.2 * s, fill=case)
    d.rounded_rectangle(at(CX - 6.3, 35.2, CX + 6.3, 50), radius=1.8 * s, fill=back)
    d.rectangle(at(CX - 11, 42, CX + 11, 52), fill=back)
    for i, (x, y, w) in enumerate(ROWS):
        d.rounded_rectangle(at(x, y, x + w, y + H), radius=R * s, fill=pick if i == 1 else case)
    return img.resize((px, px), Image.LANCZOS)


if __name__ == "__main__":
    vector("ic_launcher_foreground", CASE, PICK)
    vector("ic_launcher_monochrome", "#FFFFFF", "#FFFFFF")
    vector("ic_alert", "#FFFFFF", "#FFFFFF", 24, 52, -28.5, -27.4)
    for density, px in dict(mdpi=48, hdpi=72, xhdpi=96, xxhdpi=144, xxxhdpi=192).items():
        picture(px).save(RES + f"mipmap-{density}/ic_launcher.png")
    picture(512).save("assets/logo.png")
    if len(sys.argv) > 1:  # preview sheet
        sheet = Image.new("RGB", (1000, 380), "#3b4a63")
        for px, shape, x in ((320, "circle", 30), (320, "round", 380), (96, "circle", 730), (48, "circle", 850), (48, "round", 920)):
            p = picture(px, shape)
            sheet.paste(p, (x, 30), p)
        for px, x in ((72, 740), (24, 850)):
            p = picture(px, None, "#fff", "#fff", (28.5, 27.4, 80.5))
            sheet.paste(p, (x, 200), p)
        sheet.save(sys.argv[1])
