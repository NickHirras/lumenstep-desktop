# SPDX-License-Identifier: GPL-2.0-or-later
FROM docker.io/library/ubuntu:26.04 AS typefaces
RUN apt-get update && DEBIAN_FRONTEND=noninteractive apt-get install -y --no-install-recommends python3-fonttools curl ca-certificates
WORKDIR /tmp
COPY kit/build-fonts.py .
RUN python3 build-fonts.py

FROM docker.io/library/ubuntu:26.04
ARG DEBIAN_FRONTEND=noninteractive
RUN sed -i 's/^Components:.*/Components: main universe restricted multiverse/' /etc/apt/sources.list.d/ubuntu.sources && \
    apt-get update && apt-get install -y --no-install-recommends make gobjc libgnustep-gui-dev gnustep-back0.32-cairo libarchive-dev libglib2.0-dev pkg-config libv4l-dev fonts-inter fonts-dejavu-core xvfb xauth xdotool imagemagick && rm -rf /var/lib/apt/lists/*
WORKDIR /work
# Text is drawn with grey antialiasing, as in a LumenStep session, so every
# image built on this one draws what a person sees (Typography in the HIG).
COPY --chmod=0644 desktop/fontconfig/fonts.conf /usr/lib/lumenstep/fontconfig/fonts.conf
ENV FONTCONFIG_PATH=/usr/lib/lumenstep/fontconfig
ENV LUMEN_REQUIRE_FONTS=1
COPY --from=typefaces /out/ /usr/share/
RUN fc-cache -f
