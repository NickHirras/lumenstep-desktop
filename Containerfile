# SPDX-License-Identifier: GPL-2.0-or-later
FROM docker.io/library/ubuntu:26.04
ARG DEBIAN_FRONTEND=noninteractive
RUN printf '%s\n' \
        'Types: deb' \
        'URIs: http://archive.ubuntu.com/ubuntu/' \
        'Suites: resolute resolute-updates resolute-backports' \
        'Components: main universe restricted multiverse' \
        'Signed-By: /usr/share/keyrings/ubuntu-archive-keyring.gpg' \
        '' \
        'Types: deb' \
        'URIs: http://security.ubuntu.com/ubuntu/' \
        'Suites: resolute-security' \
        'Components: main universe restricted multiverse' \
        'Signed-By: /usr/share/keyrings/ubuntu-archive-keyring.gpg' \
        >/etc/apt/sources.list.d/ubuntu.sources && \
    apt-get update && apt-get install -y --no-install-recommends make gobjc libgnustep-gui-dev gnustep-back0.32-cairo libarchive-dev libv4l-dev fonts-inter fonts-dejavu-core xvfb xauth xdotool imagemagick && rm -rf /var/lib/apt/lists/*
WORKDIR /work
