"""Check tg2zola source, binary, and daily service packaging without installing system packages."""

import os
from pathlib import Path
import re
import signal
import subprocess
import tempfile
import time
import unittest


OVERLAY_ROOT = Path(__file__).resolve().parents[2]
SOURCE_PACKAGE_DIRECTORY = OVERLAY_ROOT / 'www-apps' / 'tg2zola'
BIN_PACKAGE_DIRECTORY = OVERLAY_ROOT / 'www-apps' / 'tg2zola-bin'


def latest_ebuild(directory, prefix):
	ebuilds = list(directory.glob(f'{prefix}-*.ebuild'))
	if not ebuilds:
		raise AssertionError(f'Missing {prefix} ebuild in {directory}')
	return max(
		ebuilds,
		key=lambda path: tuple(int(part) for part in re.findall(r'\d+', path.stem)),
	)


INSTALL_HELPERS = (
	'inherit() { :; }; '
	'dobin() { install -m755 -- "$@" "${TEST_IMAGE}/usr/bin/"; }; '
	'exeinto() { TEST_EXEDIR="${TEST_IMAGE}$1"; mkdir -p "${TEST_EXEDIR}"; }; '
	'doexe() { install -m755 -- "$@" "${TEST_EXEDIR}/"; }; '
	'insinto() { TEST_INSDIR="${TEST_IMAGE}$1"; mkdir -p "${TEST_INSDIR}"; }; '
	'doins() { install -m644 -- "$@" "${TEST_INSDIR}/"; }; '
	'newinitd() { install -m755 -- "$1" "${TEST_IMAGE}/etc/init.d/$2"; }; '
	'systemd_dounit() { install -m644 -- "$@" "${TEST_IMAGE}/usr/lib/systemd/system/"; }; '
	'keepdir() { mkdir -p "${TEST_IMAGE}$1"; }; '
	'fowners() { :; }; '
	'fperms() { chmod "$1" "${TEST_IMAGE}$2"; }; '
	'dodoc() { install -m644 -- "$@" "${TEST_IMAGE}/usr/share/doc/"; }; '
	'einstalldocs() { install -m644 -- "${DOCS[@]}" "${TEST_IMAGE}/usr/share/doc/"; }; '
)


def make_image(root):
	image = root / 'image'
	for rel in ('usr/bin', 'etc/init.d', 'usr/lib/systemd/system', 'usr/share/doc'):
		(image / rel).mkdir(parents=True, exist_ok=True)
	return image


class Tg2zolaSourceTest(unittest.TestCase):
	"""Exercise the latest tg2zola source ebuild with mock Cargo build outputs."""

	def setUp(self):
		self.ebuild = latest_ebuild(SOURCE_PACKAGE_DIRECTORY, 'tg2zola')
		self.version = self.ebuild.stem.removeprefix('tg2zola-').split('-r')[0]

	def test_stages_binary_services_config_and_docs(self):
		with tempfile.TemporaryDirectory() as directory:
			root = Path(directory)
			work = root / 'work'
			source = work / f'telegram_channel_to_static_website-{self.version}'
			(source / 'target' / 'release').mkdir(parents=True)
			(source / 'target' / 'release' / 'tg2zola').write_bytes(b'mock-tg2zola')
			(source / 'README.md').write_text('README\n')
			(source / 'tg2zola.toml').write_text('title = "Demo"\n')
			image = make_image(root)

			result = subprocess.run(
				[
					'bash', '-ec',
					INSTALL_HELPERS
					+ 'source "$1"; '
					+ 'cargo_target_dir() { printf "target/release"; }; '
					+ 'cd "${S}"; src_install',
					'test', str(self.ebuild),
				],
				env={
					**os.environ,
					'PN': 'tg2zola',
					'PV': self.version,
					'P': f'tg2zola-{self.version}',
					'WORKDIR': str(work),
					'FILESDIR': str(SOURCE_PACKAGE_DIRECTORY / 'files'),
					'TEST_IMAGE': str(image),
				},
				capture_output=True,
				text=True,
				check=False,
			)
			self.assertEqual(result.returncode, 0, result.stderr)
			self.assertEqual((image / 'usr/bin/tg2zola').read_bytes(), b'mock-tg2zola')
			self.assertTrue((image / 'usr/libexec/tg2zola/tg2zola-sync').is_file())
			self.assertEqual((image / 'etc/tg2zola/tg2zola.conf').stat().st_mode & 0o777, 0o640)
			self.assertTrue((image / 'etc/init.d/tg2zola').is_file())
			self.assertTrue((image / 'usr/lib/systemd/system/tg2zola.service').is_file())
			self.assertTrue((image / 'usr/lib/systemd/system/tg2zola.timer').is_file())
			self.assertTrue((image / 'var/lib/tg2zola').is_dir())
			self.assertTrue((image / 'usr/share/doc/README.md').is_file())
			self.assertTrue((image / 'usr/share/doc/tg2zola.toml').is_file())


