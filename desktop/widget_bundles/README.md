# Bundled Desktop Widgets

Each folder under `desktop/widget_bundles/<slug>/` registers automatically via [widget_registry.py](../widget_registry.py) without editing `desktop/widgets.py`, `desktop/LumenWidgets.m`, `desktop/Containerfile`, or `login/package`.

Mirror [clock-world/](clock-world/) as the gold-standard reference widget.

## Required & optional files

| File | Required | Purpose |
| --- | --- | --- |
| `widget.json` | Yes | Declarative manifest (`widget: 1`, `id`, `name`, `description`, `category`, `keywords`, `order`, `sizes`, `preferred_size`, `visibility`, `allowed_visibilities`, `refresh`, `source`, `grants`, `settings`, `sample`, `empty`, `view`) |
| `plugin.py` | Optional | Trusted bundled-only Python module defining `SOURCE_TYPES`, `ACTION_PREFIXES`, `PRIVATE_SOURCE`, `REFRESH_POLICY`, `refresh_policy(settings, state)`, `resolve(broker, settings, state)`, `on_action(...)`, `READS`, `WAKES` |
| `source.py` | Optional | Sandboxed Bubblewrap `bwrap --unshare-all` script (`def load(ctx)`) for non-trusted or user-local bundles |
| `test_widget.py` | Recommended | Unit test suite executed automatically by `desktop/check-widget-bundle` |

## Categories

Use one of the canonical category IDs:

- `time_weather` — **Time & Weather**
- `productivity` — **Productivity**
- `system_media` — **System & Media**
- `utilities_ai` — **Utilities & AI**

## Size classes & grid spans

- `small`: `168 × 168` (`1×1`)
- `medium`: `360 × 168` (`2×1`)
- `large`: `360 × 360` (`2×2`)
- `wide`: `552 × 168` (`3×1`)

## Interactive primitives

- `button`: `32 × 32` minimum target, styles `primary`, `tonal`, `outlined`, `subtle`
- `toggle` / `switch`: `38 × 22` HIG v1.11 switch (`style: "switch"`) or compact pill (`style: "pill"`)
- `textInput`: recessed `radius.field` input with on-demand Wayland keyboard focus and optional inline submit button
- `carousel`: multi-page container (`1..8` pages) with automatic `tabs` → `arrows` step-down when narrow

## Refresh policies & visibility

- `refresh.mode`: `"event"`, `"minute"`, `"second"`, `"adaptive"` (`base`/`active`), or `"polled"` (`interval_seconds`, optional `coalesce_seconds`).
- `visibility`: `"desktop"`, `"lock_screen"`, or `"both"`. Private local sources (`PRIVATE_SOURCE = True`) and `secret` settings are strictly forbidden from `"lock_screen"` / `"both"`.

## Verification command

```bash
bash desktop/check-widget-bundle <slug>
bash desktop/check-widget-bundle --all
```

Outputs a 16-cell Cairo contact sheet to `build/widgets/bundles/<slug>-contact-sheet.png` and verifies `< 100 ms` layout solve, zero overlap/clipping, WCAG contrast, all carousel pages, and `test_widget.py`.
