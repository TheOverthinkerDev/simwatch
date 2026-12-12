#!/usr/bin/env python3
"""Pack module/ into build/SimWatch-<version>.zip (LF line endings are kept as committed)."""
import os
import zipfile

HERE = os.path.dirname(os.path.abspath(__file__))
MOD = os.path.join(HERE, "module")
BINARY = (".ttf", ".otf", ".woff", ".woff2", ".png", ".jpg", ".webp")  # không kiểm tra CRLF trong tệp nhị phân


def version():
    for line in open(os.path.join(MOD, "module.prop"), encoding="utf-8"):
        if line.startswith("version="):
            return line.split("=", 1)[1].strip()
    return "dev"


def main():
    out_dir = os.path.join(HERE, "build")
    os.makedirs(out_dir, exist_ok=True)
    out = os.path.join(out_dir, f"SimWatch-{version()}.zip")
    with zipfile.ZipFile(out, "w", zipfile.ZIP_DEFLATED) as z:
        for root, _, files in os.walk(MOD):
            for fn in sorted(files):
                p = os.path.join(root, fn)
                data = open(p, "rb").read()
                if not fn.lower().endswith(BINARY) and b"\r\n" in data:
                    raise SystemExit(f"CRLF line endings in {p}: shell scripts would break on Android")
                z.write(p, os.path.relpath(p, MOD).replace(os.sep, "/"))
    print(out)


if __name__ == "__main__":
    main()
