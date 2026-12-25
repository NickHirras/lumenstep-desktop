# SPDX-License-Identifier: GPL-2.0-or-later
FROM docker.io/library/debian:trixie-slim
ARG DEBIAN_FRONTEND=noninteractive
RUN apt-get update && apt-get install -y --no-install-recommends make gobjc libgnustep-gui-dev gnustep-back0.32-cairo libarchive-dev libv4l-dev fonts-inter fonts-dejavu-core xvfb xauth xdotool imagemagick && rm -rf /var/lib/apt/lists/*
WORKDIR /work
