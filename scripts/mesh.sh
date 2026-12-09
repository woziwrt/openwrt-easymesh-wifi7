# shellcheck shell=bash
# EasyMesh layer on top of the BPI-R4 Lite chassis, sourced by build.sh
# after scripts/common.sh.
#
# Taken from openwrt-easymesh-wifi7 v0.1-preview (64b08b9, scripts/common.sh
# there): the iopsys Multi-AP stack, our EasyMesh feed, the package set and
# the checks before the build. What differs from the release is said where
# it happens: the Lite chassis builds in ./openwrt, takes its Wi-Fi sources
# from softmac_* and has its own kernel, U-Boot and board files.

MIRROR_DIR=${MIRROR_DIR:-$HOME/mirrors}

mesh_die() { echo "ERROR: $*" >&2; exit 1; }
mesh_ok()  { echo ">>> $*"; }

# --- package feeds at their pins (run in $REPO, before autobuild prepare) ----
# Feeds from GitHub, not git.openwrt.org (it answered 504 twice in one hour on
# 2026-08-20), each at the commit in pins.conf instead of the branch head.
mesh_pin_feeds() {
	local c=openwrt/feeds.conf.default f
	sed -i -e "s|https://git.openwrt.org/feed/|https://github.com/openwrt/|g" \
	       -e "s|https://git.openwrt.org/project/|https://github.com/openwrt/|g" "$c"
	sed -i -e "s|^\(src-git packages [^;^]*\)[;^].*|\1^$FEED_PACKAGES_COMMIT|" \
	       -e "s|^\(src-git luci [^;^]*\)[;^].*|\1^$FEED_LUCI_COMMIT|" \
	       -e "s|^\(src-git routing [^;^]*\)[;^].*|\1^$FEED_ROUTING_COMMIT|" \
	       -e "s|^\(src-git telephony [^;^]*\)[;^].*|\1^$FEED_TELEPHONY_COMMIT|" \
	       -e "s|^\(src-git video [^;^]*\)[;^].*|\1^$FEED_VIDEO_COMMIT|" "$c"
	for f in packages luci routing telephony video; do
		grep -q "^src-git $f .*\^[0-9a-f]\{40\}$" "$c" || mesh_die "feed $f is not pinned in $c"
	done
	mesh_ok "feeds packages, luci, routing, telephony, video pinned"
}

# A feed that is not at its pin is not the tested one (run in openwrt/).
mesh_check_feed_pins() {
	local f want have
	for f in packages luci routing telephony video; do
		eval "want=\$FEED_$(echo "$f" | tr a-z A-Z)_COMMIT"
		have=$(git -C "feeds/$f" rev-parse HEAD 2>/dev/null)
		[ "$have" = "$want" ] || mesh_die "feeds/$f is at ${have:-nothing}, pins.conf says $want"
	done
	mesh_ok "feeds at their pins"
}

# --- iopsys Multi-AP stack ----------------------------------------------------
# Upstream at IOPSYS_BASE plus our overlay (iopsys/overlay). The resulting tree
# must hash to IOPSYS_TREE; anything else means a file was lost or changed on
# the way. Same pin and same overlay as the v0.1-preview release, so the Lite
# runs the Multi-AP code the other nodes of the mesh run. Run in $REPO.
mesh_setup_iopsys_tree() {
	local tree
	rm -rf iopsys-feed
	git clone --reference-if-able "$MIRROR_DIR/iopsys.git" "$IOPSYS_URL" iopsys-feed \
		|| mesh_die "clone of $IOPSYS_URL failed"
	git -C iopsys-feed checkout -q "$IOPSYS_BASE" || mesh_die "iopsys: base $IOPSYS_BASE not found"
	cp -a "$REPO/iopsys/overlay/." iopsys-feed/
	tree=$(cd iopsys-feed && git add -A && git write-tree)
	[ "$tree" = "$IOPSYS_TREE" ] || mesh_die "iopsys tree is $tree, expected $IOPSYS_TREE (overlay incomplete or changed)"
	mesh_ok "iopsys: upstream $IOPSYS_BASE + overlay = tree $tree"
}

# Run in openwrt/, after `feeds install -a`: only the Multi-AP packages are
# installed from the iopsys feed, not the whole feed.
mesh_iopsys_feed() {
	echo "src-link iopsys $REPO/iopsys-feed" >> feeds.conf.default
	./scripts/feeds update iopsys
	./scripts/feeds install libeasy libwifiutils libwifi libieee1905 ieee1905 \
		ieee1905-map-plugin wifimngr map-controller map-agent
}
