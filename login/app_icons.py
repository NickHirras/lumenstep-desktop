# SPDX-License-Identifier: GPL-2.0-or-later
"""Launcher art. Generated paths use a 32-unit square with a six-unit inset."""
from pathlib import Path
import shutil

ART = {
    'files': ('54caff', '006bd9', 'M6 23V9h8l2 3h10v11z M6 15h20'),
    'calendar': ('ff8072', 'c62e50', 'M7 10h18v15H7z M7 14h18 M11 7v4 M21 7v4 M12 18h1m5 0h1m-7 3h1'),
    'contacts': ('ffb85e', 'db542a', 'M19 12a4 4 0 1 1-8 0 4 4 0 1 1 8 0 M8 24q0-7 7-7t7 7 M25 10h2m-2 5h2m-2 5h2'),
    'mail': ('52c7ff', '1254db', 'M6 10h20v13H6z M6 10l10 8 10-8'),
    'store': ('42cdef', '3241d7', 'M8 12h16l1 13H7z M12 12v-2a4 4 0 0 1 8 0v2 M16 15v6m-3-3 3 3 3-3'),

    'controls': ('ac86ff', '5242bd', 'M6 10h6m4 0h10M6 16h13m4 0h3M6 22h4m4 0h12 M14 8v4m7 2v4m-9 2v4'),
    'preview': ('48cfcd', '2261bb', 'M6 8h20v16H6z M6 21l6-6 5 5 4-4 5 5 M20 12h1'),
    'reader': ('ffba46', 'ed5127', 'M8 24h1 M8 17a7 7 0 0 1 7 7 M8 10a14 14 0 0 1 14 14'),
    'recorder': ('ff6b6b', 'c92a2a', 'M13 10a3 3 0 0 1 6 0v5a3 3 0 0 1-6 0z M10 15a6 6 0 0 0 12 0 M16 21v4 M12.5 25h7 M7 13v4 M25 13v4'),
    'music': ('ff789c', 'c42d6f', 'M13 22V10l11-3v12 M13 22a3 2 0 1 1-6 0 3 2 0 1 1 6 0 M24 19a3 2 0 1 1-6 0 3 2 0 1 1 6 0'),
    'tv': ('38bdf8', '4338ca', 'M6 9h20v13H6z M12 6l4 3 4-3 M11 25h10 M14 13l5 2.5-5 2.5z'),
    'camera': ('8598b3', '283044', 'M6 12h5l2-3h6l2 3h5v11H6z M20 17a4 4 0 1 1-8 0 4 4 0 1 1 8 0'),
    'fonts': ('9586ed', '4737a7', 'M7 24l8-17 8 17M10 18h10M6 24h5m8 0h6'),
    'activity': ('44c69f', '12656d', 'M5 17h5l3-9 5 16 3-10 2 3h4'),
    'calculator': ('ffac55', 'df6121', 'M8 7h16v18H8zM8 13h16 M12 17h1m6 0h1m-8 4h1m6 0h1'),
    'installer': ('6d8dff', '3147c9', 'M16 6v12 M11 13l5 5 5-5 M7 20v5h18v-5'),
    'virtual-machines': ('57bcff', '4835bc', 'M6 7h20v14H6z M12 25h8 M16 21v4 M11 11h10v6H11z'),
    'restore': ('58c98f', '1d7a5c', 'M9 12a9 9 0 1 1-2 6 M9 6v6h6 M16 11v6l4 2'),
    'welcome': ('ffbe5c', 'ee6a3c', 'M6 16l10-9 10 9 M9 14v11h14V14 M14 25v-6h4v6'),
    'dictionary': ('57bade', '175694', 'M16 11q-5-4-10-2v14q5-2 10 2 5-4 10-2V9q-5-2-10 2v14'),
    'chess': ('a68c75', '4b3741', 'M9 7v6l3 3-1 6h10l-1-6 3-3V7h-4v4h-6V7zM8 25h16'),
    'editor': ('31c8c1', '2452b7', 'M7 8h18M7 13h11M7 18h7M7 23h5 M19 15h6m-3 0v10m-3 0h6'),
    'assistant': ('8b7bff', '4c35de', 'M15 6 Q15 15 24 15 Q15 15 15 24 Q15 15 6 15 Q15 15 15 6 Z M24 6v4m-2-2h4'),
    'widgets': ('5a8bff', '2b4acb', 'M6 6h9v9H6z M17 6h9v9h-9z M6 17h9v9H6z M21.5 17v9M17 21.5h9'),
    'app-builder': ('679aff', '4c35de', 'M6 8h20v16H6z M6 13h20 M12 19l3-3 3 3 M15 16v6 M21 16h2'),
    'terminal': ('536985', '131c32', 'M8 10l6 6-6 6m8 0h8'),
    'projectcenter': ('679aff', '4542bc', 'M11 11l-5 5 5 5m10-10 5 5-5 5M18 8l-4 16'),
    'interface-builder': ('e882c7', '693db1', 'M6 8h20v16H6zM6 13h20M13 13v11M17 17h5m-5 3h3'),
    'gorm': ('e882c7', '693db1', 'M6 8h20v16H6zM6 13h20M13 13v11M17 17h5m-5 3h3'),
}


def svg(package):
    start, end, path = ART[package]
    return f'''<svg xmlns="http://www.w3.org/2000/svg" width="128" height="128" viewBox="0 0 32 32">
<linearGradient id="g" x2="0" y2="1"><stop stop-color="#{start}"/><stop offset="1" stop-color="#{end}"/></linearGradient>
<rect x="1" y="1" width="30" height="30" rx="7" fill="url(#g)"/>
<path d="{path}" stroke="white" stroke-width="1.8" stroke-linecap="round" stroke-linejoin="round" fill="none"/>
</svg>'''


def install_icons(package, dest):
    """Use hand-drawn hicolor sizes when supplied, including the scalable master."""
    target = dest / 'usr/share/icons/hicolor'
    artwork = Path(__file__).parent / 'icons' / package
    if artwork.is_dir():
        shutil.copytree(artwork, target, dirs_exist_ok=True)
        return
    image = target / 'scalable/apps' / f'org.lumenstep.{package}.svg'
    image.parent.mkdir(parents=True, exist_ok=True)
    image.write_text(svg(package))
