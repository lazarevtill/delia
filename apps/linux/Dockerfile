# Pass the immutable image from shared/config/linux.json: packaging.image.
ARG BASE_IMAGE
FROM ${BASE_IMAGE}
ENV DEBIAN_FRONTEND=noninteractive
RUN apt-get update -qq && apt-get install --no-install-recommends -y \
    ca-certificates build-essential pkg-config python3 curl xz-utils \
    libasound2-dev libpulse-dev libwebkit2gtk-4.1-dev libayatana-appindicator3-dev \
    libssl-dev librsvg2-dev libsecret-1-dev libvulkan-dev \
    ffmpeg pulseaudio pulseaudio-utils xvfb dbus-x11 x11-utils \
    xdg-desktop-portal xdg-desktop-portal-gtk gnome-keyring fonts-dejavu-core \
    patchelf desktop-file-utils rpm zstd file \
    && rm -rf /var/lib/apt/lists/*
WORKDIR /repo
