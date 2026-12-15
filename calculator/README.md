# Lumen Calculator

A modern native GNUstep AppKit scientific calculator for LumenStep, adapting GNUstep **EdenMath** (`edenmath.app 1.1.1a`) with a safe expression parser, history tape, memory registers, clipboard integration, global menus, and a LumenKit unified-header interface on native Wayland.

## Features

- **Scientific & Standard modes** (`Ctrl+2` / `Ctrl+1`): full EdenMath scientific suite (`sin`, `cos`, `tan`, `asin`, `acos`, `atan`, `sinh`, `cosh`, `tanh`, `ln`, `log`, `log2`, `eˣ`, `10ˣ`, `x²`, `x³`, `xʸ`, `√x`, `∛x`, `ʸ√x`, `n!`, `1/x`, `abs`, `mod`, `nPr`, `nCr`, `EE`, `π`, `e`, `Ans`, `Rand`) plus `2nd` function toggle and `DEG` / `RAD` / `GRAD` angle units.
- **Safe expression engine**: recursive-descent parser with proper precedence, parentheses, right-associative exponentiation, implicit multiplication (`2pi`, `3(4+5)`), live evaluation preview, bounded input length (1024 bytes) and recursion depth (64), and explicit error reporting for division/modulo by zero, domain errors, singularities, and overflow.
- **History & Memory**: collapsible history tape sidebar with click-to-recall result and double-click-to-edit expression, `Up`/`Down` keyboard history recall, `MC` / `MR` / `M+` / `M−` registers, persisted to `~/.config/lumenstep/calculator.plist`.
- **Keyboard & Wayland Clipboard**: type numbers, operators, parentheses, and function names directly; `Return`/`=` evaluates, `Backspace` edits, `Escape` clears, `Ctrl+C` copies the result, `Ctrl+Shift+C` copies the expression, and `Ctrl+V` pastes sanitized expressions.
- **LumenStep integration**: uses `../kit/LumenKit.h`, attaches `/opt/LumenHeader.bundle` when `LUMEN_DESKTOP` is set, exports its full `NSMenu` over DBusMenu via `/opt/LumenMenus.bundle`, and runs natively on `-GSBackend libgnustep-wayland`.

## Build, Run, and Test

```bash
# Build inside the Lumen container (outputs build/calculator/LumenCalculator.app)
bash calculator/build.sh

# Launch (prefers /opt/LumenCalculator.app/LumenCalculator, falls back to build/calculator/...)
bash calculator/start -GSBackend libgnustep-wayland

# Full isolated Podman build + unit tests + native Wayland integration & screenshots
bash calculator/test.sh
```

## Dependencies & Licensing

- Dependencies: see [`deps.txt`](deps.txt) (zero extra APT packages beyond `localhost/lumen-desktop`).
- Licensing: **GPL-2.0-or-later**. Adapts `EMResponder.h`/`.m` from Debian `edenmath.app` (`1.1.1a-9+b2`, GPL-2.0-or-later); see [`UPSTREAM-COPYRIGHT`](UPSTREAM-COPYRIGHT).

## Parent Desktop Integration Notes

When integrating into the shared desktop session (not edited by this directory):
1. Add `calculator` copy/build to `desktop/Containerfile` installing `/opt/LumenCalculator.app`.
2. Add `<windowRule identifier="LumenCalculator" title="Calculator"><action name="SetDecorations" decorations="border"/></windowRule>` to `desktop/config/rc.xml`.
3. Register `LumenCalculator` in `desktop/shell.py` launcher/dock and list EdenMath in `LICENSING.md`.
