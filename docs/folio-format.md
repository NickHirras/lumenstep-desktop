# Sharing a Folio

In **System Settings → Appearance**, choose **Share…** from the **…** menu under a Folio cover.
The exported `.lumenfolio` contains both appearances. Pictures travel with
the file, including the areas outside the desktop crop. Only share pictures
you want the recipient to have. Saving a copy encodes each personal picture
as RGB PNG without the original camera metadata. Once saved, it works even
if you move the original photo.

Open the file in Settings to review both appearances. **Install** adds it to
the collection. Click the cover to change the desktop. If the file changes between
review and installation, open the new version before trying again. File
names and display names are independent of identity. Two people can give
different designs the same name without replacing one another's work.

## Application colors

Every version 1 Folio supplies both Terminal and browser colors through its existing light and dark variants. LumenStep derives the 16 ANSI entries, cursor, selection and browser controls when applying the design. The designer does not need to add application sections. Terminal’s appearance choice and browser opt-ins stay on the receiving computer. Sharing a design cannot install an extension or change browser preferences.

## Editing in Folio Studio

Duplicate a built-in design to make it your own. Give the copy a name and
edit each appearance separately. The focal point and zoom determine which
part of the picture fills each display. The desktop keeps the focal point
as close to the center as it can without leaving an empty margin.

Local copies retain the included fonts still used by either appearance
and their notices. Sharing the copy starts with font names only. Moving
an installed Folio to Trash leaves the original photo and any exported
files alone.

## Writing version 1

Use a ZIP archive without an archive comment, encryption or ZIP64. Store
each member once, uncompressed or with Deflate. Write a UTF-8
`manifest.json` at the root and no other members except the PNGs named
below and the optional font members described at the end. No directory entries, links, scripts or shaders.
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
    "y": 0.48,
    "zoom": 1.25,
    "warmth": -0.2,
    "translucency": 0.6,
    "treatment": "tinted"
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
  ratio for this pair is 4.5:1. Include every required field in both appearances.
* Use font family names up to 96 characters. Use letters, numbers, spaces,
  underscores, periods, plus signs, parentheses or hyphens. Match installed
  fonts on both computers to reproduce the same typography. Missing fonts
  can change how the result looks. A pack never installs fonts system-wide.
* Set `tinted` to a JSON boolean. The focal point runs from 0 to 1,
  with `x` measured from the left and `y` from the top.

Studio adds four optional fields to each appearance. Older readers ignore
these fields. Motion preferences, text size and the switching schedule
belong to the recipient and stay outside the document.

* `zoom` ranges from 1 (fill the display, the default) to 3.
* `warmth` ranges from −1 (cool) to 1 (warm), with 0 as the neutral default.
* `translucency` ranges from 0 (opaque) to 1 (most translucent), defaulting to 0.5.
* `treatment` is `plain`, `frosted` or `tinted`. Plain keeps surfaces opaque.
  Without this field, `tinted: true` means tinted and `tinted: false` means
  plain. Set the boolean to false for frosted surfaces.

## Including fonts

**Share…** starts with font names only, even when you received the design
with fonts. To include files, check that the licenses let you give the files
to other people in a theme. If you are unsure, keep **Share Names Only…**.
When you confirm permission, select the individual font files, then one
UTF-8 text file containing all required copyright and license notices.
Include the weights you use. A font's technical settings cannot establish
your legal rights. Folio checks the files and requires nonempty notices.
It cannot verify the notices or a private agreement.

A version 1 manifest can additionally contain a nonempty `fonts` array.
Each entry has four strings. `family` matches an interface, heading or
monospace family in either appearance. `face` is the unique PostScript
name. `type` is `ttf` or `otf`. `digest` is the lowercase SHA-256 hex
digest of the complete unchanged file. Entry zero names `fonts/0.ttf` or
`fonts/0.otf`, and so on. Include `licenses/fonts.txt` (128 KiB maximum).
Older readers reject packs with these extra members. Use a names-only
export for them.

Include up to eight standalone faces, at most 12 MiB each and 32 MiB
combined. OpenType Sanitizer and Fontconfig check the files and family
names. Terminal faces must be fixed width. Folio conservatively requires
installable embedding in the OpenType OS/2 table (fsType 0 or 0x100 for
a complete font with no subsetting). This is a product safeguard.

Review and installation leave font discovery alone. Applying a Folio
adds its private directory to the session Fontconfig configuration.
Switching away or resetting Appearance removes that directory. The
original pack stays in the collection. Apps that cache fonts may need
reopening. An explicit FONTCONFIG_FILE override is preserved and prevents
activation of a pack with fonts. Use a names-only copy in that case.
