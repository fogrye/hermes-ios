#!/usr/bin/env python3
"""Contact sheets of one audit configuration: portrait and landscape of every screen side by side, 10 screens a page.

    landscape-contact-sheet.py SCREENS_DIR audit-<device>-<ios>-<appearance>

Reads SCREENS_DIR/<prefix>-<screen>-<portrait|landscape>.png (landscape already upright) and writes
SCREENS_DIR/<prefix>-contact-<n>.png. Needs Pillow.
"""
import glob
import os
import re
import sys

from PIL import Image, ImageDraw

PER_PAGE = 10
PORTRAIT_WIDTH = 170
LANDSCAPE_WIDTH = 380
LABEL = 20
GAP = 8


def main():
    directory, prefix = sys.argv[1], sys.argv[2]
    screens = {}
    for path in glob.glob(os.path.join(directory, prefix + "-*-*.png")):
        match = re.match(re.escape(prefix) + r"-(.+)-(portrait|landscape)\.png$", os.path.basename(path))
        if match:
            screens.setdefault(match.group(1), {})[match.group(2)] = path
    names = sorted(screens)
    for stale in glob.glob(os.path.join(directory, prefix + "-contact-*.png")):
        os.remove(stale)
    if not names:
        print("no screenshots for " + prefix)
        return 1
    pages = [names[i:i + PER_PAGE] for i in range(0, len(names), PER_PAGE)]
    for number, page in enumerate(pages, 1):
        row_height = LABEL + int(PORTRAIT_WIDTH * 2.2) + GAP
        sheet = Image.new("RGB", (PORTRAIT_WIDTH + LANDSCAPE_WIDTH + 3 * GAP, row_height * len(page) + GAP), (128, 128, 128))
        draw = ImageDraw.Draw(sheet)
        for row, name in enumerate(page):
            top = GAP + row * row_height
            draw.text((GAP, top + 3), "%s   (%d of %d)" % (name, number, len(pages)), fill=(255, 255, 255))
            for kind, left, width in (("portrait", GAP, PORTRAIT_WIDTH), ("landscape", 2 * GAP + PORTRAIT_WIDTH, LANDSCAPE_WIDTH)):
                path = screens[name].get(kind)
                if not path:
                    draw.text((left + 4, top + LABEL + 4), "missing " + kind, fill=(255, 80, 80))
                    continue
                image = Image.open(path).convert("RGB")
                image = image.resize((width, int(image.height * width / image.width)))
                sheet.paste(image, (left, top + LABEL))
        # Portrait is taller than the row: scale the whole sheet's rows to what was pasted.
        out = os.path.join(directory, "%s-contact-%d.png" % (prefix, number))
        sheet.save(out)
        print(out)
    return 0


if __name__ == "__main__":
    sys.exit(main())
