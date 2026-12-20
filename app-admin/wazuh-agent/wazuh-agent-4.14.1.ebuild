# Copyright 2026 Gentoo Authors
# Distributed under the terms of the GNU General Public License v2

EAPI=8

inherit linux-info optfeature systemd toolchain-funcs

# DEPS_VERSION in src/Makefile: the version of the tarballs of packages.wazuh.com/deps
DEPS_VERSION=47
# HTTP_REQUEST_BRANCH in src/Makefile
HTTP_REQUEST_COMMIT="cd50797cfe03c27f3759bdc243fecca6f7535d35"
# For the eBPF object of the file integrity monitoring, when the running kernel has no BTF, like in a chroot;
# libbpf-bootstrap of Wazuh clones the main branch
VMLINUX_H_COMMIT="c32912840154a82205530cd6d498b346ac73a6d1"

# Bundled always: ::gentoo has no package for them, or not the version or the API that Wazuh needs; audit, because
# Wazuh includes its lib/private.h, which sys-process/audit does not install; cpp-httplib, a header for the tests,
# because src/CMakeLists.txt downloads it when missing
WAZUH_DEPS=( audit-userspace cpp-httplib libdb pacman procps rpm )
# Bundled with USE=-system-libs, from ::gentoo with USE=system-libs
WAZUH_DEPS_SYSTEM=(
	bzip2 cJSON curl dbus libarchive libpcre2 libyaml lua msgpack openssl popt sqlite zlib
)
WAZUH_DEPS_TEST=( benchmark googletest )

wazuh_deps_uri() {
	local dep
	for dep; do
		echo "https://packages.wazuh.com/deps/${DEPS_VERSION}/libraries/sources/${dep}.tar.gz
			-> wazuh-deps-${DEPS_VERSION}-${dep}.tar.gz"
	done
}

DESCRIPTION="Wazuh agent: security monitoring of the host for a Wazuh server"
HOMEPAGE="https://wazuh.com/ https://github.com/wazuh/wazuh"
SRC_URI="
	https://github.com/wazuh/wazuh/archive/v${PV}.tar.gz -> wazuh-${PV}.tar.gz
	https://github.com/wazuh/wazuh-http-request/archive/${HTTP_REQUEST_COMMIT}.tar.gz
		-> wazuh-http-request-${HTTP_REQUEST_COMMIT:0:8}.tar.gz
	https://github.com/libbpf/vmlinux.h/archive/${VMLINUX_H_COMMIT}.tar.gz
		-> libbpf-vmlinux.h-${VMLINUX_H_COMMIT:0:8}.tar.gz
	$(wazuh_deps_uri "${WAZUH_DEPS[@]}")
	!system-libs? (
		$(wazuh_deps_uri "${WAZUH_DEPS_SYSTEM[@]}")
		https://packages.wazuh.com/deps/21/libraries/sources/nlohmann.tar.gz -> wazuh-deps-21-nlohmann.tar.gz
	)
	test? ( $(wazuh_deps_uri "${WAZUH_DEPS_TEST[@]}") )
"
S="${WORKDIR}/wazuh-${PV}"

LICENSE="GPL-2"
SLOT="0"
# TODO: keyword ~amd64 after the first build and a connected agent
IUSE="+system-libs test"
RESTRICT="!test? ( test )"

ACCT_DEPEND="
	acct-group/wazuh
	acct-user/wazuh
"
COMMON_DEPEND="
	${ACCT_DEPEND}
	dev-libs/libbpf:=
	system-libs? (
		app-arch/bzip2:=
		app-arch/libarchive:=
		dev-db/sqlite:3
		dev-lang/lua:5.4
		dev-libs/cJSON:=
		dev-libs/libpcre2:=
		dev-libs/libyaml
		dev-libs/msgpack:=
		dev-libs/openssl:=
		dev-libs/popt
		net-misc/curl
		sys-apps/dbus
		virtual/zlib:=
	)
"
RDEPEND="
	${COMMON_DEPEND}
	!app-admin/wazuh-agent-bin
"
DEPEND="
	${COMMON_DEPEND}
	system-libs? ( dev-cpp/nlohmann_json )
	test? ( dev-util/cmocka )
