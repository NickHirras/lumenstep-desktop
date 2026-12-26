# SPDX-License-Identifier: GPL-2.0-or-later
"""Pinned installer images and a verified, streaming HTTPS download."""

import errno
import hashlib
from http.client import HTTPException
import os
from pathlib import Path
from urllib.error import HTTPError, URLError
from urllib.parse import urlsplit
from urllib.request import HTTPRedirectHandler, Request, build_opener


# Update the release name, versioned ISO URL, byte count and checksum together.
# Compare the size against the upstream HTTPS response and take the digest from
# the publisher's release checksum file. A download never fetches its own digest.
_DEBIAN_RELEASE = "https://cdimage.debian.org/cdimage/release/"
_CATALOG = (
    dict(id="lumenstep-amd64", os="lumenstep", name="LumenStep 0.11.0-1",
         description="Try the LumenStep desktop in a window or install it.",
         arch="amd64", size=1_735_337_984,
         url="https://github.com/NickHirras/lumenstep-desktop/releases/download/"
             "v0.11.0-1/lumenstep-0.11.0-1-amd64.iso",
         sha256="6f0b6226e0f5e386b562cc54fe331b7b886726808cbb1e9876b6e4e39e001f8d",
         memory=4096, cpus=2, disk=64),
    dict(id="ubuntu-desktop-amd64", os="ubuntu", name="Ubuntu 26.04.1 LTS",
         description="Try or install the GNOME desktop with everyday apps.",
         arch="amd64", size=6_482_409_472,
         url="https://releases.ubuntu.com/26.04/ubuntu-26.04.1-desktop-amd64.iso",
         sha256="601e30fbf5d97759367c632e2c33630665039b7e2158fd068403da3ccf1bda1f",
         memory=6144, cpus=2, disk=32),
    dict(id="ubuntu-desktop-arm64", os="ubuntu", name="Ubuntu 26.04.1 LTS",
         description="Try or install the GNOME desktop with everyday apps.",
         arch="arm64", size=4_154_798_080,
         url="https://cdimage.ubuntu.com/ubuntu/releases/26.04.1/release/ubuntu-26.04.1-desktop-arm64.iso",
         sha256="c54d196489d3c867975fb3bbb72ca52ec2e137456e305481f81096304e4d2517",
         memory=6144, cpus=2, disk=32),
    dict(id="debian-netinst-amd64", os="debian", name="Debian 13.8",
         description="Small installer. Needs internet to install a desktop.",
         arch="amd64", size=794_820_608,
         url=_DEBIAN_RELEASE + "13.8.0/amd64/iso-cd/debian-13.8.0-amd64-netinst.iso",
         sha512="825d85a068532854f81c2d99a1890d8dfa969beeafd2ace976d86fb22ca5a3b0e4"
                "012f8b681682e668db3b883bd5f4e3dcdbdb2685f945a27aef0230558eaadb",
         memory=2048, cpus=2, disk=20),
    dict(id="debian-netinst-arm64", os="debian", name="Debian 13.8",
         description="Small installer. Needs internet to install a desktop.",
         arch="arm64", size=737_456_128,
         url=_DEBIAN_RELEASE + "13.8.0/arm64/iso-cd/debian-13.8.0-arm64-netinst.iso",
         sha512="ae2dde2547b19238bab6f44e348c6e19880d9b4919a51839c488e63951170d3f50"
                "aaa6301e3e2c175664a9847c01d1a0f6374599449e6cbd712c755934b2766b",
         memory=2048, cpus=2, disk=20),
    dict(id="alpine-virt-amd64", os="alpine", name="Alpine Linux 3.25.1",
         description="Lightweight command line. Needs internet for setup.",
         arch="amd64", size=71_303_168,
         url="https://dl-cdn.alpinelinux.org/alpine/v3.25/releases/x86_64/alpine-virt-3.25.1-x86_64.iso",
         sha256="898a1dbca84095f8d154feb34c190d2e7d0c158057bf4013b41b666212d57352",
         memory=512, cpus=1, disk=4),
    dict(id="alpine-virt-arm64", os="alpine", name="Alpine Linux 3.25.1",
         description="Lightweight command line. Needs internet for setup.",
         arch="arm64", size=106_985_472,
         url="https://dl-cdn.alpinelinux.org/alpine/v3.25/releases/aarch64/alpine-virt-3.25.1-aarch64.iso",
         sha256="cf1d3e11b10a910f56c09f5c72209f895ad568cc1bf05518958c3d1675bd4ebd",
         memory=512, cpus=1, disk=4),
)

