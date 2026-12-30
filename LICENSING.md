# Licensing notes for contributors

The [project license](LICENSE) grants **GPL-2.0-or-later** for the original desktop shell, app integrations, gallery and supporting code. The reusable [theme](theme) and [LumenKit](kit) use **LGPL-2.1-or-later**. Each component has its own license. The native pasteboard integration follows the GNUstep pasteboard tool’s GPL-3.0-or-later terms.

The [Reader](reader/LICENSING.md) uses GPL-3.0-or-later and includes Grr’s entity table. The [Dictionary scanner](dictionary/NSScanner+Base64Encoding.m) retains GPL-2.0-only terms. See the upstream notices for [Dictionary](dictionary/UPSTREAM-COPYRIGHT), [Calculator](calculator/UPSTREAM-COPYRIGHT), [Music](music/UPSTREAM-COPYRIGHT) and [Camera](camera/UPSTREAM-COPYRIGHT).

The [ProjectCenter integration](projectcenter/README.md#license) builds ProjectCenter 0.7.0 privately from checksum-verified Debian source and loads `ProjectCenterLumen.bundle` (GPL-2.0-or-later). Upstream ProjectCenter is GPL-3.0-or-later, so the combined application uses GPL-3.0-or-later.

The [Interface Builder integration](gorm/README.md#license) builds Gorm 1.5.0 privately from verified source with a patch and LumenStep workspace UI (`lumenstep-interface-builder`). The combined program uses GPL-3.0-or-later. Its InterfaceBuilder library retains LGPL-2.1-or-later terms. Both developer packages include their upstream copyright notices.

The [Terminal](terminal/README.md) session engine and terminal view use LGPL-2.1-or-later. The application UI uses GPL-2.0-or-later and links Debian’s libvterm.

The compositor package includes [swaylock](https://github.com/swaywm/swaylock) 1.8.6 with a LumenStep indicator. Both use the MIT license. The package includes the upstream notice in `swaylock.copyright`.

[Watch](tv/hls/README.md) contains the HLS demuxer of GStreamer's gst-plugins-bad 1.28.2 with one fix, under LGPL-2.0-or-later. Its [notice](tv/UPSTREAM-COPYRIGHT) is installed with the package.

The base and OpenVINO inference packages build [llama.cpp v1.2.0](https://github.com/ggml-org/llama.cpp/tree/v1.2.0) under its MIT license. The optional amd64 OpenVINO package also contains the runtime and Intel NPU plug-in from the [Apache-2.0 OpenVINO 2026.5.1 wheel](https://pypi.org/project/openvino/2026.5.1/). Its license and third-party notices are installed under `/usr/share/doc/lumenstep-inference-openvino/openvino/`. The package uses Debian's TBB and OpenCL loader. Intel's drivers, firmware and compiler are separate.

The [local Snapdragon package builder](desktop/package-snapdragon) accepts only the upstream [b13368 Linux arm64 archive](https://github.com/ggml-org/llama.cpp/releases/tag/b13368), built from the same commit as llama.cpp v1.2.0. It retains the upstream MIT license. We have not established redistribution terms for all SDK-derived HTP objects. Review the [Qualcomm Hexagon SDK terms](https://www.qualcomm.com/developer/software/hexagon-npu-sdk) before use. LumenStep does not mirror the archive, publish this package or supply board firmware, FastRPC or the Adreno driver. See the [firmware provenance and licenses](https://github.com/linux-msm/hexagon-dsp-binaries/blob/trunk/WHENCE).

The optional amd64 Ryzen AI package includes the [FastFlowLM 1.0.17 portable runtime](https://github.com/ROCm/FastFlowLM/releases/tag/v1.0.17), its Qwen 3 NPU kernels and private XRT libraries. The FastFlowLM MIT license and bundled third-party notices are installed in `/usr/share/doc/lumenstep-inference-ryzen/THIRD_PARTY_NOTICES.txt`. The [Qwen 3 companion files](desktop/local_ryzen.py) are separate Apache-2.0 downloads from FastFlowLM on Hugging Face.

The shell package includes a privately built Vulkan-enabled `whisper-cli` binary from [whisper.cpp](https://github.com/ggml-org/whisper.cpp) 1.9.6 under the MIT license, with its upstream notice installed in `/usr/share/doc/lumenstep-shell/whisper.cpp.copyright`.

The [screenshot shutter](desktop/shutter.wav) is adapted from horsthorstensen’s recording in the freedesktop sound theme under CC BY-SA 3.0. See the [attribution and edits](desktop/shutter.copyright). The [speaker channel voiceover prompts](desktop/speaker-voices.oga) are synthesized with the open-weights Kokoro-82M v1.0 model under Apache-2.0. See the [attribution notice](desktop/speaker-voices.copyright).

The [table of each country's formats](desktop/formats.tsv) is written by [formats.py](desktop/formats.py). It holds only names of locales of the GNU C Library, chosen by comparing those locales with the Unicode CLDR data that Debian's ICU carries. Neither source is copied into it. The table and the script are GPL-2.0-or-later. The same script writes the [table of how each locale writes](desktop/formats-locales.tsv) and the kit's copy of it, [LumenFormatsTable.h](kit/LumenFormatsTable.h). They hold a few facts about each locale name: the order and separator of a date in figures, 12 or 24 hours, the first day of the week and the marks of a number as Unicode CLDR has them, read through Debian's ICU, and the paper and units the GNU C Library's locale records. No file of either is copied. The table is GPL-2.0-or-later. The header is LGPL-2.1-or-later like the rest of LumenKit, as the header generated from the design tokens is.

The [table of towns and their time zones](desktop/places.tsv) is written by [places.py](desktop/places.py) from the `Locations.xml` of Debian's [libgweather](https://sources.debian.org/src/libgweather4/) (GPL-2.0-or-later, the GNOME Project) and from tzdata's zone table, which is in the public domain. The table is GPL-2.0-or-later and says so in its first lines. [LumenPlaces](kit/LumenPlaces.h) reads it as data and stays LGPL-2.1-or-later.

## What we build

The repository contains a shell, theme, first-party AppKit applications, build scripts, patches and sample data. We use Debian's packaged GNUstep core libraries (`gnustep-base`, `gnustep-gui`), build our own native applications (`LumenFiles`, `LumenCalendar`, `LumenContacts`, `LumenMail`, `LumenEditor`, `LumenTerminal`, `LumenStore`, and utilities) directly from Objective-C sources, build private copies of ProjectCenter 0.7.0 and Interface Builder (Gorm 1.5.0), and compile an owned GNUstep Wayland backend (`wayland/src/`) and pasteboard server for the native session.

The table lists the principal licenses recorded in the installed Debian packages. Individual files, tools, images and fonts can have different terms. Check the complete copyright files for the versions actually distributed.

| Component | Principal terms | Integration |
| --- | --- | --- |
| [GNUstep GUI](https://sources.debian.org/src/gnustep-gui/0.32.0-3/debian/copyright/) and [Back](https://sources.debian.org/src/gnustep-back/0.32.0-3/debian/copyright/) | LGPL-2.1-or-later for the libraries | AppKit, theme, [owned Wayland backend sources](wayland/src) |
| [GNUstep gpbs](https://sources.debian.org/src/gnustep-back/0.32.0-3/Tools/gpbs.m/) and [Wayland pasteboard owner](wayland/WaylandPasteboard.m) | [GPL-3.0-or-later](LICENSES/GPL-3.0-or-later.txt) | Separate native pasteboard process |
| [wlroots data-control XML](wayland/wlr-data-control-unstable-v1.xml) | Permissive license included in the XML | Client bindings generated at build time |
| [ProjectCenter 0.7.0](https://sources.debian.org/src/projectcenter.app/0.7.0-3/debian/copyright/) and [Gorm 1.5.0](https://sources.debian.org/src/gorm.app/1.5.0-1/debian/copyright/) | GPL-3.0-or-later (with LGPL-2.1-or-later libraries) | Privately built developer tools (`lumenstep-projectcenter`, `lumenstep-interface-builder`) |
| [KDE AppMenu protocol](desktop/protocols/appmenu.xml) | MIT, David Edmundson | Server bindings generated at build time |
| [labwc](https://sources.debian.org/src/labwc/0.8.3-1/debian/copyright/) | GPL-2.0-only for the main compositor | Separate process, controlled over Wayland |
| [wlroots 0.18.2](LICENSES/wlroots.txt) | MIT for the upstream source | The desktop image builds a private library with the [scene](desktop/rounded.patch) and [seat](desktop/appmenu.patch) patches and keeps the upstream notice in `/opt/lumen/wlroots-LICENSE` |
| [whisper.cpp 1.9.6](https://github.com/ggml-org/whisper.cpp) | MIT for the upstream source | Privately built Vulkan-enabled `/usr/lib/lumenstep/opt/lumen/whisper-cli` in `lumenstep-shell` with the upstream notice in `/usr/share/doc/lumenstep-shell/whisper.cpp.copyright` |
| [PikoPixel](https://twilightedge.com/mac/pikopixel/) | GNU AGPL v3 with upstream's version clause | Separate app, downloaded and built locally |
| [Vienna](https://github.com/ViennaRSS/vienna-rss/blob/ea0a4af91db2421c17bc9c189b0ea0a4a96e2390/LICENCE.md) | Apache-2.0 | Separate parser experiment |

## How the split works

Original source files carry SPDX identifiers. The additions to the GNUstep backend patch use LGPL-2.1-or-later. For the other patches, the project GPL grant covers original LumenStep additions only. Existing context and removed lines retain their upstream terms. Preserve upstream notices when preparing a distribution.

The shell runs in a separate process from labwc. The app plug-ins, in contrast, call into their hosts and share internal objects. The GPL choice for these plug-ins follows the conservative combined-work interpretation in the [GNU GPL FAQ](https://www.gnu.org/licenses/gpl-faq.html#GPLPlugins). The LGPL lets independent applications reuse the theme and kit subject to its conditions. See [LGPL 2.1 sections 2, 5 and 6](LICENSES/LGPL-2.1-or-later.txt).

Before distributing binaries, containers or installation images, inventory the exact versions and assets, preserve notices and license texts, and arrange corresponding source and relinking materials where required. Review the upstream exceptions separately. Get legal review for a release.

## Desktop and Terminal fonts

The theme package includes static instances of [Google Sans Flex](https://github.com/google/fonts/tree/main/ofl/googlesansflex) and [Geist Mono](https://github.com/google/fonts/tree/main/ofl/geistmono) under the SIL Open Font License 1.1. Their notices are installed as `/usr/share/doc/lumenstep-theme/{googlesansflex,geistmono}-OFL.txt`.

The desktop build fetches [GeistMono Nerd Font Mono](https://github.com/ryanoasis/nerd-fonts/releases/tag/v3.5.1) and verifies pinned SHA-256 hashes in `terminal/install-font`. The Terminal package carries the Geist Mono SIL Open Font License and the upstream Nerd Fonts component notices in `/usr/share/doc/lumenstep-terminal/{OFL.txt,NerdFonts-LICENSE}`.
