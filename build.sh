#!/usr/bin/env bash
# Copyright (C) 2024-2026 Swissmakers GmbH
# Author: Michael André Reber
# License: AGPL-3.0-or-later
# https://github.com/getmatinee/matinee
#
# Builds the Matinee DEBs

set -euo pipefail
cd "$(dirname "$0")"

NODE_VERSION="${NODE_VERSION:-24.21.0}"

SUITE=bookworm
ARCH="$(dpkg --print-architecture 2>/dev/null || echo amd64)"
SOURCE=""
TAG=""

usage() {
    echo "usage: $0 [--source /path|local | --tag vX.Y.Z] [--suite bookworm|trixie|noble] [--arch amd64|arm64]" >&2
    exit 1
}

while [ $# -gt 0 ]; do
    case "$1" in
        --source) SOURCE="$2"; shift 2 ;;
        --tag) TAG="$2"; shift 2 ;;
        --suite) SUITE="$2"; shift 2 ;;
        --arch) ARCH="$2"; shift 2 ;;
        *) usage ;;
    esac
done
[ -z "$SOURCE" ] || [ -z "$TAG" ] || usage
[ -n "$SOURCE" ] || [ -n "$TAG" ] || TAG="v$(cat VERSION)"

case "$SUITE" in
    bookworm) base_image=debian:bookworm ;;
    trixie) base_image=debian:trixie ;;
    noble) base_image=ubuntu:24.04 ;;
    *) usage ;;
esac
case "$ARCH" in
    amd64) node_arch=x64 ;;
    arm64) node_arch=arm64 ;;
    *) usage ;;
esac

image="localhost/matinee-deb-build:$SUITE-$ARCH"
podman build --arch "$ARCH" -t "$image" \
    --build-arg BASE_IMAGE="$base_image" \
    -f containers/Containerfile containers

if [ -n "$SOURCE" ]; then
    version="$(./fetch-source.sh --source "$SOURCE" | tail -1)"
else
    version="$(./fetch-source.sh --tag "$TAG" | tail -1)"
fi

nodetar="node-v${NODE_VERSION}-linux-${node_arch}.tar.xz"
sh SOURCES/fetch-node.sh "$NODE_VERSION" "$nodetar" SOURCES

. SOURCES/matinee-ffmpeg/versions.env
ffkey="$( (cat SOURCES/matinee-ffmpeg/build-debian.sh SOURCES/matinee-ffmpeg/common.sh SOURCES/matinee-ffmpeg/versions.env; cat SOURCES/matinee-ffmpeg/patches/*) | sha256sum | cut -c1-8)"
ffmpegtar="matinee-ffmpeg-${FFMPEG_VERSION}-${ffkey}-${SUITE}-${ARCH}.tar.zst"
mkdir -p cache
if [ ! -f "cache/$ffmpegtar" ]; then
    podman run --rm --arch "$ARCH" -v "$PWD:/work:z" \
        -e FFMPEG_VERSION="$FFMPEG_VERSION" \
        -e PATCHDIR=/work/SOURCES/matinee-ffmpeg/patches \
        -e OUT="/work/cache/$ffmpegtar" \
        "$image" /work/SOURCES/matinee-ffmpeg/build-debian.sh
fi

rm -rf build-area
mkdir -p build-area
cp "SOURCES/matinee-src.tar.gz" "build-area/matinee_${version}.orig.tar.gz"
tar -xzf "SOURCES/matinee-src.tar.gz" -C build-area
cp -r debian "build-area/matinee-$version/debian"
# The suite suffix keeps package file names distinct across suites, as vendor repositories like docker-ce do
sed -i "1s/([^)]*)/($version-1~$SUITE)/" "build-area/matinee-$version/debian/changelog"

podman run --rm --arch "$ARCH" -v "$PWD:/work:z" \
    -w "/work/build-area/matinee-$version" \
    -e NODE_TARBALL="/work/SOURCES/$nodetar" \
    -e FFMPEG_TARBALL="/work/cache/$ffmpegtar" \
    "$image" dpkg-buildpackage -us -uc -b

mkdir -p "out/$SUITE-$ARCH"
mv build-area/*.deb "out/$SUITE-$ARCH/"

echo "packages in out/$SUITE-$ARCH:"
ls -1 "out/$SUITE-$ARCH"
