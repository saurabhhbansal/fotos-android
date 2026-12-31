"""Makes the pictures: python3 pictures.py <folder>. phone/ goes to the emulator, drime/<phone>/ into the small Drime.

python3 pictures.py <folder> <photos>: for the pictures in Google Play, from a folder of free photos instead of made-up ones."""
import colorsys
import io
import os
import sys

from PIL import Image, ImageDraw

out = sys.argv[1]


def picture(index, hue, label, taken):
    image = Image.new('RGB', (1200, 900))
    draw = ImageDraw.Draw(image)
    for y in range(900):
        color = colorsys.hsv_to_rgb((hue + y / 9000) % 1, 0.55, 0.95 - y / 1800)
        draw.line([(0, y), (1200, y)], fill=tuple(int(c * 255) for c in color))
    draw.ellipse([350 + 20 * (index % 5), 200, 850, 700], fill=tuple(int(c * 255) for c in colorsys.hsv_to_rgb((hue + 0.5) % 1, 0.7, 0.9)))
    draw.text((40, 40), label, fill='white', font_size=90)
    exif = Image.Exif()
    exif[0x010F], exif[0x0110], exif[0x0132] = 'Fotos', 'Test camera', taken
    # with the time zone, as phones write it: without one, Android does not know when the photo was taken
    exif.get_ifd(0x8769).update({0x9003: taken, 0x9010: '+00:00', 0x9011: '+00:00'})
    data = io.BytesIO()
    image.save(data, 'JPEG', quality=88, exif=exif)
    small = io.BytesIO()
    image.resize((400, 300)).save(small, 'WEBP', quality=80)
    return data.getvalue(), small.getvalue()


def write(folder, name, data):
    os.makedirs(f'{out}/{folder}', exist_ok=True)
    with open(f'{out}/{folder}/{name}', 'wb') as file:
        file.write(data)


def photo(path, taken):
    """A free photo as a camera would have written it"""
    image = Image.open(path).convert('RGB')
    exif = Image.Exif()
    exif[0x010F], exif[0x0110], exif[0x0132] = 'Fotos', 'Camera', taken
    exif.get_ifd(0x8769).update({0x9003: taken, 0x9010: '+00:00', 0x9011: '+00:00'})
    data = io.BytesIO()
    image.save(data, 'JPEG', quality=90, exif=exif)
    image.thumbnail((640, 640))
    small = io.BytesIO()
    image.save(small, 'WEBP', quality=85)
    return data.getvalue(), small.getvalue()


if len(sys.argv) > 2:
    photos = sorted(name for name in os.listdir(sys.argv[2]) if name.endswith('.jpg'))
    for i, name in enumerate(photos):
        path = os.path.join(sys.argv[2], name)
        if i < 21:
            # a few days with several photos each: a full screen
            write('phone', f'PXL_{i + 1:04}.jpg', photo(path, f'2026:12:{20 - i // 7 * 2:02} 1{i % 7}:30:00')[0])
        else:
            data, small = photo(path, '2026:10:01 12:00:00')
            write('drime/Tablet', f'IMG_{i + 1:04}.jpg', data)
            write('drime/Tablet', f'IMG_{i + 1:04}.jpg.small', small)
    sys.exit()

for i in range(24):
    data, small = picture(i, i / 24, f'Drime {i + 1}', f'2026:10:{i % 28 + 1:02} 12:00:00')
    write('drime/iPhone', f'IMG_{i + 1:04}.jpg', data)
    write('drime/iPhone', f'IMG_{i + 1:04}.jpg.small', small)
for i in range(6):
    data, _ = picture(i, i / 6 + 0.05, f'Phone {i + 1}', f'2026:12:{i + 10} 09:30:00')
    write('phone', f'PXL_{i + 1:04}.jpg', data)
for i in range(42):
    data, _ = picture(i, i / 42 + 0.01, f'Later {i + 1}', f'2026:12:{i % 14 + 16} 08:{i:02}:00')
    write('later', f'LATER_{i + 1:04}.jpg', data)