class Tg2zolaBinTest(unittest.TestCase):
	"""Exercise the latest tg2zola-bin ebuild with release-file fixtures."""

	def setUp(self):
		self.ebuild = latest_ebuild(BIN_PACKAGE_DIRECTORY, 'tg2zola-bin')
		self.version = self.ebuild.stem.removeprefix('tg2zola-bin-').split('-r')[0]

	def evaluate(self, script, **variables):
		result = subprocess.run(
			['bash', '-ec', INSTALL_HELPERS + 'source "$1"; ' + script, 'test', str(self.ebuild)],
			env={
				**os.environ,
				'PN': 'tg2zola-bin',
				'PV': self.version,
				'P': f'tg2zola-bin-{self.version}',
				'WORKDIR': '/unused',
				'FILESDIR': str(BIN_PACKAGE_DIRECTORY / 'files'),
				**variables,
			},
			capture_output=True,
			text=True,
			check=False,
		)
		self.assertEqual(result.returncode, 0, result.stderr)
		return result.stdout

	def test_versioned_distfiles_and_static_musl_metadata(self):
		expected = [
			'amd64?', '(',
			f'https://github.com/vitaly-zdanevich/telegram_channel_to_static_website/releases/download/v{self.version}/tg2zola-x86_64-unknown-linux-musl.tar.gz',
			'->', f'tg2zola-{self.version}-x86_64-unknown-linux-musl.tar.gz', ')',
			'arm64?', '(',
			f'https://github.com/vitaly-zdanevich/telegram_channel_to_static_website/releases/download/v{self.version}/tg2zola-aarch64-unknown-linux-musl.tar.gz',
			'->', f'tg2zola-{self.version}-aarch64-unknown-linux-musl.tar.gz', ')',
		]
		self.assertEqual(self.evaluate('printf "%s" "${SRC_URI}"').split(), expected)
		self.assertEqual(self.evaluate('printf "%s" "${KEYWORDS}"').split(), ['-*', '~amd64', '~arm64'])
		self.assertEqual(
			self.evaluate('printf "%s" "${RDEPEND}"').split(),
			['!www-apps/tg2zola', 'acct-group/tg2zola', 'acct-user/tg2zola'],
		)
		self.assertEqual(self.evaluate('printf "%s" "${QA_PREBUILT}"').split(), ['usr/bin/tg2zola'])

	def test_installs_binary_and_services(self):
		with tempfile.TemporaryDirectory() as directory:
			root = Path(directory)
			work = root / 'work'
			work.mkdir()
			(work / 'tg2zola').write_bytes(b'mock-musl-tg2zola')
			(work / 'README.md').write_text('README\n')
			image = make_image(root)
			self.evaluate('cd "${S}"; src_install', WORKDIR=str(work), TEST_IMAGE=str(image))
			self.assertEqual((image / 'usr/bin/tg2zola').read_bytes(), b'mock-musl-tg2zola')
			self.assertTrue((image / 'usr/libexec/tg2zola/tg2zola-sync').is_file())
			self.assertTrue((image / 'etc/init.d/tg2zola').is_file())
			self.assertTrue((image / 'usr/lib/systemd/system/tg2zola.service').is_file())
			self.assertTrue((image / 'usr/lib/systemd/system/tg2zola.timer').is_file())