"
# acct-* for install -o and -g in src_install and pkg_postinst
BDEPEND="
	${ACCT_DEPEND}
	dev-build/autoconf
	dev-build/automake
	dev-build/cmake
	dev-build/libtool
	dev-util/bpftool
	dev-util/patchelf
	llvm-core/clang
	virtual/pkgconfig
"
IDEPEND="${ACCT_DEPEND}"

PATCHES=(
	# TODO: remove with 4.14.2, which has it: GCC 13 and newer do not include <cstdint> through <string>
	# https://github.com/wazuh/wazuh/commit/d2a7c467a2768e7bbd654db25f1669bf3ecc9a9c
	"${FILESDIR}"/${P}-cstdint.patch
	# TODO: remove when Wazuh includes <filesystem> in these files; its branch 4.14.13 does not yet
	"${FILESDIR}"/${P}-filesystem.patch
	# TODO: remove with 4.14.9, which rewrote this code: GCC 16 warns about a snprintf of exec.c (-Wrestrict)
	# https://github.com/wazuh/wazuh/pull/38509
	"${FILESDIR}"/${P}-execd-wrestrict.patch
	# TODO: remove when Wazuh does not pass TARGET to the CMake of syscollector, which does not use it
	"${FILESDIR}"/${P}-syscollector-target.patch
	# TODO: remove when Wazuh builds libdb before sysinfo, which includes its db.h, and as C99: without the
	# precompiled dependencies nothing builds it first, and its function pointers without prototypes, "int (*)()",
	# fail under C23, the default of GCC 15 and newer: https://github.com/wazuh/wazuh/pull/41766
	"${FILESDIR}"/${P}-libdb.patch
)

# The CMake of the modules sets CMAKE_CXX_FLAGS_RELEASE to "-O3 -s" with GCC, and links them stripped; the Makefile
# strips the programs of active-response
QA_PRESTRIPPED="var/ossec/lib/.* var/ossec/bin/.* var/ossec/active-response/bin/.*"
# The eBPF object for the kernel, which loads it through libbpf; not a library of ld.so, so it has no .note.GNU-stack
QA_EXECSTACK="var/ossec/lib/modern.bpf.o"

# Who-data of the file integrity monitoring: the user and the process that changed a file. Without both providers,
# Wazuh watches those files in real time through inotify, without who-data. The provider audit, the default, also needs
# auditd of sys-process/audit; the provider ebpf, on kernels 6.8 and newer, bpf in CONFIG_LSM or in lsm= of the kernel
CONFIG_CHECK="~AUDIT ~BPF_SYSCALL ~DEBUG_INFO_BTF ~KPROBES ~BPF_EVENTS ~BPF_LSM"
WARNING_AUDIT="CONFIG_AUDIT: for who-data with the provider audit, the default, and for the audit log"
WARNING_BPF_SYSCALL="CONFIG_BPF_SYSCALL: for who-data with the provider ebpf"
WARNING_DEBUG_INFO_BTF="CONFIG_DEBUG_INFO_BTF: for who-data with the provider ebpf"
WARNING_KPROBES="CONFIG_KPROBES: for who-data with the provider ebpf"
WARNING_BPF_EVENTS="CONFIG_BPF_EVENTS: for who-data with the provider ebpf"
WARNING_BPF_LSM="CONFIG_BPF_LSM: for who-data with the provider ebpf"

# The arguments of make for the libraries of ::gentoo, filled in src_configure
WAZUH_MAKEARGS=()

src_unpack() {
	local a

	unpack "wazuh-${PV}.tar.gz"

	# What "make deps" downloads: there is no network in the sandbox
	for a in ${A}; do
		case ${a} in
			wazuh-deps-*)
				tar -xzf "${DISTDIR}/${a}" -C "${S}"/src/external || die
				;;
		esac
	done

	mkdir -p "${S}"/src/shared_modules/http-request || die
	tar -xzf "${DISTDIR}/wazuh-http-request-${HTTP_REQUEST_COMMIT:0:8}.tar.gz" --strip-components=1 \
		-C "${S}"/src/shared_modules/http-request || die

	mkdir "${WORKDIR}"/vmlinux.h || die
	tar -xzf "${DISTDIR}/libbpf-vmlinux.h-${VMLINUX_H_COMMIT:0:8}.tar.gz" --strip-components=1 \
		-C "${WORKDIR}"/vmlinux.h || die
}