_TIMEOUT = 20  # Seconds for each connection or stalled socket read.
_CHUNK = 1 << 20


def catalog(arch: str | None = None) -> list[dict]:
    """Return independent entries for one architecture, or all when arch is None."""
    if arch is None:
        return [entry.copy() for entry in _CATALOG]
    return [entry.copy() for entry in _CATALOG if entry["arch"] == arch]


def _require_https(url):
    address = urlsplit(url)
    if address.scheme != "https" or not address.hostname or address.username is not None:
        raise ValueError("The installer source must use a secure HTTPS address.")


class _HTTPSRedirect(HTTPRedirectHandler):
    def redirect_request(self, req, fp, code, msg, headers, newurl):
        try:
            _require_https(newurl)
        except ValueError:
            fp.close()
            raise
        return super().redirect_request(req, fp, code, msg, headers, newurl)


def _open_image(url):
    _require_https(url)
    opener = build_opener(_HTTPSRedirect())
    choices = [url]
    if url.startswith(_DEBIAN_RELEASE):
        # Debian moves these exact bytes to its archive at the next point release.
        choices.append(url.replace("/cdimage/release/", "/cdimage/archive/", 1))

    for source in choices:
        try:
            request = Request(source, headers={"Accept-Encoding": "identity"})
            return opener.open(request, timeout=_TIMEOUT)
        except HTTPError as exc:
            exc.close()
            if exc.code == 404 and source != choices[-1]:
                continue
            if exc.code == 404:
                raise ValueError("This installer is no longer at its published address.") from exc
            raise ValueError(f"The installer server returned HTTP {exc.code}. Try again later.") from exc
        except URLError as exc:
            if isinstance(exc.reason, TimeoutError):
                raise ValueError("The installer server took too long to respond. Try again.") from exc
            raise ValueError("Cannot connect to the installer server. Check your connection.") from exc
        except TimeoutError as exc:
            raise ValueError("The installer server took too long to respond. Try again.") from exc
        except (HTTPException, OSError) as exc:
            raise ValueError("Cannot connect to the installer server. Check your connection.") from exc


def _stream_image(response, out, size, digest, progress):
    if response.status != 200 or response.headers.get("Content-Encoding", "identity").lower() != "identity":
        raise ValueError("The server did not return a complete installer image.")
    lengths = response.headers.get_all("Content-Length", [])
    if lengths and lengths != [str(size)]:
        raise ValueError("The server’s installer size differs from the catalog.")

    done = 0
    while True:
        try:
            # read1 gives progress and cancellation a chance between socket reads.
            chunk = response.read1(min(_CHUNK, size - done + 1))
        except TimeoutError as exc:
            raise ValueError("The installer download stalled. Check your connection and try again.") from exc
        except (HTTPException, OSError) as exc:
            raise ValueError("The installer download was interrupted. Try again.") from exc
        if not chunk:
            break
        done += len(chunk)
        if done > size:
            raise ValueError("The installer download is larger than its published size.")
        digest.update(chunk)
        out.write(chunk)
        if done < size:
            progress(done, size)
    if done != size:
        raise ValueError("The installer download ended early. Try again.")


def download(entry: dict, destination: Path, progress) -> None:
    """Download one catalog entry into a new file inside private staging."""
    size = entry["size"]
    algorithm = "sha512" if "sha512" in entry else "sha256"
    digest = hashlib.new(algorithm)
    created = complete = False
    try:
        with open(destination, "xb", opener=lambda path, flags: os.open(path, flags, 0o600)) as out:
            created = True
            progress(0, size)
            with _open_image(entry["url"]) as response:
                _stream_image(response, out, size, digest, progress)
            if digest.hexdigest() != entry[algorithm]:
                raise ValueError("The installer checksum differs from the catalog. Try again later.")
            out.flush()
            os.fsync(out.fileno())
        progress(size, size)
        complete = True
    except FileExistsError as exc:
        raise ValueError("The installer file already exists in the staging folder.") from exc
    except OSError as exc:
        if exc.errno == errno.ENOSPC:
            raise ValueError("Free some space on this computer and try the download again.") from exc
        raise ValueError("Cannot save the installer file. Check your storage and try again.") from exc
    finally:
        if created and not complete:
            destination.unlink(missing_ok=True)