class Tg2zolaSyncScriptTest(unittest.TestCase):
	"""Exercise the shared OpenRC/systemd daily regeneration runner."""

	def test_files_match_between_source_and_bin_packages(self):
		src_files = sorted(p.name for p in (SOURCE_PACKAGE_DIRECTORY / 'files').iterdir())
		bin_files = sorted(p.name for p in (BIN_PACKAGE_DIRECTORY / 'files').iterdir())
		self.assertEqual(src_files, bin_files)
		for name in src_files:
			self.assertEqual(
				(SOURCE_PACKAGE_DIRECTORY / 'files' / name).read_bytes(),
				(BIN_PACKAGE_DIRECTORY / 'files' / name).read_bytes(),
				f'service file mismatch: {name}',
			)

	def test_regenerates_configured_channels_and_stops_cleanly_in_daemon_mode(self):
		script = SOURCE_PACKAGE_DIRECTORY / 'files' / 'tg2zola-sync'
		with tempfile.TemporaryDirectory() as directory:
			root = Path(directory)
			log = root / 'calls.log'
			fake_bin = root / 'bin'
			fake_bin.mkdir()
			fake_tg = fake_bin / 'tg2zola'
			fake_tg.write_text(f'#!/bin/sh\necho "TG:$*" >> "{log}"\n')
			fake_tg.chmod(0o755)
			fake_zola = fake_bin / 'zola'
			fake_zola.write_text(f'#!/bin/sh\necho "ZOLA:$*" >> "{log}"\n')
			fake_zola.chmod(0o755)

			conf_dir = root / 'etc'
			conf_dir.mkdir()
			out_dir = root / 'out'
			(conf_dir / 'durov.toml').write_text('title = "Durov"\n')
			conf = conf_dir / 'tg2zola.conf'
			conf.write_text(
				f'CHANNELS="\n@durov\nchan2\n"\n'
				f'OUTPUT_DIR="{out_dir}"\n'
				f'BASE_URL_TEMPLATE="https://example.com/%s"\n'
				f'RUN_ZOLA="auto"\n'
				f'INTERVAL_SECONDS="300"\n'
			)
			env = {
				**os.environ,
				'PATH': f'{fake_bin}:{os.environ["PATH"]}',
				'TG2ZOLA_CONF': str(conf),
				'TG2ZOLA_CONF_DIR': str(conf_dir),
				'TG2ZOLA_BIN': str(fake_tg),
			}

			result = subprocess.run(['sh', str(script)], env=env, capture_output=True, text=True, check=False)
			self.assertEqual(result.returncode, 0, result.stderr)
			self.assertEqual(
				log.read_text().splitlines(),
				[
					f'TG:--channel durov --site {out_dir}/durov --init-site --config {conf_dir}/durov.toml --base-url https://example.com/durov',
					f'ZOLA:--root {out_dir}/durov build',
					f'TG:--channel chan2 --site {out_dir}/chan2 --init-site --base-url https://example.com/chan2',
					f'ZOLA:--root {out_dir}/chan2 build',
				],
			)

			log.unlink()
			proc = subprocess.Popen(
				['sh', str(script), '--daemon'],
				env=env,
				stdout=subprocess.PIPE,
				stderr=subprocess.PIPE,
				text=True,
			)
			for _ in range(30):
				if log.exists() and len(log.read_text().splitlines()) >= 4:
					break
				time.sleep(0.1)
			proc.send_signal(signal.SIGTERM)
			_, err = proc.communicate(timeout=5)
			self.assertEqual(proc.returncode, 0, err)


if __name__ == '__main__':
	unittest.main()