src_prepare() {
	default

	# src/CMakeLists.txt downloads nlohmann, googletest, benchmark and cpp-httplib into src/external when they are
	# missing there: no network in the sandbox, and the old nlohmann of Wazuh next to the one of the system mixes two
	# ABIs of basic_json. The tests use googletest and benchmark of Wazuh; without the tests, empty directories
	if use system-libs; then
		ln -s "${ESYSROOT}"/usr/include/nlohmann src/external/nlohmann || die
		# TODO: remove when Wazuh links OpenSSL by name there: https://github.com/wazuh/wazuh/issues/42315
		# The CMake of browser_extensions links ${SRC_FOLDER}/external/openssl/libcrypto.a by its path; ld takes a
		# shared library under any name
		mkdir src/external/openssl || die
		ln -s "$(wazuh_syslib openssl crypto)" src/external/openssl/libcrypto.a || die

		# The sources include headers by their path in the bundled copies, like "../external/libpcre2/include/pcre2.h":
		# the headers of the system there. Files, not directories, so that no -I of the Makefile becomes /usr/include
		local link
		for link in \
			cJSON/cJSON.h:cjson/cJSON.h \
			curl/include/curl:curl \
			libpcre2/include/pcre2.h:pcre2.h \
			libyaml/include/yaml.h:yaml.h \
			sqlite/sqlite3.h:sqlite3.h \
			zlib/zconf.h:zconf.h \
			zlib/zlib.h:zlib.h
		do
			mkdir -p "src/external/$(dirname "${link%%:*}")" || die
			ln -s "${ESYSROOT}/usr/include/${link#*:}" "src/external/${link%%:*}" || die
		done
	fi
	if ! use test; then
		mkdir src/external/{benchmark,googletest} || die
	fi

	if use system-libs; then
		# make passes the variables of the libraries to its recursive calls, where the rules of the bundled copies
		# run again. The rules that configure and build in the directory of the bundled copy find a Makefile there,
		# older than the system library; for curl, whose Makefile depends on OpenSSL, a configure and a Makefile that
		# do nothing
		local dir
		for dir in curl libarchive libyaml popt/build; do
			mkdir -p src/external/${dir} || die
			touch -d @0 src/external/${dir}/Makefile || die
		done
		mkdir src/external/curl/lib || die
		printf '#!/bin/sh\n' > src/external/curl/configure || die
		chmod +x src/external/curl/configure || die
		printf 'all:\n\t@:\n' > src/external/curl/lib/Makefile || die
	fi

	# A build with TEST=yes links fakes of functions into the binaries, so src_test builds a copy of the tree; not
	# "make clean" of the built one, which would run make clean in the directories above
	if use test; then
		cp -a "${S}" "${WORKDIR}"/test || die
	fi
}

# The path of the shared library <name> of the pkg-config module <module>
wazuh_syslib() {
	local libdir
	libdir=$($(tc-getPKG_CONFIG) --variable=libdir "${1}") || die "pkg-config does not know ${1}"
	[[ -e ${libdir}/lib${2}.so ]] || die "${libdir}/lib${2}.so does not exist"
	echo "${libdir}/lib${2}.so"
}

