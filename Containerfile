# SPDX-License-Identifier: GPL-2.0-or-later
FROM docker.io/library/ubuntu:26.04
ARG DEBIAN_FRONTEND=noninteractive
RUN sed -i 's/^Components:.*/Components: main universe restricted multiverse/' /etc/apt/sources.list.d/ubuntu.sources && \
    apt-get update && apt-get install -y --no-install-recommends make gobjc libgnustep-gui-dev gnustep-back0.32-cairo libarchive-dev libv4l-dev fonts-inter fonts-dejavu-core xvfb xauth xdotool imagemagick && rm -rf /var/lib/apt/lists/*
WORKDIR /work
