"""Inventory a Tiny Swords download before wiring it into the manifest.

Usage (from the project root):
    py -3 -I tools/inspect_assets.py "C:/Users/<you>/Downloads/Tiny Swords (Free Pack).zip"

Extracts the archive into godot/assets/tiny_swords/_pack/ (ignored by git)
and writes godot/assets/tiny_swords/inventory.md listing every PNG with its
pixel size and, for horizontal strips, a likely frame count. The manifest
(godot/assets/tiny_swords/manifest.json) is then written from this real
inventory rather than from assumed filenames. Only the standard library is
used, and PNG headers are read without decoding any image.
"""
import struct
import sys
import zipfile
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
DEST = ROOT / 'godot' / 'assets' / 'tiny_swords'
PACK = DEST / '_pack'


def png_size(path):
    with open(path, 'rb') as f:
        head = f.read(24)
    if len(head) < 24 or head[:8] != b'\x89PNG\r\n\x1a\n':
        return None
    return struct.unpack('>II', head[16:24])


def safe_extract(zip_path, target):
    target = target.resolve()
    with zipfile.ZipFile(zip_path) as z:
        for info in z.infolist():
            out = (target / info.filename).resolve()
            if target not in out.parents and out != target:
                raise SystemExit(f'Refusing unsafe path in archive: {info.filename}')
        z.extractall(target)


def guess_frames(w, h):
    # Strips of square frames are the common pack convention; report, don't trust.
    if h and w % h == 0 and w // h > 1:
        return f'{w // h} frames of {h}x{h} (if a square-frame strip)'
    return ''


def main():
    if len(sys.argv) != 2:
        raise SystemExit(__doc__)
    src = Path(sys.argv[1])
    if not src.is_file():
        raise SystemExit(f'Not found: {src}')
    PACK.mkdir(parents=True, exist_ok=True)
    safe_extract(src, PACK)
    rows = []
    for p in sorted(PACK.rglob('*')):
        if p.suffix.lower() == '.png':
            size = png_size(p)
            if size:
                rows.append((p.relative_to(PACK).as_posix(), size[0], size[1], guess_frames(*size)))
    lines = ['# Tiny Swords inventory', '', f'Source: `{src.name}`, {len(rows)} PNG files.', '',
             '| File | Width | Height | Notes |', '|---|---:|---:|---|']
    lines += [f'| `{f}` | {w} | {h} | {n} |' for f, w, h, n in rows]
    licences = [p.relative_to(PACK).as_posix() for p in PACK.rglob('*') if p.suffix.lower() in ('.txt', '.md', '.pdf')]
    if licences:
        lines += ['', 'Text files in the pack (read for licence terms):', ''] + [f'- `{t}`' for t in licences]
    (DEST / 'inventory.md').write_text('\n'.join(lines) + '\n', encoding='utf-8')
    print(f'{len(rows)} PNGs inventoried -> {DEST / "inventory.md"}')


if __name__ == '__main__':
    main()