src_configure() {
	tc-export CC CXX AR RANLIB

	# Not CC and CXX: make passes its arguments to the make of the bundled libraries too, where CC replaced the
	# libtool of Berkeley DB. The Makefile sets CC=gcc on Linux; CMake takes CC and CXX of the environment
	WAZUH_MAKEARGS=(
		TARGET=agent
		INSTALLDIR=/var/ossec
		USE_SELINUX=no
	)

	# lib/gentagtbl.sh of the bundled rpm runs ${AWK}; without it, the table of the RPM tags is empty
	export AWK=awk

	if ! use system-libs; then
		return 0
	fi

	# Each library of the Makefile is a variable with the path of its bundled static library; the path of the
	# system library instead. Not make -o: make does not pass it to its recursive calls
	local -A libs=(
		[OPENSSL_LIB]=$(wazuh_syslib openssl ssl)
		[CRYPTO_LIB]=$(wazuh_syslib openssl crypto)
		[ZLIB_LIB]=$(wazuh_syslib zlib z)
		[SQLITE_LIB]=$(wazuh_syslib sqlite3 sqlite3)
		[JSON_LIB]=$(wazuh_syslib libcjson cjson)
		[LIBYAML_LIB]=$(wazuh_syslib yaml-0.1 yaml)
		[LIBPCRE2_LIB]=$(wazuh_syslib libpcre2-8 pcre2-8)
		[LIBCURL_LIB]=$(wazuh_syslib libcurl curl)
		[MSGPACK_LIB]=$(wazuh_syslib msgpack-c msgpack-c)
		[DBUS_LIB]=$(wazuh_syslib dbus-1 dbus-1)
		[LUA_LIB]=$(wazuh_syslib lua5.4 lua5.4)
		[POPT_LIB]=$(wazuh_syslib popt popt)
		[LIBARCHIVE_LIB]=$(wazuh_syslib libarchive archive)
	)
	local var
	for var in "${!libs[@]}"; do
		WAZUH_MAKEARGS+=( "${var}=${libs[${var}]}" )
	done
	# The object files that the rules of cJSON, SQLite and msgpack build their libraries from
	WAZUH_MAKEARGS+=( cjson_o= sqlite_o= msgpack_o= )

	# The bundled rpm takes the headers of Lua and popt from these paths, which point to the bundled copies; its
	# CMakeLists.txt has only "../lua/install/include", and Gentoo has the headers of Lua in /usr/include/lua5.4
	WAZUH_MAKEARGS+=(
		RPM_INC_PATHS="$($(tc-getPKG_CONFIG) --cflags-only-I lua5.4 popt)"
		RPM_LIB_PATHS=
	)

	# The sources include "cJSON.h", "json.hpp", "curl.h" and <dbus/dbus.h>, from the directories of the bundled
	# copies. CPATH, not CFLAGS: the CMake of the modules sets CMAKE_CXX_FLAGS, and drops the ones of the environment
	local inc
	inc=$($(tc-getPKG_CONFIG) --cflags-only-I libcjson dbus-1) || die
	inc="${ESYSROOT}/usr/include/nlohmann ${ESYSROOT}/usr/include/curl ${inc//-I/}"
	export CPATH="${CPATH:+${CPATH}:}$(echo ${inc} | tr ' ' ':')"
	einfo "CPATH=${CPATH}"

	# TODO: remove when Wazuh links each module with the libraries it uses:
	# https://github.com/wazuh/wazuh/issues/42315
	# Now its modules link only libwazuhext.so, which has all the bundled libraries inside. LDFLAGS reaches the
	# binaries of the Makefile, through OSSEC_LDFLAGS, and the ones of CMake; not LIBS as an argument of make, which
	# would reach the make of the bundled libraries too
	local link="-Wl,--push-state,--no-as-needed $($(tc-getPKG_CONFIG) --libs openssl zlib sqlite3 libcjson yaml-0.1 \
		libpcre2-8 libcurl msgpack-c dbus-1 lua5.4 popt libarchive) -lbz2 -Wl,--pop-state"
	# Not append-ldflags: it warns about each -l, and CMake has no other variable for them
	export LDFLAGS="${LDFLAGS} ${link}"
}

# libbpf-bootstrap of Wazuh clones libbpf, bpftool and vmlinux.h with git, and downloads modern.bpf.c of Wazuh 4.12.0
# from GitHub, at build time. Here: libbpf and bpftool of ::gentoo, the pinned vmlinux.h, and modern.bpf.c of this
# version, with the flags of bpf_object() of its tools/cmake/FindBpfObject.cmake
wazuh_build_ebpf() {
	local out=src/external/libbpf-bootstrap/build arch=$(tc-arch-kernel) clang sysinc
	local vmlinux=${WORKDIR}/vmlinux.h/include/${arch}

	clang=$(type -P clang) || die "clang is not in PATH"
	sysinc=$("${clang}" -v -E - < /dev/null 2>&1 |
		sed -n '/<...> search starts here:/,/End of search list./{ s| \(/.*\)|-idirafter \1|p }') || die

	# The types of the running kernel, from its BTF; the agent needs BTF in the kernel to use eBPF, and CO-RE of libbpf
	# fits the object to the kernel that loads it
	if [[ -r /sys/kernel/btf/vmlinux ]]; then
		einfo "vmlinux.h: from the BTF of the running kernel"
		vmlinux=${T}/vmlinux
		mkdir -p "${vmlinux}" || die
		bpftool btf dump file /sys/kernel/btf/vmlinux format c > "${vmlinux}"/vmlinux.h || die
	else
		einfo "vmlinux.h: the running kernel has no BTF, so the pinned one of libbpf/vmlinux.h"
	fi

	mkdir -p "${out}" || die
	"${clang}" -g -O2 -target bpf -D__TARGET_ARCH_${arch} ${sysinc} -I"${vmlinux}" \
		-c src/syscheckd/src/ebpf/src/modern.bpf.c -o "${out}"/modern.bpf.o || die
	bpftool gen skeleton "${out}"/modern.bpf.o > "${out}"/modern.skel.h || die
	sed -i 's|<bpf/libbpf.h>|"wrapper_bpf.h"|' "${out}"/modern.skel.h || die
}

