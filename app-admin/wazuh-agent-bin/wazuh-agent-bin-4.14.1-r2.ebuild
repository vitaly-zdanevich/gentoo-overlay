# Copyright 2026 Gentoo Authors
# Distributed under the terms of the GNU General Public License v2

EAPI=8

inherit linux-info optfeature systemd unpacker

MY_PN="${PN%-bin}"

DESCRIPTION="Wazuh agent: security monitoring of the host for a Wazuh server"
HOMEPAGE="https://wazuh.com/ https://github.com/wazuh/wazuh"
SRC_URI="https://packages.wazuh.com/4.x/apt/pool/main/w/${MY_PN}/${MY_PN}_${PV}-1_amd64.deb"
S="${WORKDIR}"

LICENSE="GPL-2"
SLOT="0"
KEYWORDS="-* ~amd64"
RESTRICT="strip"
REQUIRED_USE="elibc_glibc"

# For fowners in src_install and install -g in pkg_postinst
BDEPEND="
	acct-group/wazuh
	acct-user/wazuh
"
IDEPEND="${BDEPEND}"
RDEPEND="
	${BDEPEND}
	app-shells/bash
	>=sys-libs/glibc-2.17
	virtual/libelf:=
	virtual/zlib:=
"

QA_PREBUILT="var/ossec/*"
# The deb bundles them in /var/ossec/lib
PROVIDES_EXCLUDE="libbpf.so.1 libgcc_s.so.1 libstdc++.so.6"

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

src_prepare() {
	default

	# The postinst of the deb runs these scripts, and then deletes them
	mv var/ossec/packages_files/agent_installation_scripts scripts || die
	rmdir var/ossec/packages_files || die

	# In the deb these are placeholders: its postinst generates ossec.conf for the distro, copies /etc/localtime,
	# and keeps client.keys, ossec.conf and local_internal_options.conf of the previous version.
	# Here pkg_postinst creates them when they are missing, so that an upgrade does not overwrite them
	mkdir defaults || die
	mv var/ossec/etc/local_internal_options.conf defaults/ || die
	rm var/ossec/etc/{client.keys,localtime,ossec.conf} || die
}

src_compile() {
	# Wazuh has no templates for Gentoo, so its generic Linux ones apply, as on any distro it does not know
	sh scripts/gen_ossec.sh conf agent gentoo 0 /var/ossec > defaults/ossec.conf || die
	grep -q '<address>MANAGER_IP</address>' defaults/ossec.conf || die "gen_ossec.sh did not generate ossec.conf"
}

src_install() {
	local cmd arg path f n=0

	dodir /var
	cp -a var/ossec "${ED}"/var/ || die

	# The empty directories of the deb, like logs and queue/sockets
	while IFS= read -r -d '' path; do
		keepdir "/${path}"
	done < <(find var/ossec -type d -empty -print0)

	fowners -h -R root:root /var/ossec

	# The owners and modes that the postinst of the deb sets with restore-permissions.sh
	while read -r cmd arg path; do
		[[ -e ${ED}${path} ]] || continue
		case ${cmd} in
			chown) fowners "${arg}" "${path}" ;;
			chmod) fperms "${arg}" "${path}" ;;
		esac
		n=$(( n + 1 ))
	done < <(sed -nE \
		-e "s|^chown -- '([^']+)' '([^']+)'.*|chown \1 \2|p" \
		-e "s|^chmod ([0-7]+) '([^']+)'.*|chmod \1 \2|p" \
		scripts/restore-permissions.sh)
	(( n > 100 )) || die "restore-permissions.sh has a new format: only ${n} of its lines were applied"

	# The policies of the security configuration assessment: the deb installs those of the distro,
	# and the generic ones on a distro it does not know
	insinto /var/ossec/ruleset/sca
	insopts -m 0640 -o root -g wazuh
	for f in $(<scripts/sca/generic/sca.files); do
		doins "scripts/sca/${f}"
	done
	insopts -m 0644

	insinto /usr/share/${PN}
	doins defaults/{ossec.conf,local_internal_options.conf}

	# For pkg_postinst: add_localfiles.sh, with the files it reads, at their paths in the scripts of the deb
	insinto /usr/share/${PN}/localfiles
	doins scripts/{add_localfiles.sh,VERSION.json}
	insinto /usr/share/${PN}/localfiles/src/init
	doins scripts/src/init/{shared,inst-functions,template-select}.sh
	insinto /usr/share/${PN}/localfiles/etc/templates/config/generic
	doins -r scripts/etc/templates/config/generic/localfile-logs

	# For pkg_config
	exeinto /usr/libexec/${PN}
	doexe scripts/src/init/register_configure_agent.sh

	systemd_dounit usr/lib/systemd/system/${MY_PN}.service
	newinitd "${FILESDIR}"/${MY_PN}.initd ${MY_PN}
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
		elog "  rc-update add ${MY_PN} default && rc-service ${MY_PN} start"
		elog "Or with systemd:"
		elog "  systemctl enable --now ${MY_PN}"
	else
		elog "Restart the agent to run ${PV}: rc-service ${MY_PN} restart, or systemctl restart ${MY_PN}"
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
	einfo "Restart the agent, so that it enrolls: rc-service ${MY_PN} restart, or systemctl restart ${MY_PN}"
}
