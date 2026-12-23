"""Collect the distributed license texts and generate an offline license page."""
from html import escape
from pathlib import Path
import re
import shutil

def generate(root: Path) -> None:
    OUTPUT = root / "Resources" / "licenses"
    OUTPUT.mkdir(parents=True, exist_ok=True)

    licenses = (
        ("Tubie", "LICENSE", "Tubie-LICENSE.txt"),
        ("PSTCollectionView", "vendor/PSTCollectionView/LICENSE", "PSTCollectionView-LICENSE.txt"),
        ("Mbed TLS", "vendor/mbedtls/LICENSE", "mbedtls-LICENSE.txt"),
        ("libwebp", "vendor/libwebp/COPYING", "libwebp-LICENSE.txt"),
        ("libwebp patent grant", "vendor/libwebp/PATENTS", "libwebp-PATENTS.txt"),
        ("libwebp authors", "vendor/libwebp/AUTHORS", "libwebp-AUTHORS.txt"),
    )
    notices = root / "THIRD-PARTY-NOTICES.md"
    shutil.copyfile(notices, OUTPUT / "THIRD-PARTY-NOTICES.txt")

    parts = [
        '<!DOCTYPE html><html><head><meta charset="utf-8">',
        '<meta name="viewport" content="width=device-width, initial-scale=1">',
        '<title>Open Source Licenses</title>',
        '<style>body{font:15px Helvetica,Arial,sans-serif;margin:16px;line-height:1.5}'
        'h1{font-size:24px}h2{font-size:19px;margin-top:24px}'
        'pre{white-space:pre-wrap;word-wrap:break-word;font:12px monospace;line-height:1.4}'
        'a{color:#2362a2}</style></head><body><h1>Open Source Licenses</h1>',
    ]
    # The Markdown notices are authoritative. Display their text without requiring a Markdown package.
    for line in notices.read_text(encoding="utf-8").splitlines():
        if line.startswith("# "):
            continue
        if line.startswith("## "):
            parts.append("<h2>" + escape(line[3:]) + "</h2>")
        elif not line.strip():
            parts.append("<br>")
        else:
            text = re.sub(r"\[([^]]+)\]\(([^)]+)\)", r"\1 (\2)", line)
            parts.append("<div>" + escape(text.replace(chr(96), "")) + "</div>")

    for title, source, destination in licenses:
        shutil.copyfile(root / source, OUTPUT / destination)
        parts.append("<h2>" + escape(title) + "</h2><pre>" +
                     escape((OUTPUT / destination).read_text(encoding="utf-8", errors="replace")) + "</pre>")

    mpl = OUTPUT / "Mozilla-MPL-2.0.txt"
    if mpl.is_file():
        parts.append("<h2>Mozilla Public License 2.0</h2><pre>" +
                     escape(mpl.read_text(encoding="utf-8", errors="replace")) + "</pre>")
    ca = root / "Resources" / "cacert.pem"
    if ca.is_file():
        header = ca.read_text(encoding="utf-8", errors="replace").split("-----BEGIN CERTIFICATE-----", 1)[0]
        parts.append("<h2>Mozilla CA bundle notice</h2><pre>" + escape(header) + "</pre>")

    parts.append("</body></html>")
    (OUTPUT / "licenses.html").write_text("\n".join(parts), encoding="utf-8")


if __name__ == "__main__":
    generate(Path(__file__).resolve().parents[1])
