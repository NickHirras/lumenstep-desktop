# Sharing a Folio

In **System Settings → Appearance**, select a Folio and choose **Share…**.
The exported `.lumenfolio` contains both appearances. Pictures travel with
the file, including the areas outside the desktop crop. Only share pictures
you want the recipient to have. Saving a copy encodes each personal picture
as RGB PNG without the original camera metadata. Once saved, it works even
if you move the original photo.

Open the file in Settings to review both appearances. **Install** adds it to
the collection. **Apply** changes the desktop. If the file changes between
review and installation, open the new version before trying again. File
names and display names are independent of identity. Two people can give
different designs the same name without replacing one another's work.

## Writing version 1

Use a ZIP archive without an archive comment, encryption or ZIP64. Store
each member once, uncompressed or with Deflate. Write a UTF-8
`manifest.json` at the root and no other members except the PNGs named
below. No directory entries, links, font binaries, scripts or shaders.
The manifest is at most 16 KiB. Here's a complete example with no pictures
to include.

```json
{
  "version": 1,
  "name": "Alpine",
  "author": "Alex",
  "description": "Cool blue mornings and clear skies at night.",
  "light": {
    "wallpaper": "Fjord",
    "accent": "#006963",
    "surface": "#F3FAF9",
    "ink": "#133744",
    "font": "Inter",
    "heading": "Noto Serif",
    "mono": "GeistMono Nerd Font Mono",
    "tinted": true,
    "x": 0.5,
    "y": 0.48
  },
  "dark": {
    "wallpaper": "Aurora",
    "accent": "#6CE5BD",
    "surface": "#102933",
    "ink": "#E1FFF8",
    "font": "Inter",
    "heading": "Noto Serif",
    "mono": "GeistMono Nerd Font Mono",
    "tinted": true,
    "x": 0.5,
    "y": 0.4
  }
}
```

* Use a name up to 80 characters. Optional author and description are
  single lines up to 100 and 400 characters respectively.
* Each wallpaper is a built-in name (**Dusk**, **Dawn**, **Aurora**,
  **Dunes**, **Fjord**, **Canopy**, **Prism**, **Obsidian**) or the literal
  archive path `artwork/light.png` in light and `artwork/dark.png` in dark.
  Use still RGB PNGs up to 32 MiB each, 32 million pixels and 16,384 pixels
  on either edge. Include both paths if both appearances use a personal
  picture. No local file paths or URLs are resolved on import.
* Use six-digit sRGB colors starting with `#`. The palette supplies seeds
  for desktop colors. Pair darker text with a lighter surface in light mode
  and lighter text with a darker surface in dark mode. The minimum contrast
  ratio for this pair is 4.5:1. Include every field in each appearance.
* Use font family names up to 96 characters. Use letters, numbers, spaces,
  underscores, periods, plus signs, parentheses or hyphens. Match installed
  fonts on both computers to reproduce the same typography. Missing fonts
  can change how the result looks. The pack cannot install fonts.
* Set `tinted` to a JSON boolean. The normalized focal point for a reveal
  runs from 0 to 1, with `x` measured from the left and `y` from the top.
  Motion preferences, text size and the switching schedule belong to the
  recipient and stay outside the document.
