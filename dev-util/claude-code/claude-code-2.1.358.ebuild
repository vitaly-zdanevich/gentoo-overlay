# Copyright 1999-2026 Gentoo Authors
# Distributed under the terms of the GNU General Public License v2

EAPI=8

DESCRIPTION="Claude Code - an agentic coding tool by Anthropic"
HOMEPAGE="https://claude.com/product/claude-code"

# NOTE(JayF): Claude code's official install method is now curl|bash
#             the script is simple: it fetches the latest version,
#             downloads a manifest of files for that version, and
#             downloads a single binary claude executable matching.
GCS_BUCKET="https://downloads.claude.ai/claude-code-releases"
SRC_URI="
	amd64? (
		elibc_glibc? ( ${GCS_BUCKET}/${PV}/linux-x64/claude -> claude-amd64-glibc-${PV} )
		elibc_musl?  ( ${GCS_BUCKET}/${PV}/linux-x64-musl/claude -> claude-amd64-musl-${PV} )
	)
	arm64? (
		elibc_glibc? ( ${GCS_BUCKET}/${PV}/linux-arm64/claude -> claude-arm64-glibc-${PV} )
		elibc_musl?  ( ${GCS_BUCKET}/${PV}/linux-arm64-musl/claude -> claude-arm64-musl-${PV} )
	)"
S="${WORKDIR}"

# NOTE(JayF): claude-code is only usable via paid subscription and has a
#             clickthrough EULA-type license. Please see $HOMEPAGE for
#             full details.
LICENSE="all-rights-reserved"
SLOT="0"
KEYWORDS="amd64 arm64"
QA_PREBUILT="opt/bin/claude"

RDEPEND="sys-apps/ripgrep"

# Claude Code runs on an Ivy Bridge CPU, which has AVX but no AVX2
IUSE="cpu_flags_x86_avx settings"
REQUIRED_USE="amd64? ( cpu_flags_x86_avx )"

RESTRICT="bindist mirror strip"

# Since 2.1.339 (built on 7 December 2026) the executable is compiled ahead of
# time: it holds machine code, not the bundled source that
# claude-code-drop-bottom-border.py edits, so it is installed as it is.
src_unpack() {
	:
}

src_install() {
	exeinto /opt/bin
	newexe "${DISTDIR}/${A}" claude

	insinto /etc/${PN}
	newins "${FILESDIR}/managed-settings-native.json" managed-settings.json

	# Draws the replies without the 2-column indent. It loads only from a folder named in CLAUDE_CODE_PLUGIN_DIRS:
	# by USE=settings below, or by the env block of ~/.claude/settings.json, which a managed one would override.
	insinto /usr/share/${PN}
	doins -r "${FILESDIR}"/full-width-replies

	# Off by default: ~/.claude stays in charge. These files override that.
	if use settings; then
		cp -a "${FILESDIR}"/spinner-to-status "${ED}/usr/share/${PN}/" || die

		# CLAUDE_CODE_PLUGIN_DIRS is a path.delimiter list of absolute plugin roots. This one drop-in names every
		# mod: another that set it would replace the list, not add to it.
		local share=${EPREFIX}/usr/share/${PN}
		insinto /etc/${PN}/managed-settings.d
		cat > "${T}"/plugin-dirs.json <<-EOF || die
		{
			"env": {
				"CLAUDE_CODE_PLUGIN_DIRS": "${share}/spinner-to-status:${share}/full-width-replies"
			}
		}
		EOF
		doins "${T}"/plugin-dirs.json

		# Unset tui lets Claude pick fullscreen. Pin the classic renderer.
		cat > "${T}"/tui.json <<-EOF || die
		{
			"tui": "default"
		}
		EOF
		doins "${T}"/tui.json

		# The official marketplace needs no extraKnownMarketplaces entry for this id.
		cat > "${T}"/defaults.json <<-EOF || die
		{
			"theme": "dark",
			"enabledPlugins": {
				"gopls-lsp@claude-plugins-official": true
			},
			"permissions": {
				"allow": [
					"WebFetch(domain:docs.cloud.google.com)"
				]
			},
			"modelSettings": {
				"claude-opus-5-5": {
					"effortLevel": "high"
				}
			}
		}
		EOF
		doins "${T}"/defaults.json
	fi
}

pkg_postinst() {
	if ! use settings; then
		elog "To draw the replies at the full width of the terminal, add"
		elog "${EPREFIX}/usr/share/${PN}/full-width-replies"
		elog "to CLAUDE_CODE_PLUGIN_DIRS, a ':' list, in the env block of ~/.claude/settings.json"
	fi

	if ! grep -q DISABLE_INSTALLATION_CHECKS /etc/claude-code/managed-settings.json; then
		ewarn "Ensure you run etc-update or dispatch-conf before executing claude."
		ewarn "Failure to properly integrate changes to /etc/claude-code/managed-settings.json"
		ewarn "may lead to claude installing itself to your homedir without asking."
	fi

	# From the 2.1.339 changelog: the ahead-of-time build may fail to start with it.
	if [[ $(< /proc/sys/vm/overcommit_memory) == 2 ]]; then
		ewarn "vm.overcommit_memory is 2: claude ${PV} may fail to start with it."
	fi
}
