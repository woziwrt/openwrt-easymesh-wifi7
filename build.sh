#!/bin/bash
# Build one board and variant:
#
#   ./build.sh <board> <variant>
#     board:   bpi-r4 | bpi-r4-pro-8x | bpi-r4-lite   (boards/<board>/board.sh)
#     variant: standard (Wi-Fi) | wired   (boards/<board>/configs/<variant>.config)
#
# Run from the repository root. Source checkouts in ./openwrt and
# ./mtk-openwrt-feeds are reset and cleaned first, keeping only ./openwrt/dl
# for downloaded sources. Images end up in openwrt/bin/targets/mediatek/filogic.
#
# What is shared by both boards lives in common/, what is not in boards/.
# The upstream revisions are in pins.conf.
set -euo pipefail

usage() { echo "usage: $0 <bpi-r4|bpi-r4-pro-8x|bpi-r4-lite> <standard|wired>" >&2; exit 1; }

BOARD=${1:-}
VARIANT=${2:-}
[ -f "boards/$BOARD/board.sh" ] || usage
[ -f "boards/$BOARD/configs/$VARIANT.config" ] || usage

REPO=$(pwd)
# Optional local settings (DL_DIR, MIRROR_DIR), not tracked by git.
[ -f "$REPO/local.conf" ] && . "$REPO/local.conf"
. "$REPO/scripts/common.sh"
. "$REPO/scripts/mesh.sh"
. "$REPO/boards/$BOARD/board.sh"

load_pins "$REPO/pins.conf"

case $VARIANT in
standard) PROFILE=filogic-mac80211-mt798x_rfb-wifi7_nic ;;
wired)    PROFILE=filogic ;;
esac

fetch_sources
mesh_pin_feeds
mesh_setup_iopsys_tree
add_kernel_patches
mesh_patch_mtk_feed

cd openwrt
bash ../mtk-openwrt-feeds/autobuild/unified/autobuild.sh "$PROFILE" prepare

[ "$VARIANT" = standard ] && add_wifi_patches
board_tree
add_packages
add_files
board_packages

./scripts/feeds update -a
mesh_check_feed_pins
mesh_luci_patches
./scripts/feeds install -a
mesh_iopsys_feed
mesh_easymesh_feed

board_after_feeds
add_after_feeds

\cp "$REPO/boards/$BOARD/configs/$VARIANT.config" .config
make defconfig
add_config
board_config

bash ../mtk-openwrt-feeds/autobuild/unified/autobuild.sh "$PROFILE" build
