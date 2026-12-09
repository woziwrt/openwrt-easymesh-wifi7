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

# --- our EasyMesh feed and the MTK feed patch ---------------------------------
# mt76-vendor: air-monitor MAC as six bytes, not a nest of six u8 - without it
# `mt76-vendor <dev> set amnt <idx> <mac>` always fails with EINVAL.
# Run in $REPO, before autobuild prepare.
mesh_patch_mtk_feed() {
	patch -p1 -N -d mtk-openwrt-feeds < "$REPO/mesh/patches/mtk-feed/999-vendor-01-amnt-macaddr-flat.patch" \
		|| mesh_die "999-vendor-01 does not apply"
	# The MTK feed ships cmake_minimum_required(VERSION 2.8); CMake 4.x refuses
	# anything below 3.5. Same fix OpenWrt uses for libjson-c.
	sed -i "s/^cmake_minimum_required(VERSION 2\.8)/cmake_minimum_required(VERSION 3.5)/" \
		mtk-openwrt-feeds/feed/app/mt76-vendor/src/CMakeLists.txt
	mesh_ok "MTK feed: mt76-vendor amnt patch"
}

# Our changes to LuCI itself: the Router Password page asks for the current
# password, and an empty new one removes it. Run in openwrt/ after
# `feeds update`, before `feeds install`.
mesh_luci_patches() {
	local f
	for f in "$REPO"/mesh/patches/luci/*.patch; do
		[ -f "$f" ] || continue
		patch -p1 -N -d feeds/luci < "$f" || mesh_die "$(basename "$f") does not apply to feeds/luci"
	done
}

# Run in openwrt/, after mesh_iopsys_feed. luci-app-wifimgr comes from this
# feed (v0.1-preview, 3.0.0), not from common/packages (deploy, 4.0.0).
mesh_easymesh_feed() {
	echo "src-link easymeshr6 $REPO/feed" >> feeds.conf.default
	./scripts/feeds update easymeshr6
	./scripts/feeds install easymesh easymesh-core easymesh-config easymesh-mesh \
		easymesh-wifi easymesh-api easymesh-trace luci-app-easymesh luci-app-wifimgr
	mesh_ok "EasyMesh feed installed"
}

# --- configuration (run in openwrt/, after the board config and defconfig) ---
# Every image this build makes; mesh_check_config stops the build on any other.
MESH_DEVICES="bananapi_bpi-r4-lite"

# The iopsys stack and tools every node needs (release: em_apply_defconfig).
mesh_apply_defconfig() {
	cat >> .config <<'EASYMESH_EOF'
CONFIG_PACKAGE_libeasy=y
CONFIG_PACKAGE_libwifi=y
CONFIG_PACKAGE_libwifiutils=y
CONFIG_PACKAGE_libieee1905=y
CONFIG_PACKAGE_ieee1905=y
CONFIG_PACKAGE_ieee1905-map-plugin=y
CONFIG_PACKAGE_wifimngr=y
CONFIG_PACKAGE_map-agent=y
CONFIG_PACKAGE_kmod-ebtables=y
CONFIG_PACKAGE_map-controller=y
CONFIG_PACKAGE_wpad-openssl=y
CONFIG_PACKAGE_hostapd-common=y
CONFIG_PACKAGE_hostapd-utils=y
CONFIG_PACKAGE_wpa-cli=y
CONFIG_PACKAGE_udebugd=y
CONFIG_PACKAGE_udebug-cli=y
CONFIG_PACKAGE_ucode-mod-udebug=y
CONFIG_PACKAGE_netsys_dbg_util=y
CONFIG_KERNEL_FTRACE=y
CONFIG_KERNEL_ENABLE_DEFAULT_TRACERS=y
CONFIG_KERNEL_FUNCTION_TRACER=y
CONFIG_KERNEL_DYNAMIC_FTRACE=y
CONFIG_KERNEL_KPROBES=y
CONFIG_KERNEL_KPROBE_EVENTS=y
CONFIG_PACKAGE_MAC80211_TRACING=y
CONFIG_AGENT_EASYMESH_VERSION=6
CONFIG_CONTROLLER_EASYMESH_VERSION=6
CONFIG_MULTIAP_EASYMESH_VERSION=6
CONFIG_IEEE1905_ETH_MEDIA_EXTENSION=y
CONFIG_IEEE1905_EXTENSION_ALLOWED=y
CONFIG_IEEE1905_PLATFORM_HAS_WIFI=y
CONFIG_IEEE1905_WIFI_EASYMESH=y
CONFIG_LIBWIFI_SKIP_PROBES=y
CONFIG_LIBWIFI_USE_CTRL_IFACE=y
CONFIG_WIFIMNGR_CACHE_SCANRESULTS=y
CONFIG_WIFIMNGR_VENDOR_EXTENSIONS=y
CONFIG_WIFIMNGR_VENDOR_PREFIX="X_IOWRT_EU_"
CONFIG_PACKAGE_libsqlite3=y
CONFIG_PACKAGE_sqlite3-cli=y
CONFIG_PACKAGE_strace=y
CONFIG_PACKAGE_gdb=y
CONFIG_PACKAGE_gdbserver=y
CONFIG_PACKAGE_python3-light=y
# CONFIG_PACKAGE_dm-service is not set
# CONFIG_PACKAGE_libbbfdm-api is not set
# CONFIG_PACKAGE_libbbfdm-ubus is not set
# CONFIG_PACKAGE_bbf_configmngr is not set
CONFIG_BUSYBOX_CUSTOM=y
CONFIG_BUSYBOX_CONFIG_TIMEOUT=y
CONFIG_PACKAGE_luci-app-wifimgr=y
EASYMESH_EOF
	make defconfig
	# TR-181 plugins and libdpp off (the defconfig enables them by default),
	# then dm-service and libbbfdm-* - only after the plugins, which pull them in.
	sed -i -e "s/^CONFIG_IEEE1905_BUILD_TR181_PLUGIN=y/# CONFIG_IEEE1905_BUILD_TR181_PLUGIN is not set/" \
	       -e "s/^CONFIG_WIFIMNGR_BUILD_TR181_PLUGIN=y/# CONFIG_WIFIMNGR_BUILD_TR181_PLUGIN is not set/" \
	       -e "s/^CONFIG_AGENT_USE_LIBDPP=y/# CONFIG_AGENT_USE_LIBDPP is not set/" \
	       -e "s/^CONFIG_CONTROLLER_USE_LIBDPP=y/# CONFIG_CONTROLLER_USE_LIBDPP is not set/" .config
	sed -i -e "s/^CONFIG_PACKAGE_dm-service=y/# CONFIG_PACKAGE_dm-service is not set/" \
	       -e "s/^CONFIG_PACKAGE_libbbfdm-api=y/# CONFIG_PACKAGE_libbbfdm-api is not set/" \
	       -e "s/^CONFIG_PACKAGE_libbbfdm-ubus=y/# CONFIG_PACKAGE_libbbfdm-ubus is not set/" .config
	make defconfig
}

# The whole mesh baked in (=y), as in the release (em_bake_config). Left out
# on the Lite: the SDK and ImageBuilder (CONFIG_SDK/IB, an hour of build time
# for a first image) and the MTK EIP inline driver (BPI-R4 board file).
mesh_bake_config() {
	cat >> .config <<'BAKE_EOF'
CONFIG_IEEE1905_CMDU_SA_IS_ALMAC=y
CONFIG_PACKAGE_netsys_dbg_util=y
CONFIG_PACKAGE_kmod-memdump-cfg=y
CONFIG_PACKAGE_conntrack=y
CONFIG_PACKAGE_ieee1905-topology-plugin=y
CONFIG_PACKAGE_easymesh=y
CONFIG_PACKAGE_easymesh-api=y
CONFIG_PACKAGE_easymesh-config=y
CONFIG_PACKAGE_easymesh-mesh=y
CONFIG_PACKAGE_easymesh-wifi=y
CONFIG_PACKAGE_easymesh-core=y
CONFIG_PACKAGE_luci-app-easymesh=y
CONFIG_PACKAGE_luci-app-wifimgr=y
CONFIG_PACKAGE_kmod-mdio-netlink=y
CONFIG_PACKAGE_mdio-tools=y
CONFIG_PACKAGE_smp_util=y
CONFIG_PACKAGE_luci-app-tailscale-community=y
CONFIG_PACKAGE_mt76-vendor=y
CONFIG_PACKAGE_kmod-crypto-hw-safexcel=y
CONFIG_PACKAGE_eip197-mini-firmware=y
BAKE_EOF
}

# Where the Lite base config (deploy) and the release config (bpi-r4.config)
# disagree, the release wins for what the mesh depends on:
#   rsyslog          the mesh uci-defaults 93/94 configure it (kmsg reader,
#                    no remote logging); not in the Lite config
#   atenl            dropped from the mesh images on 2026-09-01 (Petr)
#   mediatek_hnat,   the mtk_hnat driver does not exist in kernel 6.12 (empty
#   mtkhnat_util     package); mtkhnat_util starts a boot script for nothing
#   attendedsysupgrade-common,
#   luci-app-attendedsysupgrade
#                    not in the release: an "upgrade" through the public ASU
#                    server would install an image without the mesh. auc and
#                    owut (the CLI clients) are not set in either config; the
#                    check below keeps all four out.
# The other Lite-only extras (l2tp, pptp, qos, omcproxy, rsyncd) stay: nothing
# in the mesh touches them.
mesh_lite_config() {
	sed -i -e "s/^CONFIG_PACKAGE_atenl=y/# CONFIG_PACKAGE_atenl is not set/" \
	       -e "s/^CONFIG_PACKAGE_kmod-mediatek_hnat=y/# CONFIG_PACKAGE_kmod-mediatek_hnat is not set/" \
	       -e "s/^CONFIG_PACKAGE_mtkhnat_util=y/# CONFIG_PACKAGE_mtkhnat_util is not set/" \
	       -e "s/^CONFIG_PACKAGE_attendedsysupgrade-common=y/# CONFIG_PACKAGE_attendedsysupgrade-common is not set/" \
	       -e "s/^CONFIG_PACKAGE_luci-app-attendedsysupgrade=y/# CONFIG_PACKAGE_luci-app-attendedsysupgrade is not set/" .config
	cat >> .config <<'LITE_EOF'
CONFIG_PACKAGE_rsyslog=y
CONFIG_PACKAGE_libestr=y
CONFIG_PACKAGE_libfastjson=y
CONFIG_PACKAGE_luci-proto-wireguard=y
LITE_EOF
}

# Check what `make defconfig` actually produced, not what we asked for: kconfig
# silently drops anything whose dependencies are not met. tail -1 because a
# symbol can appear twice and kconfig takes the last one.
mesh_config_value() { grep -E "^(# )?CONFIG_$1[= ]" .config | tail -1 || true; }

mesh_check_config() {
	local s v
	for s in libeasy libwifi libwifiutils libieee1905 ieee1905 ieee1905-map-plugin \
	         wifimngr map-agent map-controller hostapd-utils wpa-cli \
	         easymesh easymesh-core easymesh-api easymesh-config easymesh-mesh easymesh-wifi \
	         luci-app-easymesh luci-app-wifimgr conntrack ieee1905-topology-plugin \
	         smp_util luci-app-tailscale-community kmod-crypto-hw-safexcel eip197-mini-firmware \
	         rsyslog mt76-vendor wpad-openssl; do
		v=$(mesh_config_value "PACKAGE_$s")
		case "$v" in *"=y") ;; *) mesh_die "CONFIG_PACKAGE_$s is not =y (${v:-missing}) - the image would lack it" ;; esac
	done
	mesh_ok "mesh stack and tuning packages are =y"

	for s in mwan3 luci-app-mwan3 atenl kmod-mediatek_hnat mtkhnat_util \
	         attendedsysupgrade-common luci-app-attendedsysupgrade auc owut; do
		case "$(mesh_config_value "PACKAGE_$s")" in *"=y") mesh_die "CONFIG_PACKAGE_$s is =y - it must not be in a mesh image" ;; esac
	done
	# Only one wpad: the full openssl one, the others would replace it.
	for s in wpad-basic-mbedtls wpad-mbedtls wpad-basic-openssl wpad-mini wpad-basic; do
		case "$(mesh_config_value "PACKAGE_$s")" in *"=y") mesh_die "CONFIG_PACKAGE_$s is =y next to wpad-openssl" ;; esac
	done
	mesh_ok "no mwan3, atenl, hnat, attendedsysupgrade or second wpad"

	v=$(sed -n 's/^CONFIG_TARGET_DEVICE_mediatek_filogic_DEVICE_\(.*\)=y$/\1/p' .config | sort | tr '\n' ' ')
	[ "$v" = "$(printf '%s\n' $MESH_DEVICES | sort | tr '\n' ' ')" ] ||
		mesh_die "devices selected: ${v:-none}; expected: $MESH_DEVICES"
	mesh_ok "devices selected: $v"
}

mesh_config() {
	mesh_lite_config
	mesh_apply_defconfig
	mesh_bake_config
	make defconfig
	mesh_check_config
}

# --- files baked into the image (run in openwrt/, after add_files) -----------
# mesh/files: what the release puts on every board (boards/common/files there)
# minus what the Lite chassis already has (19-expand-fit-rootfs, the same
# script) and minus the BPI-R4 hostname scheme (the Lite has its own
# 99-set-hostname in boards/bpi-r4-lite/files).
mesh_files() {
	cp -a "$REPO/mesh/files/." files/
	# Image model, read by easymesh-config: a production image has the mesh
	# baked in and must never point itself at a development package feed.
	echo production > files/etc/easymesh-model
	chmod +x files/etc/uci-defaults/*
	mesh_ok "mesh files in place"
}
