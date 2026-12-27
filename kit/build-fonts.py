# SPDX-License-Identifier: LGPL-2.1-or-later
"""Build static desktop faces for GNUstep and fontconfig from pinned OFL fonts."""
from hashlib import sha256
from pathlib import Path
from subprocess import run

from fontTools.ttLib import TTFont
from fontTools.varLib.instancer import instantiateVariableFont

BASE = "https://raw.githubusercontent.com/google/fonts/d50d12f162efc7bde4ce60f64b03949c56c9f317/ofl/"
FONTS = Path("/out/fonts/truetype/lumenstep")
DOC = Path("/out/doc/lumenstep-theme")


def fetch(path, digest):
    data = run(["curl", "-fsSL", "--retry", "3", BASE + path], capture_output=True, check=True).stdout
    if sha256(data).hexdigest() != digest:
        raise ValueError("Unexpected digest for " + path)
    return data


def face(source, family, weight, style, **axes):
    font = TTFont(source)
    instantiateVariableFont(font, dict(wght=weight, **axes), inplace=True)
    # The PostScript name is AppKit's lookup key. Keep each optical family
    # together in fontconfig while giving every static weight a distinct name.
    ps = family.replace(" ", "") + "-" + style
    names = font["name"]
    for key in (1, 2, 3, 4, 6, 16, 17, 25):
        names.removeNames(nameID=key)
    for key, value in {1: family, 2: style, 3: ps, 4: family + " " + style, 6: ps}.items():
        names.setName(value, key, 3, 1, 1033)
    font.save(FONTS / (ps + ".ttf"))


FONTS.mkdir(parents=True, exist_ok=True)
DOC.mkdir(parents=True, exist_ok=True)
for slug, digest in (
    ("googlesansflex", "fc13d69f63e36d284b6e383d4d1463d8ad404f0aa065e57cf961252d51063137"),
    ("geistmono", "1781d2806a07d91c4edf4740b88449fab7d0eadad53f7c351b94cd4d4eb8c00f"),
):
    (DOC / (slug + "-OFL.txt")).write_bytes(fetch(slug + "/OFL.txt", digest))

Path("flex.ttf").write_bytes(fetch("googlesansflex/GoogleSansFlex%5BROND,opsz,slnt,wdth,wght%5D.ttf",
    "a9ac770798857d5e8ac593ced42b22e40a7c08cec98319f92b0eccc2783a77ba"))
for family, size, rounding in (("Google Sans Flex", 14, 30), ("Google Sans Flex Display", 26, 60)):
    for weight, style in ((400, "Regular"), (500, "Medium"), (600, "SemiBold"), (700, "Bold")):
        face("flex.ttf", family, weight, style, opsz=size, ROND=rounding, wdth=100, slnt=0)
for weight, style in ((400, "Italic"), (600, "SemiBoldItalic")):
    face("flex.ttf", "Google Sans Flex", weight, style, opsz=14, ROND=30, wdth=100, slnt=-10)
for suffix, digest in (
    ("", "d00e590b8eb3a59acc329b2d044fd143ae935090b7da33199ebee27cc7de8196"),
    ("-Italic", "70c15be47d55f637197f7e38570dbca16b35777ea647dc3598f61bf3961d2b0d"),
):
    Path("mono.ttf").write_bytes(fetch("geistmono/GeistMono" + suffix + "%5Bwght%5D.ttf", digest))
    face("mono.ttf", "Geist Mono", 400, "Italic" if suffix else "Regular")
    face("mono.ttf", "Geist Mono", 700, "BoldItalic" if suffix else "Bold")
