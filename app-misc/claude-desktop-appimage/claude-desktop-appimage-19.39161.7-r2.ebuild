# Copyright 2026 Gentoo Authors
# Distributed under the terms of the GNU General Public License v2

EAPI=8

inherit desktop xdg

# Upstream tags combine the packaging release with the Claude Desktop version.
MY_REL="3.3.26"
MY_TAG="v${MY_REL}+claude${PV}"
MY_PN="claude-desktop-unofficial"
APP_ID="io.github.aaddrick.claude-desktop-debian"
BASE_URI="https://github.com/aaddrick/claude-desktop-debian/releases/download/${MY_TAG/+/%2B}"

DESCRIPTION="Unofficial AppImage repackaging of the Claude desktop app"
HOMEPAGE="https://github.com/aaddrick/claude-desktop-debian"
SRC_URI="
	amd64? ( ${BASE_URI}/${MY_PN}-${PV}-${MY_REL}-amd64.AppImage -> ${P}-${MY_REL}-amd64.AppImage )
	arm64? ( ${BASE_URI}/${MY_PN}-${PV}-${MY_REL}-arm64.AppImage -> ${P}-${MY_REL}-arm64.AppImage )
"
S="${WORKDIR}"

# Claude Desktop itself is proprietary; the launcher scripts are MIT/Apache-2.0.
LICENSE="all-rights-reserved Apache-2.0 MIT"
SLOT="0"
KEYWORDS="-* ~amd64 ~arm64"
IUSE="appimage wayland"
REQUIRED_USE="elibc_glibc"
RESTRICT="bindist mirror strip test"

# Host libraries from DT_NEEDED across every ELF in the extracted AppImage.
# The native helper links libpipewire for screen capture and remote control
# through the desktop portal, which only Wayland sessions need; without it,
# Portage reports that soname as unresolved, and the rest of the app works.
RDEPEND="
	|| ( llvm-runtimes/libgcc sys-devel/gcc:* )
	app-accessibility/at-spi2-core:2
	app-shells/bash
	dev-libs/expat
	dev-libs/glib:2
	dev-libs/nspr
	dev-libs/nss
	media-libs/alsa-lib
	media-libs/mesa[gbm(+)]
	net-print/cups
	sys-apps/dbus
	>=sys-libs/glibc-2.25
	sys-libs/libcap-ng
	sys-libs/libseccomp
	virtual/libudev:=
	x11-libs/cairo
	x11-libs/gtk+:3
	x11-libs/libX11
	x11-libs/libxcb
	x11-libs/libXcomposite
	x11-libs/libXdamage
	x11-libs/libXext
	x11-libs/libXfixes
	x11-libs/libxkbcommon
	x11-libs/libXrandr
	x11-libs/pango
	x11-misc/xdg-utils
	appimage? ( sys-fs/fuse:3 )
	wayland? ( media-video/pipewire )
"

QA_PREBUILT="*"

appimage_name() {
	case ${ARCH} in
		amd64|arm64) printf '%s-%s-%s.AppImage' "${P}" "${MY_REL}" "${ARCH}" ;;
		*) die "unsupported architecture: ${ARCH}" ;;
	esac
}

src_unpack() {
	cp "${DISTDIR}/$(appimage_name)" "${S}/${PN}.AppImage" || die
	chmod +x "${S}/${PN}.AppImage" || die
	# Extracting at build time avoids a FUSE dependency for the default install.
	"${S}/${PN}.AppImage" --appimage-extract > /dev/null || die
}

src_prepare() {
	default

	sed -i -e "s|^Exec=.*|Exec=${PN} %u|" \
		"squashfs-root/usr/share/applications/${APP_ID}.desktop" || die
}

src_install() {
	cd squashfs-root || die

	domenu "usr/share/applications/${APP_ID}.desktop"
	doicon -s 256 "usr/share/icons/hicolor/256x256/apps/${APP_ID}.png"
	insinto /usr/share/metainfo
	doins "usr/share/metainfo/${APP_ID}.appdata.xml"

	if use appimage; then
		newbin "${S}/${PN}.AppImage" "${PN}"
	else
		local apphome="/opt/${PN}"
		dodir "${apphome}"
		cp -a . "${ED}${apphome}/" || die
		# The launcher points autostart and file-manager entries at
		# $APPIMAGE; give it this persistent path, as the runtime would.
		cat > "${T}/${PN}" <<-EOF || die
			#!/bin/sh
			APPIMAGE="${EPREFIX}/usr/bin/${PN}" exec "${EPREFIX}${apphome}/AppRun" "\$@"
		EOF
		dobin "${T}/${PN}"
	fi
}

pkg_postinst() {
	xdg_pkg_postinst

	elog "This is an unofficial repackaging of Claude Desktop."
	elog "It is not affiliated with, endorsed by, or supported by Anthropic."
	elog "Run '${PN} --doctor' to diagnose launch problems."
	elog "Enable USE=appimage to install the raw AppImage instead of extracting it into /opt."
}