# The build of the agent, in the current directory, with the extra arguments of make
wazuh_make() {
	emake -C src "${WAZUH_MAKEARGS[@]}" "$@" build
}

src_compile() {
	wazuh_build_ebpf
	wazuh_make

	# The deb of Wazuh generates ossec.conf in its postinst, for the distro it runs on; Wazuh has no templates for
	# Gentoo, so its generic Linux ones apply
	mkdir "${T}"/defaults || die
	sh gen_ossec.sh conf agent gentoo 0 /var/ossec > "${T}"/defaults/ossec.conf || die
	grep -q '<address>MANAGER_IP</address>' "${T}"/defaults/ossec.conf || die "gen_ossec.sh did not generate ossec.conf"
}

src_test() {
	# The copy of src_prepare
	cd "${WORKDIR}"/test || die
	wazuh_build_ebpf
	wazuh_make TEST=yes

	local dir
	for dir in shared_modules/dbsync shared_modules/rsync data_provider wazuh_modules/syscollector syscheckd; do
		pushd "src/${dir}/build" >/dev/null || die
		ctest --output-on-failure || die "the tests of ${dir} failed"
		popd >/dev/null || die
	done
}

src_install() {
	local path

	# The install functions of install.sh, into the image; owners and modes as Wazuh sets them
	(
		. ./src/init/dist-detect.sh
		. ./src/init/shared.sh
		. ./src/init/functions.sh
		. ./src/init/wazuh/wazuh.sh
		. ./src/init/inst-functions.sh
		INSTYPE=agent
		INSTALLDIR="${ED}"/var/ossec
		DIST_NAME=gentoo
		DIST_VER=0
		# It would load the policy into the running SELinux
		InstallSELinuxPolicyPackage() { :; }
		cd src || exit 1
		InstallAgent
	) || die "InstallAgent failed"

	# Created by pkg_postinst when missing, so that an upgrade does not overwrite them
	mv "${ED}"/var/ossec/etc/local_internal_options.conf "${T}"/defaults/ || die
	rm -f "${ED}"/var/ossec/etc/{client.keys,localtime,ossec.conf} || die

	# The CMake of the modules puts its build directories into their RUNPATH, next to $ORIGIN: only the $ORIGIN ones
	# stay, and the directory of the libraries when none is left
	local file rpath dir keep
	while IFS= read -r -d '' file; do
		rpath=$(patchelf --print-rpath "${file}" 2>/dev/null) || continue
		[[ ${rpath} == *"${WORKDIR}"* ]] || continue
		keep=()
		for dir in ${rpath//:/ }; do
			[[ ${dir} == "${WORKDIR}"* ]] || keep+=( "${dir}" )
		done
		if [[ ${#keep[@]} -eq 0 ]]; then
			[[ ${file} == */lib/* ]] && keep=( '$ORIGIN' ) || keep=( '$ORIGIN/../lib' )
		fi
		rpath=$(IFS=:; echo "${keep[*]}")
		patchelf --set-rpath "${rpath}" "${file}" || die
	done < <(find "${ED}"/var/ossec -type f -print0)

	while IFS= read -r -d '' path; do
		keepdir "${path#"${ED}"}"
	done < <(find "${ED}"/var/ossec -type d -empty -print0)

	insinto /usr/share/${PN}
	doins "${T}"/defaults/{ossec.conf,local_internal_options.conf}

	# For pkg_postinst: add_localfiles.sh, with the files it reads, at their paths in the sources
	insinto /usr/share/${PN}/localfiles
	doins add_localfiles.sh VERSION.json
	insinto /usr/share/${PN}/localfiles/src/init
	doins src/init/{shared,inst-functions,template-select}.sh
	insinto /usr/share/${PN}/localfiles/etc/templates/config/generic
	doins -r etc/templates/config/generic/localfile-logs

	# For pkg_config
	exeinto /usr/libexec/${PN}
	doexe src/init/register_configure_agent.sh

	sed "s|WAZUH_HOME_TMP|/var/ossec|g" src/init/templates/${PN}.service > "${T}"/${PN}.service || die
	systemd_dounit "${T}"/${PN}.service
	newinitd "${FILESDIR}"/${PN}.initd ${PN}
}

# ossec.conf, with the logs that the agent reads: journald, or the files in /var/log that exist, as the postinst of
# the deb adds them on the host it installs to. Not in src_compile: there add_localfiles.sh finds the logs of the
# build host, and as the user portage, which cannot see into /var/log/audit, readable only by root
wazuh_install_ossec_conf() {
	local conf=${T}/ossec.conf

	cp "${EROOT}"/usr/share/${PN}/ossec.conf "${conf}" || die
	if [[ -z ${ROOT} ]]; then
		# A copy: add_localfiles.sh writes its temporary file into its own directory
		cp -r "${EROOT}"/usr/share/${PN}/localfiles "${T}"/ || die
		sh "${T}"/localfiles/add_localfiles.sh /var/ossec >> "${conf}" || die
	else
		ewarn "ossec.conf reads no logs: add_localfiles.sh finds the logs of the running system, not of ROOT."
		ewarn "On the system of ${ROOT}, add them as root with:"
		ewarn "  sh /usr/share/${PN}/localfiles/add_localfiles.sh /var/ossec >> /var/ossec/etc/ossec.conf"
	fi
	install -m 0660 -o root -g wazuh "${conf}" "${EROOT}"/var/ossec/etc/ || die
}

pkg_postinst() {
	local etc=${EROOT}/var/ossec/etc

	if [[ ! -e ${etc}/ossec.conf ]]; then
		wazuh_install_ossec_conf
	fi
	if [[ ! -e ${etc}/local_internal_options.conf ]]; then
		install -m 0640 -o root -g wazuh "${EROOT}"/usr/share/${PN}/local_internal_options.conf "${etc}"/ || die
	fi
	if [[ ! -e ${etc}/client.keys ]]; then
		install -m 0640 -o root -g wazuh /dev/null "${etc}"/client.keys || die
	fi
	if [[ -e ${EROOT}/etc/localtime ]]; then
		install -m 0640 -o root -g wazuh "${EROOT}"/etc/localtime "${etc}"/localtime || die
	fi
	if [[ ! -e ${EROOT}/var/ossec/logs/active-responses.log ]]; then
		install -m 0660 -o wazuh -g wazuh /dev/null "${EROOT}"/var/ossec/logs/active-responses.log || die
	fi

	if [[ -z ${REPLACING_VERSIONS} ]]; then
		elog "Point the agent to a Wazuh server of version ${PV} or newer; it asks for the address of the server"
		elog "and the registration password:"
		elog "  emerge --config ${CATEGORY}/${PN}"
		elog "Then enable and start the service with OpenRC:"
		elog "  rc-update add ${PN} default && rc-service ${PN} start"
		elog "Or with systemd:"
		elog "  systemctl enable --now ${PN}"
	else
		elog "Restart the agent to run ${PV}: rc-service ${PN} restart, or systemctl restart ${PN}"
	fi

	optfeature "who-data of the file integrity monitoring with the provider audit, and the audit log" sys-process/audit
}

pkg_config() {
	# Portage passes no variable of the calling environment to pkg_config of an installed package, like WAZUH_MANAGER
	# of the Wazuh deploy, so it asks for them
	local manager server password
	read -rp "Address of the Wazuh server, for the events (port 1514): " manager || die
	[[ -n ${manager} ]] || die "No address of the Wazuh server"
	read -rp "Address of the registration server (port 1515), empty for the same: " server || die
	read -rsp "Registration password, empty for none: " password || die
	echo

	einfo "Pointing the agent to ${manager}"
	WAZUH_MANAGER=${manager} WAZUH_REGISTRATION_SERVER=${server} WAZUH_REGISTRATION_PASSWORD=${password} \
		bash "${EROOT}"/usr/libexec/${PN}/register_configure_agent.sh "${EROOT}"/var/ossec || die
	einfo "Restart the agent, so that it enrolls: rc-service ${PN} restart, or systemctl restart ${PN}"
}
