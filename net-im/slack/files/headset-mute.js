// Added by the Gentoo ebuild of net-im/slack with USE=headset: not a part of Slack.
//
// Syncs the mute of a huddle with the mute button and the mute light of a USB headset, over the HID Telephony page,
// as softphones do. While a huddle runs, the headset is told that a call is off-hook, so that it sends its mute presses
// here instead of muting on its own: a press clicks the mute button of the huddle, and the mute state of the huddle
// turns the mute light of the headset on and off.
;(() => {
	'use strict';

	const fs = require('node:fs');
	const { app, webContents } = require('electron');

	const LOG = '[headset-mute]';
	const READ_MS = 100;
	const POLL_MS = 300;
	const RESCAN_MS = 5000;
	const PROBE_TIMEOUT_MS = 2000;

	const usage = (page, id) => ((page << 16) | id) >>> 0;
	const PHONE_MUTE = usage(0x0b, 0x2f);
	const LED_MUTE = usage(0x08, 0x09);
	const LED_OFF_HOOK = usage(0x08, 0x17);

	// The mute button in the huddle footer of the sidebar: present during a huddle, with this class while the
	// microphone is on
	const MUTE_BUTTON = '[data-qa="huddle_sidebar_footer_mute_button"]';
	const UNMUTED_CLASS = 'p-huddle_sidebar_footer_buttons__button--mic-unmuted';
	const PROBE = `(() => {
		const button = document.querySelector('${MUTE_BUTTON}');
		return button ? !button.classList.contains('${UNMUTED_CLASS}') : null;
	})()`;
	const CLICK = `(() => {
		const button = document.querySelector('${MUTE_BUTTON}');
		button?.click();
		return Boolean(button);
	})()`;

	// Where each variable input and output field of a HID report descriptor sits:
	// a usage maps to { id, bit, size, relative }, the bit counted from the start of the report after its ID
	function parseDescriptor(d) {
		const fields = { input: new Map(), output: new Map() };
		const bits = { input: new Map(), output: new Map(), feature: new Map() };
		const stack = [];
		let globals = { page: 0, size: 0, count: 0, id: 0 };
		let usages = [];
		let usageMin = null;
		let numbered = false;

		for (let i = 0; i < d.length;) {
			const prefix = d[i];
			if (prefix === 0xfe) {

				// a long item: its data size, its tag, its data
				i += 3 + (d[i + 1] ?? 0);
				continue;
			}

			const length = [0, 1, 2, 4][prefix & 3];
			let value = 0;
			for (let k = 0; k < length; k++) {
				value |= (d[i + 1 + k] ?? 0) << (8 * k);
			}
			value >>>= 0;
			i += 1 + length;

			const type = (prefix >> 2) & 3;
			const tag = prefix >> 4;
			if (type === 1) {
				if (tag === 0) {
					globals.page = value;
				} else if (tag === 7) {
					globals.size = value;
				} else if (tag === 8) {
					globals.id = value;
					numbered = true;
				} else if (tag === 9) {
					globals.count = value;
				} else if (tag === 10) {
					stack.push({ ...globals });
				} else if (tag === 11 && stack.length) {
					globals = stack.pop();
				}
			} else if (type === 2) {

				// a usage of 4 bytes carries its own page
				const full = length === 4 ? value : usage(globals.page, value);
				if (tag === 0) {
					usages.push(full);
				} else if (tag === 1) {
					usageMin = full;
				} else if (tag === 2 && usageMin !== null) {
					for (let u = usageMin; u <= full; u++) {
						usages.push(u);
					}
					usageMin = null;
				}
			} else if (type === 0) {
				const kind = { 8: 'input', 9: 'output', 11: 'feature' }[tag];
				if (kind) {
					const offset = bits[kind].get(globals.id) ?? 0;
					const constant = (value & 0x01) !== 0;
					const variable = (value & 0x02) !== 0;
					if (kind !== 'feature' && variable && !constant && usages.length) {
						for (let n = 0; n < globals.count; n++) {
							const u = usages[Math.min(n, usages.length - 1)];
							if (!fields[kind].has(u)) {
								fields[kind].set(u, {
									id: globals.id,
									bit: offset + n * globals.size,
									size: globals.size,
									relative: (value & 0x04) !== 0,
								});
							}
						}
					}
					bits[kind].set(globals.id, offset + globals.size * globals.count);
				}
				usages = [];
				usageMin = null;
			}
		}

		const outputBytes = new Map([...bits.output].map(([id, n]) => [id, Math.ceil(n / 8)]));
		return { ...fields, outputBytes, numbered };
	}

	function readField(report, field) {
		let value = 0;
		for (let n = 0; n < field.size; n++) {
			const bit = field.bit + n;
			value |= ((report[bit >> 3] >> (bit & 7)) & 1) << n;
		}
		return value;
	}

	function setField(report, field, value) {
		for (let n = 0; n < field.size; n++) {
			const bit = field.bit + n;
			if ((value >> n) & 1) {
				report[bit >> 3] |= 1 << (bit & 7);
			}
		}
	}

	// The first hidraw device with a mute button, a mute light and an off-hook light: a headset
	function findHeadset() {
		let names = [];
		try {
			names = fs.readdirSync('/sys/class/hidraw');
		} catch {
			return null;
		}

		for (const name of names.sort()) {
			let descriptor;
			try {
				descriptor = fs.readFileSync(`/sys/class/hidraw/${name}/device/report_descriptor`);
			} catch {
				continue;
			}

			const d = parseDescriptor(descriptor);
			const mute = d.input.get(PHONE_MUTE);
			const muteLed = d.output.get(LED_MUTE);
			const offHook = d.output.get(LED_OFF_HOOK);
			if (mute && muteLed && offHook) {
				return { name, d, mute, muteLed, offHook, lastMute: 0 };
			}
		}
		return null;
	}

	let headset = null;
	let huddle = null; // { wc, muted } during a huddle
	let timers = [];
	let polling = false;
	const refused = new Set();

	function open() {
		if (headset) {
			return;
		}

		const found = findHeadset();
		if (!found) {
			return;
		}

		// non-blocking: a blocking read waits for the next button press, and holds up the exit of Slack
		try {
			found.fd = fs.openSync(`/dev/${found.name}`, fs.constants.O_RDWR | fs.constants.O_NONBLOCK);
		} catch (err) {
			if (!refused.has(found.name)) {
				refused.add(found.name);
				console.warn(LOG, `cannot open /dev/${found.name}, see the messages of net-im/slack:`, err.message);
			}
			return;
		}

		refused.delete(found.name);
		found.buffer = Buffer.alloc(1024);
		headset = found;
		console.info(LOG, `using /dev/${found.name}`);
		timers = [setInterval(read, READ_MS), setInterval(poll, POLL_MS)];
		timers.forEach((timer) => timer.unref());
	}

	function close(dev, err) {
		console.info(LOG, `closing /dev/${dev.name}:`, err?.message ?? 'end of file');
		timers.forEach(clearInterval);
		timers = [];
		huddle = null;
		headset = null;
		fs.close(dev.fd, () => {});
	}

	// Every report that came since the last read: the reports outside of a huddle too, so that none is left for
	// the next huddle
	function read() {
		const dev = headset;
		while (dev === headset) {
			let n;
			try {
				n = fs.readSync(dev.fd, dev.buffer, 0, dev.buffer.length, null);
			} catch (err) {
				if (err.code !== 'EAGAIN') {
					close(dev, err);
				}
				return;
			}

			if (n === 0) {
				close(dev);
				return;
			}
			onReport(dev, dev.buffer.subarray(0, n));
		}
	}

	function onReport(dev, data) {
		let report = data;
		if (dev.d.numbered) {
			if (data[0] !== dev.mute.id) {
				return;
			}
			report = data.subarray(1);
		}

		const value = readField(report, dev.mute);
		const last = dev.lastMute;
		dev.lastMute = value;
		if (!huddle) {
			return;
		}

		// a relative field reports each press as 1, an absolute one reports the state of a switch
		const press = dev.mute.relative ? value !== 0 : value !== last && Boolean(value) !== huddle.muted;
		if (press && !huddle.wc.isDestroyed()) {
			huddle.wc.executeJavaScript(CLICK)
				.catch((err) => console.warn(LOG, 'cannot click the mute button:', err.message));
		}
	}

	function write(dev, inHuddle, muted) {
		const reports = new Map();
		for (const [field, on] of [[dev.offHook, inHuddle], [dev.muteLed, muted]]) {
			if (!field) {
				continue;
			}
			if (!reports.has(field.id)) {
				reports.set(field.id, Buffer.alloc(dev.d.outputBytes.get(field.id)));
			}
			setField(reports.get(field.id), field, on ? 1 : 0);
		}

		for (const [id, report] of reports) {
			const out = dev.d.numbered ? Buffer.concat([Buffer.from([id]), report]) : report;
			try {
				fs.writeSync(dev.fd, out);
			} catch (err) {
				console.warn(LOG, `cannot write to /dev/${dev.name}:`, err.message);
			}
		}
	}

	function withTimeout(promise) {
		return Promise.race([
			promise,
			new Promise((resolve, reject) => setTimeout(() => reject(new Error('timeout')), PROBE_TIMEOUT_MS).unref()),
		]);
	}

	async function poll() {
		if (polling) {
			return;
		}
		polling = true;

		try {
			let found = null;
			for (const wc of webContents.getAllWebContents()) {
				if (wc.isDestroyed() || !wc.getURL().startsWith('https://app.slack.com/')) {
					continue;
				}
				const muted = await withTimeout(wc.executeJavaScript(PROBE));
				if (typeof muted === 'boolean') {
					found = { wc, muted };
					break;
				}
			}

			const dev = headset;
			if (!dev) {
				return;
			}
			const changed = Boolean(found) !== Boolean(huddle) || (found && found.muted !== huddle.muted);
			huddle = found;
			if (changed) {
				write(dev, Boolean(found), Boolean(found?.muted));
			}
		} catch {

			// a page that does not answer keeps the last known state
		} finally {
			polling = false;
		}
	}

	app.whenReady().then(() => {
		open();
		setInterval(open, RESCAN_MS).unref();
	});

	app.on('will-quit', () => {
		if (headset && huddle) {
			write(headset, false, false);
		}
	});
})();
