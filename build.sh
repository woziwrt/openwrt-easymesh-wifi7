#!/bin/bash
# Build the BPI-R4 Lite with the EasyMesh layer:
#
#   ./build.sh bpi-r4-lite standard
#
# The chassis is the BPI-R4 Lite of woziwrt/bpi-r4-deploy (boards/, common/,
# scripts/common.sh); the mesh steps are in scripts/mesh.sh. Only the
# standard (Wi-Fi) variant: a mesh node without Wi-Fi has nothing to do.
#
# Run from the repository root. Source checkouts in ./openwrt and
# ./mtk-openwrt-feeds are reset and cleaned first, keeping only ./openwrt/dl
# for downloaded sources (or the DL_DIR it links to, see local.conf).
# Images end up in openwrt/bin/targets/mediatek/filogic.
#
# The upstream revisions are in pins.conf.
set -euo pipefail

usage() { echo "usage: $0 bpi-r4-lite standard" >&2; exit 1; }

BOARD=${1:-}
VARIANT=${2:-}
[ -f "boards/$BOARD/board.sh" ] || usage
[ "$VARIANT" = standard ] || usage

REPO=$(pwd)
# Optional local settings (DL_DIR, MIRROR_DIR), not tracked by git.
[ -f "$REPO/local.conf" ] && . "$REPO/local.conf"
. "$REPO/scripts/common.sh"
. "$REPO/scripts/mesh.sh"
. "$REPO/boards/$BOARD/board.sh"

load_pins "$REPO/pins.conf"

PROFILE=filogic-mac80211-mt798x_rfb-wifi7_nic

fetch_sources
mesh_pin_feeds
mesh_setup_iopsys_tree
add_kernel_patches
mesh_patch_mtk_feed

cd openwrt
bash ../mtk-openwrt-feeds/autobuild/unified/autobuild.sh "$PROFILE" prepare

add_wifi_patches
board_tree
add_packages
add_files
mesh_files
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
mesh_config
add_config
board_config

bash ../mtk-openwrt-feeds/autobuild/unified/autobuild.sh "$PROFILE" build
