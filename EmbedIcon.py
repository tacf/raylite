#!/usr/bin/env python3

from pathlib import Path
from PIL import Image

SRC = Path("icon.ico")
DST = Path("icon.inl")

WIDTH = 64
HEIGHT = 64
SYMBOL = "icon_rgba"


def generate_inl(data: bytes) -> str:
    lines = []
    lines.append("// Auto-generated from icon.ico as raw RGBA pixels")
    lines.append("#pragma once")
    lines.append("")
    lines.append(f"static const unsigned int {SYMBOL}_len = {len(data)};")
    lines.append(f"static const unsigned char {SYMBOL}[] = {{")

    for i in range(0, len(data), 16):
        chunk = ", ".join(f"0x{b:02x}" for b in data[i:i + 16])
        if i + 16 < len(data):
            lines.append(f"    {chunk},")
        else:
            lines.append(f"    {chunk}")

    lines.append("};")
    lines.append("")
    return "\n".join(lines)


def main() -> None:
    with Image.open(SRC) as im:
        im = im.convert("RGBA")

        if im.size != (WIDTH, HEIGHT):
            raise SystemExit(
                f"{SRC} decoded to {im.size[0]}x{im.size[1]}, expected {WIDTH}x{HEIGHT}"
            )

        data = im.tobytes()

    content = generate_inl(data)

    if DST.exists() and DST.read_text(encoding="utf-8") == content:
        return

    DST.write_text(content, encoding="utf-8")


if __name__ == "__main__":
    main()