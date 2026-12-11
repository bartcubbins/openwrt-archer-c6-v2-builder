#!/bin/bash
# SPDX-License-Identifier: MIT
# Copyright (C) 2025 Pavel Dubrova <pashadubrova@gmail.com>
#
# Build OpenWrt for TP-Link Archer C6 v2.
#
# Usage: ./builder.sh [options]
#   -j N          parallel jobs (default: nproc)
#   -c, --clean   run "make clean" before building
#   -r, --release create a GitHub release after a successful build
#   -h, --help    show this help
#
# Environment overrides: REPO_SRC, RELEASE, CUSTOM_FEED, CUSTOM_FEED_BRANCH,
# DEVICE, SRC_DIR, OUT_DIR.

set -euo pipefail

trap 'echo -e "\n${0##*/}: interrupted"; exit 130' INT

# --------------------------
# Configuration
# --------------------------
BUILDER_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

SRC_DIR="${SRC_DIR:-$BUILDER_DIR/src}"
OUT_DIR="${OUT_DIR:-$BUILDER_DIR/out}"

REPO_SRC="${REPO_SRC:-https://github.com/bartcubbins/openwrt.git}"
RELEASE="${RELEASE:-openwrt-25.12}"

CUSTOM_FEED="${CUSTOM_FEED:-https://github.com/bartcubbins/openwrt-archer-c6-v2-custom-feed.git}"
CUSTOM_FEED_BRANCH="${CUSTOM_FEED_BRANCH:-}"
DIFFCONFIG="$BUILDER_DIR/archer-c6-v2.diffconfig"

DEVICE="${DEVICE:-tplink_archer-c6-v2}"
TARGET_DIR="bin/targets/ath79/generic"

JOBS="$(nproc)"
CLEAN=0
DO_RELEASE=0

usage() {
	sed -n '5,14s/^# \{0,1\}//p' "$0"
}

while [ $# -gt 0 ]; do
	case "$1" in
	-j) JOBS="$2"; shift ;;
	-j*) JOBS="${1#-j}" ;;
	-c|--clean) CLEAN=1 ;;
	-r|--release) DO_RELEASE=1 ;;
	-h|--help) usage; exit 0 ;;
	*) echo "Unknown option: $1" >&2; usage >&2; exit 1 ;;
	esac
	shift
done

STEPS=7
[ "$DO_RELEASE" -eq 1 ] && STEPS=8
STEP=0

step() {
	STEP=$((STEP + 1))
	echo "----------------------------------------"
	echo "[$STEP/$STEPS] $*"
}

die() {
	echo "Error: $*" >&2
	exit 1
}

[ -f "$DIFFCONFIG" ] || die "diffconfig $DIFFCONFIG not found"
if [ "$DO_RELEASE" -eq 1 ]; then
	command -v gh >/dev/null || die "--release needs the gh CLI"
fi

# --------------------------
# Source
# --------------------------
if [ ! -d "$SRC_DIR/.git" ]; then
	step "Cloning $REPO_SRC ($RELEASE)..."
	git clone --branch "$RELEASE" "$REPO_SRC" "$SRC_DIR"
else
	step "Updating $SRC_DIR to origin/$RELEASE..."
	git -C "$SRC_DIR" remote set-url origin "$REPO_SRC"
	git -C "$SRC_DIR" fetch origin "$RELEASE"
	if ! git -C "$SRC_DIR" diff --quiet HEAD; then
		echo "Warning: discarding local changes in $SRC_DIR" >&2
	fi
	git -C "$SRC_DIR" checkout -q -B "$RELEASE" "origin/$RELEASE"
	git -C "$SRC_DIR" reset -q --hard "origin/$RELEASE"
fi

cd "$SRC_DIR"

# --------------------------
# Feeds
# --------------------------
step "Updating and installing feeds..."
# feeds.conf overrides feeds.conf.default and keeps the tree clean
cp feeds.conf.default feeds.conf
echo "src-git customfeed ${CUSTOM_FEED}${CUSTOM_FEED_BRANCH:+;$CUSTOM_FEED_BRANCH}" >> feeds.conf

./scripts/feeds update -a
./scripts/feeds install -a

# --------------------------
# Config
# --------------------------
step "Applying $(basename "$DIFFCONFIG")..."
cp "$DIFFCONFIG" .config
make defconfig

# make defconfig silently drops symbols it cannot satisfy
missing=0
while IFS= read -r line; do
	case "$line" in
	CONFIG_*=y)
		grep -qxF "$line" .config || { echo "  not set after defconfig: $line" >&2; missing=1; }
		;;
	esac
done < "$DIFFCONFIG"
[ "$missing" -eq 0 ] || die "diffconfig was not applied completely"

[ "$CLEAN" -eq 1 ] && make clean

# --------------------------
# Download
# --------------------------
step "Downloading sources..."
make -j"$JOBS" download || make -j1 download V=s

# --------------------------
# Build
# --------------------------
step "Building firmware (-j$JOBS)..."
rm -rf "$TARGET_DIR"
if ! make -j"$JOBS"; then
	echo "Parallel build failed, retrying with -j1 V=s for a readable log..." >&2
	make -j1 V=s
fi

cd "$BUILDER_DIR"

# --------------------------
# Collect images
# --------------------------
step "Collecting images into $OUT_DIR..."
rm -rf "$OUT_DIR"
mkdir -p "$OUT_DIR"

shopt -s nullglob
images=("$SRC_DIR/$TARGET_DIR"/*"$DEVICE"-{squashfs-*,initramfs-kernel}.bin)
shopt -u nullglob
[ "${#images[@]}" -gt 0 ] || die "no images for $DEVICE in $SRC_DIR/$TARGET_DIR"

cp "${images[@]}" "$OUT_DIR/"
cp "$SRC_DIR/.config" "$OUT_DIR/config.buildinfo"
(cd "$OUT_DIR" && sha256sum ./*.bin > sha256sums)
ls -1 "$OUT_DIR"

# --------------------------
# Release info
# --------------------------
step "Writing release-info.txt..."

git_info() {
	# $1 - repo dir
	if [ -d "$1/.git" ]; then
		git -C "$1" log -1 --date=iso --pretty='  Commit: %h%n  Date:   %cd%n  Subject: `%s`'
	else
		echo "  N/A"
	fi
}

RELEASE_INFO="$OUT_DIR/release-info.txt"
{
	echo "OpenWrt build for $DEVICE"
	echo "=========================="
	echo
	echo "Build time: $(date -Iseconds)"
	echo
	echo "OpenWrt: $REPO_SRC ($RELEASE)"
	git_info "$SRC_DIR"
	echo
	echo "Custom feed: $CUSTOM_FEED"
	git_info "$SRC_DIR/feeds/customfeed"
	echo
	echo "Builder:"
	git_info "$BUILDER_DIR"
	echo
	echo "SHA256:"
	echo '```'
	cat "$OUT_DIR/sha256sums"
	echo '```'
	echo
	echo "diffconfig:"
	echo '```'
	cat "$DIFFCONFIG"
	echo '```'
} > "$RELEASE_INFO"

# --------------------------
# GitHub release
# --------------------------
if [ "$DO_RELEASE" -eq 1 ]; then
	step "Creating GitHub release..."
	TAG="build-$(date +%Y%m%d-%H%M)"
	gh release create "$TAG" "$OUT_DIR"/*.bin "$OUT_DIR/sha256sums" \
		--title "OpenWrt $DEVICE $TAG" \
		--notes-file "$RELEASE_INFO"
	echo "Release $TAG created."
fi

echo "----------------------------------------"
echo "Done. Images are in $OUT_DIR"
