"""PNG-иконки приложения (старые Android и iOS) из того же рисунка, что и векторная
android/app/src/main/res/drawable/ic_launcher_foreground.xml. Запуск из корня проекта: python tool/make_icons.py"""
import json
from pathlib import Path

from PIL import Image, ImageDraw

BG, ACCENT, WHITE = (8, 13, 33), (24, 152, 227), (255, 255, 255)
SS = 4  # суперсэмплинг ради сглаживания


def render(px: int, rounded: bool) -> Image.Image:
    # Видимая зона адаптивной иконки — центральные 72 из 108 единиц; её и растягиваем на квадрат.
    n = px * SS
    u = n / 72
    p = lambda x, y: ((x - 18) * u, (y - 18) * u)
    img = Image.new('RGBA' if rounded else 'RGB', (n, n), (0, 0, 0, 0) if rounded else BG)
    d = ImageDraw.Draw(img)
    if rounded:
        d.rounded_rectangle((0, 0, n - 1, n - 1), radius=n * 0.22, fill=BG)
    (x0, y0), (x1, y1) = p(30, 30), p(78, 78)
    d.ellipse((x0, y0, x1, y1), fill=ACCENT)
    pts = [p(43.5, 54.5), p(50.5, 61.5), p(65, 47)]
    w = round(5.5 * u)
    d.line(pts, fill=WHITE, width=w, joint='curve')
    for x, y in (pts[0], pts[-1]):  # круглые концы штриха
        d.ellipse((x - w / 2, y - w / 2, x + w / 2, y + w / 2), fill=WHITE)
    return img.resize((px, px), Image.LANCZOS)


root = Path(__file__).resolve().parent.parent
res = root / 'android/app/src/main/res'
for folder, px in {'mdpi': 48, 'hdpi': 72, 'xhdpi': 96, 'xxhdpi': 144, 'xxxhdpi': 192}.items():
    render(px, rounded=True).save(res / f'mipmap-{folder}/ic_launcher.png')

# iOS: квадрат без прозрачности — углы скругляет система.
ios = root / 'ios/Runner/Assets.xcassets/AppIcon.appiconset'
for im in json.loads((ios / 'Contents.json').read_text())['images']:
    size = float(im['size'].split('x')[0]) * int(im['scale'].rstrip('x'))
    render(round(size), rounded=False).save(ios / im['filename'])
print('ok')
