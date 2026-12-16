## LumenStep 0.6.5

- **Full Light and Dark mode UX polish.** Resolves dark-mode contrast, surface, scrollbar and dialog defects across the entire desktop: unified inset magnifying glass in rounded search fields, high-contrast dark `accentText` and `NSOpenPanel` column headers, live `NSAlert` theme sync, dark-themed Controls Gallery and fixed Light-mode **All Apps** submenu visibility.
- **Rounded window menus and dark floating rims.** Window (`•••`) menus now render with rounded corners, a crisp 1px border and rounded selection highlights in both themes, and dark floating windows and dialogs carry a subtle 1px light rim so stacked windows stay visually distinct.
- **Running apps and Chrome PWAs in the dock.** All open applications and installed Chrome/Chromium web apps now appear in the dock with proper grouping and window focus cycling.
- **Files path bar, context menus and Dark Quick Look RTF.** Files adds an editable path bar, **Copy Path**, file operations and right-click context menus, readable Inspector permissions and Quick Look rendering that keeps rich text (`.rtf`) crisp on white paper with pinned dark default ink while plain text follows Light and Dark modes.
- **Modernized Calendar and Mail dialogs.** Calendar replaces legacy time sliders in **Edit appointment** with 12-hour **Starts** and **Duration** controls, lifts Dark Mode event readability and fixes live Light/Dark switching after closing appointment dialogs. Mail replaces the legacy Compose toolbar with clean Lumen controls and updates the draft-close prompt (**Save this draft?**) with a vector Mail icon and **Save Draft** as the default action.
- **Editor, Dictionary, Store and app-wide refinements.** Editor fixes ligature line-number alignment and adds distinct gold active vs. amber passive inline Find highlights; Dictionary cleans stripped GCIDE Greek etymologies, rewraps definitions tightly, upgrades to an inset search field and themes dark sidebar badges; Store fixes dark scroll seams, clipped hero art and adds **Open** for installed apps; Reader defaults to **Auto** theme following the desktop; and Preview, Music, Fonts, Activity Monitor, Terminal, Chess, Calculator, Camera, Gorm and ProjectCenter receive matching Dark and Light contrast fixes.

## Upgrade

With the signed LumenStep repository configured, run

```bash
sudo apt update && sudo apt full-upgrade
```

Save your work and sign out and back in (or reboot) to load the updated compositor, shell, theme and applications. For a fresh Debian 13 amd64 installation, see [lumenstep.org](https://lumenstep.org/).
