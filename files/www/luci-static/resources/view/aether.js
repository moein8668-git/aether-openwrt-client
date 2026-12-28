/*
 * luci-app-aether — LuCI Web Interface for Aether VPN
 *
 * Uses built-in ubus objects (service / rc / uci / file) instead of a
 * custom shell rpcd handler. On OpenWrt 25.12.5 shell handlers under
 * /usr/libexec/rpcd may register as ubus objects with zero methods.
 */
'use strict';
'require form';
'require rpc';
'require uci';
'require ui';
'require view';
'require validation';

var AETHER_CLIENT_VERSION = 'v0.13.0';

/* Obfuscation profiles from Aether core guide — depend on protocol. */
var AETHER_PROFILES = {
	masque: {
		firewall: 'Firewall (recommended)',
		gfw: 'GFW',
		off: 'Off'
	},
	wg: {
		balanced: 'Balanced (recommended)',
		aggressive: 'Aggressive',
		light: 'Light',
		off: 'Off'
	},
	gool: {
		balanced: 'Balanced (recommended)',
		aggressive: 'Aggressive',
		light: 'Light',
		off: 'Off'
	},
	mim: {
		firewall: 'Firewall (recommended)',
		gfw: 'GFW',
		off: 'Off'
	},
	/* Core v2.3+ modern gool: WireGuard inside MASQUE accepts both families. */
	'gool-modern': {
		balanced: 'Balanced (recommended)',
		firewall: 'Firewall',
		gfw: 'GFW',
		aggressive: 'Aggressive',
		light: 'Light',
		off: 'Off'
	}
};

function aetherProfileLabels(protocol) {
	return AETHER_PROFILES[protocol] || AETHER_PROFILES.masque;
}

function aetherProfileDefault(protocol) {
	return (protocol === 'wg' || protocol === 'gool' || protocol === 'gool-modern') ? 'balanced' : 'firewall';
}

/* v1.6 introduced HTTP CONNECT, MASQUE startup deadlines, and log controls.
 * Later releases inherit this capability profile until one needs its own. */
function aetherCoreSupportsV16(version) {
	var m = String(version || '').match(/(?:^|\s)v?(\d+)\.(\d+)\.(\d+)/);
	if (!m)
		return false;
	return Number(m[1]) > 1 || (Number(m[1]) === 1 && Number(m[2]) >= 6);
}

/* v1.7 added upstream proxy chaining (--upstream). */
function aetherCoreSupportsV17(version) {
	var m = String(version || '').match(/(?:^|\s)v?(\d+)\.(\d+)\.(\d+)/);
	if (!m)
		return false;
	return Number(m[1]) > 1 || (Number(m[1]) === 1 && Number(m[2]) >= 7);
}

/* v1.8 added the resource performance profile. Routing rules, in-tunnel
 * DNS and TLS groups are core-side defaults and deliberately not exposed. */
function aetherCoreSupportsV18(version) {
	var m = String(version || '').match(/(?:^|\s)v?(\d+)\.(\d+)\.(\d+)/);
	if (!m)
		return false;
	return Number(m[1]) > 1 || (Number(m[1]) === 1 && Number(m[2]) >= 8);
}

/* v1.9 added independent dual-hop gool endpoint control. */
function aetherCoreSupportsV19(version) {
	var m = String(version || '').match(/(?:^|\s)v?(\d+)\.(\d+)\.(\d+)/);
	if (!m)
		return false;
	return Number(m[1]) > 1 || (Number(m[1]) === 1 && Number(m[2]) >= 9);
}

function aetherCoreSupportsV20(version) {
	var m = String(version || '').match(/(?:^|\s)v?(\d+)\.(\d+)\.(\d+)/);
	return !!m && Number(m[1]) >= 2;
}

function aetherCoreSupportsV21(version) {
	var m = String(version || '').match(/(?:^|\s)v?(\d+)\.(\d+)\.(\d+)/);
	if (!m)
		return false;
	return Number(m[1]) > 2 || (Number(m[1]) === 2 && Number(m[2]) >= 1);
}

/* v2.3 split gool into modern (WireGuard inside MASQUE, the default) and
 * classic (WireGuard inside WireGuard). Reverse Tor/Psiphon, --gool-peer and the
 * MASQUE options only apply to modern gool. */
function aetherCoreSupportsV23(version) {
	var m = String(version || '').match(/(?:^|\s)v?(\d+)\.(\d+)\.(\d+)/);
	if (!m)
		return false;
	return Number(m[1]) > 2 || (Number(m[1]) === 2 && Number(m[2]) >= 3);
}

/* v2.4 added --masque-sni, --api-*, TLS fingerprint tuning, held listeners
 * and a fatal bad --upstream. */
function aetherCoreSupportsV24(version) {
	var m = String(version || '').match(/(?:^|\s)v?(\d+)\.(\d+)\.(\d+)/);
	if (!m)
		return false;
	return Number(m[1]) > 2 || (Number(m[1]) === 2 && Number(m[2]) >= 4);
}

function aetherCoreSupportsV25(version) {
	var m = String(version || '').match(/(?:^|\s)v?(\d+)\.(\d+)\.(\d+)/);
	return !!m && (Number(m[1]) > 2 || (Number(m[1]) === 2 && Number(m[2]) >= 5));
}

function aetherCheckHandshake(value) {
	if (value && value.indexOf('@') >= 0)
		return 'Use aether-ctl set handshake_via for a proxy with credentials';
	if (!value || value === 'private' || /^[a-z]{2}$/i.test(value))
		return true;
	var m = value.match(/^(?:socks5h?|http):\/\/(?:[^@\/\s]+@)?(?:\[[\da-fA-F:.]+\]|[^:\/\[\]@\s]+):(\d{1,5})$/);
	return (m && +m[1] >= 1 && +m[1] <= 65535) || 'Use a region like DE or a SOCKS5 or HTTP proxy URL with port';
}

function aetherCheckNat64(value, parseIPv6) {
	if (!value || value === 'auto' || value === 'off')
		return true;
	return value.split(',').every(function(item) {
		return /^(NL|GB|FI|US)$/i.test(item) ||
			!!parseIPv6(item.replace(/\/96$/, '').replace(/^\[(.*)\]$/, '$1'));
	}) || 'Use auto, off, NL, GB, FI, US or IPv6 /96 prefixes separated by commas';
}

function aetherCheckCarriers(tor, psi, proto) {
	if ((tor === 'only' && psi !== 'off') || (psi === 'only' && tor !== 'off'))
		return 'Only mode requires the other service to be off.';
	if (tor === 'reverse' && psi === 'reverse')
		return 'Choose one reverse carrier. The other service can run through WARP.';
	if ((tor === 'reverse' || psi === 'reverse') && !/^(masque|mim|gool-modern)$/.test(proto))
		return 'Reverse requires MASQUE, MIM or modern gool.';
	return true;
}

/* Maps the stored protocol plus gool_mode to the profile/option family. */
function aetherEffectiveProto(protocol, goolMode, supportsV23) {
	if (protocol === 'gool' && supportsV23 && goolMode !== 'classic')
		return 'gool-modern';
	return protocol;
}

/* A DNS name (labels of letters, digits and hyphens separated by dots).
 * Mirrors valid_domain() in aether-ctl, which the core's --masque-sni,
 * --api-host, --api-sni and --ech-domain all want (never an IP literal). */
function aetherCheckDomain(value) {
	if (!value)
		return true;
	if (/^[0-9.]+$/.test(value) ||
	    !/^[A-Za-z0-9]([A-Za-z0-9-]*[A-Za-z0-9])?(\.[A-Za-z0-9]([A-Za-z0-9-]*[A-Za-z0-9])?)+$/.test(value))
		return 'Use a DNS name such as www.cloudflare.com';
	if (value.split('.').some(function(label) { return label.length > 63; }))
		return 'A DNS label is longer than 63 characters';
	if (String(value).length > 253)
		return 'The name is longer than 253 characters';
	return true;
}

/* ip, name, ip:port or [ipv6]:port. Mirrors valid_api_address() in aether-ctl:
 * a bare IPv6 literal without brackets is refused. */
function aetherCheckApiAddress(value) {
	var v = String(value == null ? '' : value).trim(), m;

	if (!v)
		return 'Use ip, name, ip:port or [ipv6]:port';

	if (v.charAt(0) === '[') {
		m = v.match(/^\[[0-9A-Fa-f:.]+\](?::([0-9]{1,5}))?$/);
		if (!m)
			return 'Use [ipv6] or [ipv6]:port';
	}
	else {
		if ((v.match(/:/g) || []).length > 1)
			return 'An IPv6 address must be in brackets: [2606:4700::1]:443';
		m = v.match(/^[A-Za-z0-9][A-Za-z0-9.-]*(?::([0-9]{1,5}))?$/);
		if (!m)
			return 'Use a name, an IPv4 address, or host:port';
	}

	if (m[1] != null && (Number(m[1]) < 1 || Number(m[1]) > 65535))
		return 'The port must be 1-65535';

	return true;
}

/* Core v2.4 parses TLS value lists itself and exits on anything it cannot take:
 * names are separated by ':' only (a comma is fatal), with one alphabet per
 * kind. Mirrors valid_tls_list() in aether-ctl. */
function aetherCheckTlsList(value, kind) {
	var items = String(value).split(':'), i, item;

	for (i = 0; i < items.length; i++) {
		item = items[i];

		if (!item)
			return 'No empty entry: separate names with ":"';

		if (kind === 'ciphers') {
			if (!/^[!+-]?[A-Za-z0-9_.+-]+$/.test(item))
				return 'Invalid cipher name "' + item + '"';
		}
		else if (kind === 'compression') {
			if (!/^(zlib|brotli|zstd)$/.test(item))
				return 'Use zlib, brotli or zstd, separated by ":"';
		}
		else if (kind === 'trustanchors') {
			if (!/^[0-9]+(\.[0-9]+)*$/.test(item))
				return 'Use dotted OIDs such as 11129.9.1, separated by ":"';
		}
		else if (!/^[A-Za-z0-9_.+-]+$/.test(item)) {
			return 'Invalid TLS name "' + item + '"';
		}
	}

	return true;
}

function aetherCheckTlsPadding(value) {
	if (!/^[0-9]+$/.test(String(value)) || Number(value) > 65535)
		return 'Use a whole number of bytes from 0 to 65535';
	return true;
}

function aetherSyncProfileChoices(profileOpt, section_id, protocol) {
	var labels = aetherProfileLabels(protocol);
	var keys = Object.keys(labels);
	var def = aetherProfileDefault(protocol);
	var uiEl, cur;

	profileOpt.keylist = keys.slice();
	profileOpt.vallist = keys.map(function(k) { return labels[k]; });

	try {
		uiEl = profileOpt.getUIElement(section_id);
	}
	catch (e) {
		uiEl = null;
	}

	if (!uiEl)
		return;

	cur = uiEl.getValue();
	if (cur == null || cur === '' || !labels.hasOwnProperty(cur))
		cur = def;

	if (typeof uiEl.clearChoices === 'function' && typeof uiEl.addChoices === 'function') {
		uiEl.clearChoices(true);
		uiEl.addChoices(keys, labels);
		uiEl.setValue(cur);
		return;
	}

	/* Native <select> fallback */
	var node = uiEl.node || uiEl;
	var select = (node && node.tagName === 'SELECT') ? node
		: (node && node.querySelector ? node.querySelector('select') : null);
	if (select) {
		while (select.firstChild)
			select.removeChild(select.firstChild);
		keys.forEach(function(k) {
			select.appendChild(E('option', { value: k }, labels[k]));
		});
		select.value = cur;
	}
}

function aetherSetOptionDisabled(opt, section_id, disabled) {
	var uiEl = null, node = null, controls = [];

	try {
		uiEl = opt.getUIElement(section_id);
	}
	catch (e) {
		uiEl = null;
	}

	node = uiEl ? (uiEl.node || uiEl) : document.getElementById(opt.cbid(section_id));
	if (!node)
		return;

	if (node.matches && node.matches('input, select, textarea, button, .cbi-dropdown'))
		controls.push(node);

	if (node.querySelectorAll) {
		node.querySelectorAll('input, select, textarea, button, .cbi-dropdown').forEach(function(ctrl) {
			controls.push(ctrl);
		});
	}

	controls.forEach(function(ctrl) {
		if (disabled)
			ctrl.setAttribute('disabled', 'disabled');
		else
			ctrl.removeAttribute('disabled');

		if ('disabled' in ctrl)
			ctrl.disabled = disabled;
	});
}

function aetherSyncMasqueOptions(options, section_id, protocol) {
	var disabled = (protocol !== 'masque' && protocol !== 'mim' && protocol !== 'gool-modern');
	options.forEach(function(opt) {
		aetherSetOptionDisabled(opt, section_id, disabled);
	});
}

var callServiceList = rpc.declare({
	object: 'service',
	method: 'list',
	params: [ 'name' ],
	expect: {}
});

var callRCInit = rpc.declare({
	object: 'rc',
	method: 'init',
	params: [ 'name', 'action' ],
	expect: {}
});

var callFileExec = rpc.declare({
	object: 'file',
	method: 'exec',
	params: [ 'command', 'params' ],
	expect: {}
});

function currentCoreLogs(logs, pid) {
	if (!pid) return '';
	return logs.split('\n').filter(function(line) {
		return line.indexOf('aether-run[' + pid + ']:') >= 0 || line.indexOf('aether[' + pid + ']:') >= 0;
	}).join('\n');
}

function extractLastFromLogs(logs, pattern) {
	var re, flags, m, last = '';
	if (!logs) return '';
	flags = 'g' + (pattern.ignoreCase ? 'i' : '');
	re = new RegExp(pattern.source, flags);
	while ((m = re.exec(logs)) !== null)
		last = m[1];
	return last;
}

function torLines(text) {
	var lines = [], seen = new Set();
	String(text || '').split(/\r?\n/).forEach(function(raw, index) {
		var line = raw.trim().replace(/^bridge\s+/i, '').replace(/[ \t]+/g, ' ');
		if (!line || line[0] === '#' || seen.has(line)) return;
		var parts = line.split(' '), kind = parts[0].includes(':') ? 'vanilla' : parts.shift();
		var addr = (parts.shift() || '').match(/^(?:([0-9.]+)|\[([a-fA-F0-9:]+)\]):(\d+)$/);
		if (!/^(vanilla|webtunnel|snowflake|obfs4|meek_lite)$/.test(kind) ||
			!addr || Number(addr[3]) < 1 || Number(addr[3]) > 65535 ||
			!(addr[1] ? validation.parseIPv4(addr[1]) : validation.parseIPv6(addr[2])) ||
			line.length > 2048 || /[\x00-\x1f]/.test(line) || lines.length >= 128 ||
			(kind === 'obfs4' && (!/ cert=\S+/.test(line) || !/ iat-mode=[012]( |$)/.test(line))) ||
			(kind === 'webtunnel' && !/ url=https:\/\/\S+/.test(line)))
			throw new Error('Check bridge line ' + (index + 1) + ' (maximum 128 unique lines).');
		seen.add(line);
		lines.push(line);
	});
	return lines;
}

function torSnapshot(logs, pid, now) {
	var state = pid ? 'Waiting for Tor' : 'Aether stopped', pct = null, since = 0;
	var lines = currentCoreLogs(logs || '', pid).split('\n').filter(function(line) {
		return /\btor\b|tor_|arti_client|lyrebird/i.test(line) && !/psiphon/i.test(line);
	}).map(function(line) {
		var progress = line.match(/\btor ([^:]{1,60}):\s*(\d{1,3})%/i);
		if (/bootstrapping tor/i.test(line)) { state = 'Starting'; pct = 0; since = 0; }
		if (progress) { state = progress[1]; pct = Math.min(100, Number(progress[2])); since = 0; }
		if (/tor is ready/i.test(line)) {
			state = 'Ready';
			pct = 100;
			var stamp = line.match(/\[(\d{4}-\d\d-\d\dT[\d:.]+Z)/);
			since = stamp ? Date.parse(stamp[1]) : 0;
		}
		if (/tor .*stopped|tor .*failed:/i.test(line)) { state = 'Interrupted'; pct = null; since = 0; }
		return line.replace(/\b(?:cert|url|password|token)=\S+|https?:\/\/\S+/ig, '[hidden]')
			.replace(/(?:\d{1,3}\.){3}\d{1,3}:\d+|\[[a-f0-9:]+\]:\d+|\b[a-f0-9]{40}\b/ig, '[hidden]');
	});
	if (since && now >= since) state += ' · ' + Math.floor((now - since) / 60000) + ' min since ready';
	return { state: state, pct: pct, lines: lines };
}

function torCountry(text) {
	return text.replace(/ ([A-Z]{2})$/, function(match, code) {
		return match + ' ' + String.fromCodePoint(127397 + code.charCodeAt(0), 127397 + code.charCodeAt(1));
	});
}

function psiSnapshot(logs, pid, now) {
	var lines = currentCoreLogs(logs || '', pid).split('\n').filter(function(line) {
		return /psiphon/i.test(line);
	});
	var regions = [], since = 0, state = pid ? 'Waiting for Psiphon activity' : 'Aether stopped';
	lines.forEach(function(line) {
		var match = line.match(/psiphon can leave from: ([A-Z ]+)/i);
		if (match)
			regions = match[1].toUpperCase().split(/ +/).filter(function(cc) { return /^[A-Z]{2}$/.test(cc); });
		if (/starting psiphon from|psiphon lost its tunnel|psiphon stopped/i.test(line)) {
			state = /stopped/i.test(line) ? 'Stopped' : 'Connecting';
			since = 0;
		}
		if (/psiphon is ready/i.test(line)) {
			state = 'Ready';
			var stamp = line.match(/\[(\d{4}-\d\d-\d\dT[\d:.]+Z)/);
			since = stamp ? Date.parse(stamp[1]) : 0;
		}
	});
	if (since && now >= since)
		state += ' · ' + Math.floor((now - since) / 60000) + ' min since ready';
	return { state: state, regions: regions, logs: lines.slice(-35).join('\n') };
}

function psiTransportError(value, mode, front, upstream) {
	if (!value || value === 'auto') return true;
	if (front === 'cdn') return 'Select Auto transport when using CDN fronting.';
	if (value === 'quic' && (mode === 'tunnel' || upstream))
		return 'QUIC needs a direct Psiphon connection without an upstream proxy.';
	return true;
}

function panelAction(label, output, run, question) {
	var button = E('button', { type: 'button', 'class': 'cbi-button cbi-button-action' }, label);
	button.onclick = function() {
		if (button.disabled || (question && !window.confirm(question))) return;
		button.disabled = true;
		output.textContent = 'Working…';
		Promise.resolve().then(run).then(function(text) {
			output.textContent = text;
		}).catch(function(err) {
			output.textContent = err.message || String(err);
		}).then(function() { button.disabled = false; });
	};
	return button;
}

function panelCtl(args) {
	return callFileExec('/usr/bin/aether-ctl', args).then(function(r) {
		var text = [r.stdout, r.stderr].filter(Boolean).join('\n').replace(/\x1b\[[0-9;]*m/g, '').trim();
		return text || (r.code ? 'Command failed' : 'Done');
	});
}

function countryFlag(cc) {
	cc = (cc || '').toUpperCase();
	return /^[A-Z]{2}$/.test(cc) ? String.fromCodePoint(cc.charCodeAt(0)+127397, cc.charCodeAt(1)+127397) + ' ' + cc : 'Auto';
}

function routerDashboard(version) {
	var info = E('pre'), result = E('pre'), history = E('pre', { style:'max-height:14em;overflow:auto' });
	var graph = E('canvas', { width:720, height:100, style:'width:100%;max-width:720px' });
	var current = '', busy = false;
	var upgrade = E('div');
	function checkVersions() {
		upgrade.replaceChildren();
		return panelCtl(['releases']).then(function(text) {
			var client = text.match(/^Latest aether-openwrt-client (\d+\.\d+\.\d+)$/m);
			var core = text.match(/^Latest Aether (\d+\.\d+\.\d+)$/m);
			var installed = String(version).match(/\d+\.\d+\.\d+/);
			var summary = releases(text);
			if (client && core && installed && client[1].localeCompare(AETHER_CLIENT_VERSION.slice(1), 'en', {numeric:true}) > 0 &&
				core[1].localeCompare(installed[0], 'en', {numeric:true}) >= 0) {
				var label = 'Install client ' + client[1] + ' and Aether ' + core[1];
				upgrade.appendChild(panelAction(label, result, function() {
					upgrade.replaceChildren();
					return panelCtl(['update','--client','v'+client[1],'--version','v'+core[1],'--non-interactive','--start']);
				}, label + '? This downloads the tagged installer and restarts the service. Save changes and back up your settings first.'));
			}
			return summary;
		});
	}
	function releases(text) {
		return text.split('\n').map(function(line) {
			var parts = line.split(' ');
			if (parts[0] !== 'Latest') return line;
			var local = parts[1] === 'Aether' ? version : parts[1] === 'aether-openwrt-client' ? AETHER_CLIENT_VERSION :
				uci.get('aether','main','psiphon_history') === '1' ? '2026.12.28' : '';
			var installed = String(local).match(/\d+\.\d+\.\d+/);
			if (!installed || parts[2] === 'unknown') return line;
			var newer = parts[2].localeCompare(installed[0], 'en', {numeric:true}) > 0;
			return line + ' • installed ' + installed[0] + (newer ? ' • Update available' : '');
		}).join('\n');
	}
	function render(text) {
		var points = [], rows = [], servers = [], prev;
		text.split('\n').forEach(function(line) {
			var p = line.split(' ');
			if (p[0] === 'sample') {
				if (prev && prev[1] === p[1]) points.push([Math.max(0,p[2]-prev[2]), Math.max(0,p[3]-prev[3])]);
				prev = p;
			} else if (p[0] === 'Server') {
				servers.push('#' + p[1] + '  ' + p[2] + '  ' + countryFlag(p[3]) + '  ' + p[4] + '  ' + new Date(p[5]*1000).toLocaleString() + ' • connections ' + (p[6] || '1'));
			} else if (p[0] === 'Final' || p[0] === 'Psiphon') {
				rows.push([p[0], p[1], p[2] === '--' ? '?' : countryFlag(p[2]), p[3]].join(' '));
			} else rows.push(releases(line));
		});
		current = rows.filter(function(line) { return /^(CPU |Today |Latest )/.test(line); }).join('\n');
		info.textContent = 'Requested Psiphon exit • ' + countryFlag(uci.get('aether','main','psiphon_region')) + '\n' + rows.join('\n');
		history.textContent = servers.join('\n') || 'No recorded servers';
		graph.hidden = !points.length;
		var ctx = graph.getContext('2d'), peak = 1;
		ctx.clearRect(0,0,720,100);
		points.forEach(function(pair) { peak = Math.max(peak, pair[0], pair[1]); });
		points.forEach(function(pair,i) {
			pair.forEach(function(v,j) {
				ctx.fillStyle = j ? '#168b74' : '#447dd3';
				ctx.fillRect(720-6*(points.length-i)+3*j,100,3,-100*v/peak);
			});
		});
		graph.title = 'Peak ' + (peak/1024).toFixed(1) + ' KiB per report';
	}
	function refresh() {
		if (busy) return;
		busy = true;
		return panelCtl(['dashboard']).then(render).catch(function() { info.textContent = 'Dashboard unavailable'; })
			.finally(function() { busy = false; });
	}
	var timer = setInterval(function() {
		if (!info.isConnected) clearInterval(timer);
		else if (!document.hidden) refresh();
	}, 15000);
	refresh();
	return E('div', { 'class':'cbi-section' }, [
		E('h3', {}, 'Router and exits'), info, graph,
		E('p', {}, 'Upload (blue) and download (green) per stats report • approximate totals since boot'),
		E('details', {}, [E('summary', {}, 'Recent servers • newest first'), history,
			panelAction('Clear history', result, function() {
				return panelCtl(['psi-forget']).then(function(msg) { refresh(); return msg; });
			}, 'Clear local server history?')]),
		panelAction('Check releases', result, checkVersions), upgrade,
		panelAction('Download diagnostics', result, function() {
			var a = document.createElement('a');
			a.href = URL.createObjectURL(new Blob(['Client ' + AETHER_CLIENT_VERSION + '\n' + current], {type:'text/plain'}));
			a.download = 'aether-diagnostics.txt';
			a.click();
			setTimeout(function() { URL.revokeObjectURL(a.href); }, 1000);
			return 'Excluded addresses, logs, server codes and credentials.';
		}), result
	]);
}

function getServiceStatus() {
	return Promise.all([
		callServiceList('aether').then(function(res) {
			try {
				var instances = res.aether.instances || {};
				var inst = instances.core || instances.instance1;
				if (!inst)
					return { running: false };
				return { running: !!inst.running, pid: inst.pid, command: inst.command };
			} catch (e) {
				return { running: false };
			}
		}).catch(function() {
			return { running: false };
		}),
		uci.load('aether'),
		// Read enough of the log to cover a full startup: a gool/MASQUE scan
		// writes ~40-200 lines between "Starting Aether core" and the
		// "socks5 server listening" marker, and the old 30-line window hid it.
		callFileExec('logread', [ '-e', 'aether', '-l', '250' ]).then(function(r) {
			return (r && r.stdout) ? r.stdout : '';
		}).catch(function() { return ''; }),
		callFileExec('/usr/bin/aether', [ '--version' ]).then(function(r) {
			return (r && r.stdout) ? String(r.stdout).trim() : '';
		}).catch(function() { return ''; })
	]).then(function(r) {
		var svc = r[0], logs = currentCoreLogs(r[2], svc.pid), version = r[3];
		return {
			running: svc.running,
			pid: svc.pid,
			command: svc.command,
			enabled: uci.get('aether', 'main', 'enabled') || '0',
			protocol: uci.get('aether', 'main', 'protocol') || 'masque',
			version: version.replace(/^aether\s+/i, ''),
			torMode: uci.get('aether', 'main', 'tor_mode') || 'off',
			torBind: uci.get('aether', 'main', 'tor_bind') || '127.0.0.1:1820',
			psiphonMode: uci.get('aether', 'main', 'psiphon_mode') || 'off',
			psiphonBind: uci.get('aether', 'main', 'psiphon_bind') || '127.0.0.1:1821',
			exitLoc: uci.get('aether', 'main', 'exit_loc') || '',
			goolMode: uci.get('aether', 'main', 'gool_mode') || 'modern',
			endpoint: extractLastFromLogs(logs, /using cloudflare edge ([0-9.:]+)/),
			transport: extractLastFromLogs(logs, /MASQUE transport: ([^\s]+)/),
			socks_addr: extractLastFromLogs(logs, /socks5 (?:server )?listening on ([^\s]+)/),
			obfuscation: extractLastFromLogs(logs, /obfuscation profile: (\w+)/),
			scan_mode: extractLastFromLogs(logs, /scan mode: (\w+)/),
			identity: extractLastFromLogs(logs, /device=([^\s]+)/),
			exit: extractLastFromLogs(logs, /exit:\s+([^\r\n]+)/),
			logs: r[2]
		};
	});
}

function doServiceAction(action) {
	return function() {
		var btn = this;
		btn.disabled = true;
		btn.value = '...';
		callFileExec('/usr/bin/aether-ctl', [ action ])
		.then(function(result) {
			if (!result || result.code !== 0)
				throw new Error((result && result.stderr) || 'Service action failed');
			setTimeout(function() { location.reload(); }, 3000);
		}).catch(function() {
			btn.disabled = false;
			btn.value = action.charAt(0).toUpperCase() + action.slice(1);
		});
	};
}

function doTestConnection(host) {
	return function() {
		var btn = this;
		var resultEl = document.getElementById('test-result-' + host);
		btn.disabled = true;
		btn.value = 'Testing...';
		if (resultEl) {
			resultEl.textContent = 'Connecting...';
			resultEl.style.color = '#888';
		}

		callFileExec('/usr/bin/aether-ctl', [ 'test', host ]
		).then(function(r) {
			var output = (r && r.stdout) ? r.stdout : '';
			var errput = (r && r.stderr) ? r.stderr : '';
			var combined = output + ' ' + errput;
			// New format: "OK <http_code> <ms>ms" or "FAILED <ms>ms"
			var okMatch = combined.match(/OK\s+(\d+)\s+(\d+)ms/i);
			var failMatch = combined.match(/FAILED\s+(\d+)ms/i);
			if (okMatch) {
				var info = 'HTTP ' + okMatch[1] + ' \u2014 ' + okMatch[2] + 'ms';
				if (resultEl) {
					resultEl.textContent = info;
					resultEl.style.color = '#2ecc71';
				}
			} else if (failMatch) {
				if (resultEl) {
					resultEl.textContent = 'Failed \u2014 ' + failMatch[1] + 'ms';
					resultEl.style.color = '#e74c3c';
				}
			} else {
				if (resultEl) {
					resultEl.textContent = 'Failed';
					resultEl.style.color = '#e74c3c';
				}
			}
		}).catch(function() {
			if (resultEl) {
				resultEl.textContent = 'Error';
				resultEl.style.color = '#e74c3c';
			}
		}).finally(function() {
			btn.disabled = false;
			btn.value = host;
		});
	};
}
function doCheckIp() {
	return function() {
		var btn = this;
		var resultEl = document.getElementById('test-result-ip');
		btn.disabled = true;
		btn.value = 'Checking...';
		if (resultEl) {
			resultEl.textContent = 'Connecting...';
			resultEl.style.color = '#888';
		}

		callFileExec('/usr/bin/aether-ctl', [ 'check-ip' ]
		).then(function(r) {
			var output = (r && r.stdout) ? r.stdout : '';
			var errput = (r && r.stderr) ? r.stderr : '';
			var combined = output + ' ' + errput;
			// Matches "IP: <ip> (<country>) <ms>ms" or "IP: <ip> <ms>ms"
			var ipCountryMatch = combined.match(/IP:\s*([^\s(]+)\s*\(([^)]+)\)\s+(\d+)ms/i);
			var ipMatch = combined.match(/IP:\s*([^\s(]+)\s+(\d+)ms/i);
			var failMatch = combined.match(/FAILED\s+(\d+)ms/i);

			if (ipCountryMatch) {
				if (resultEl) {
					resultEl.textContent = ipCountryMatch[1] + ' (' + ipCountryMatch[2] + ') \u2014 ' + ipCountryMatch[3] + 'ms';
					resultEl.style.color = '#2ecc71';
				}
			} else if (ipMatch) {
				if (resultEl) {
					resultEl.textContent = ipMatch[1] + ' \u2014 ' + ipMatch[2] + 'ms';
					resultEl.style.color = '#2ecc71';
				}
			} else if (failMatch) {
				if (resultEl) {
					resultEl.textContent = 'Failed \u2014 ' + failMatch[1] + 'ms';
					resultEl.style.color = '#e74c3c';
				}
			} else {
				if (resultEl) {
					resultEl.textContent = 'Failed';
					resultEl.style.color = '#e74c3c';
				}
			}
		}).catch(function() {
			if (resultEl) {
				resultEl.textContent = 'Error';
				resultEl.style.color = '#e74c3c';
			}
		}).finally(function() {
			btn.disabled = false;
			btn.value = 'Check Public IP';
		});
	};
}

function doCheckTor() {
	return function() {
		var btn = this;
		var resultEl = document.getElementById('test-result-tor');
		btn.disabled = true;
		btn.value = 'Checking...';
		if (resultEl) {
			resultEl.textContent = 'Connecting...';
			resultEl.style.color = '#888';
		}

		callFileExec('/usr/bin/aether-ctl', [ 'check-tor' ]
		).then(function(r) {
			var output = (r && r.stdout) ? r.stdout : '';
			var errput = (r && r.stderr) ? r.stderr : '';
			var combined = output + ' ' + errput;
			var torMatch = combined.match(/Tor:\s*(true|false)\s+IP:\s*(\S+)\s+(\d+)ms/i);
			var failMatch = combined.match(/FAILED\s+(\d+)ms/i);

			if (torMatch) {
				if (resultEl) {
					var isTor = /^true$/i.test(torMatch[1]);
					resultEl.textContent = (isTor ? 'Tor \u2713 ' : 'NOT Tor \u2717 ') + torMatch[2] + ' \u2014 ' + torMatch[3] + 'ms';
					resultEl.style.color = isTor ? '#2ecc71' : '#e74c3c';
				}
			} else if (failMatch) {
				if (resultEl) {
					resultEl.textContent = 'Failed \u2014 ' + failMatch[1] + 'ms';
					resultEl.style.color = '#e74c3c';
				}
			} else {
				if (resultEl) {
					resultEl.textContent = 'Failed';
					resultEl.style.color = '#e74c3c';
				}
			}
		}).catch(function() {
			if (resultEl) {
				resultEl.textContent = 'Error';
				resultEl.style.color = '#e74c3c';
			}
		}).finally(function() {
			btn.disabled = false;
			btn.value = 'Check Tor IP';
		});
	};
}

function doCheckPsiphon() {
	return function() {
		var btn = this;
		var resultEl = document.getElementById('test-result-psiphon');
		btn.disabled = true;
		btn.value = 'Checking...';
		if (resultEl) {
			resultEl.textContent = 'Connecting...';
			resultEl.style.color = '#888';
		}

		callFileExec('/usr/bin/aether-ctl', [ 'check-psiphon' ]
		).then(function(r) {
			var output = (r && r.stdout) ? r.stdout : '';
			var errput = (r && r.stderr) ? r.stderr : '';
			var combined = output + ' ' + errput;
			var ipCountryMatch = combined.match(/Psiphon:\s*IP:\s*([^\s(]+)\s*\(([^)]+)\)\s+(\d+)ms/i);
			var ipMatch = combined.match(/Psiphon:\s*IP:\s*([^\s(]+)\s+(\d+)ms/i);
			var failMatch = combined.match(/FAILED\s+(\d+)ms/i);

			if (ipCountryMatch) {
				if (resultEl) {
					resultEl.textContent = ipCountryMatch[1] + ' (' + ipCountryMatch[2] + ') \u2014 ' + ipCountryMatch[3] + 'ms';
					resultEl.style.color = '#2ecc71';
				}
			} else if (ipMatch) {
				if (resultEl) {
					resultEl.textContent = ipMatch[1] + ' \u2014 ' + ipMatch[2] + 'ms';
					resultEl.style.color = '#2ecc71';
				}
			} else if (failMatch) {
				if (resultEl) {
					resultEl.textContent = 'Failed \u2014 ' + failMatch[1] + 'ms';
					resultEl.style.color = '#e74c3c';
				}
			} else {
				if (resultEl) {
					resultEl.textContent = 'Failed';
					resultEl.style.color = '#e74c3c';
				}
			}
		}).catch(function() {
			if (resultEl) {
				resultEl.textContent = 'Error';
				resultEl.style.color = '#e74c3c';
			}
		}).finally(function() {
			btn.disabled = false;
			btn.value = 'Check Psiphon IP';
		});
	};
}

/* Parse "key=value" lines emitted by `aether-ctl passwall status`. */
function parseKeyValues(text) {
	var out = {};
	String(text || '').split('\n').forEach(function(line) {
		var m = line.match(/^\s*([a-z0-9_]+)=(.*)$/i);
		if (m)
			out[m[1]] = m[2].trim();
	});
	return out;
}

function pwRunCtl(args, btn, busyLabel) {
	var original = btn.value;
	btn.disabled = true;
	btn.value = busyLabel || 'Working...';
	return callFileExec('/usr/bin/aether-ctl', args).then(function(r) {
		if (!r || r.code !== 0) {
			var err = (r && r.stderr) ? String(r.stderr).trim().split('\n')[0] : 'Failed';
			btn.value = err;
			return false;
		}
		btn.value = 'Done';
		return true;
	}).catch(function() {
		btn.value = 'Error';
		return false;
	}).finally(function() {
		setTimeout(function() {
			btn.disabled = false;
			btn.value = original;
		}, 2000);
	});
}


return view.extend({
	load: function() {
		return {};
	},

	render: function() {
		var el = E('div', {});

		return getServiceStatus().then(function(st) {
			if (uci.get('aether', 'main', 'handshake_via') === 'private') {
				document.addEventListener('uci-applied', function() {
					callFileExec('/usr/bin/aether-ctl', [ 'cleanup-handshake' ]).then(function(r) {
						if (r.code) throw new Error('Could not clean up the private handshake URL');
					}).catch(function(err) { ui.addNotification(null, E('p', {}, err.message)); });
				});
			}
			var supportsV16 = aetherCoreSupportsV16(st.version);
			var supportsV17 = aetherCoreSupportsV17(st.version);
			var supportsV18 = aetherCoreSupportsV18(st.version);
			var supportsV19 = aetherCoreSupportsV19(st.version);
			var supportsV20 = aetherCoreSupportsV20(st.version);
			var supportsV21 = aetherCoreSupportsV21(st.version);
			var supportsV23 = aetherCoreSupportsV23(st.version);
		var supportsV24 = aetherCoreSupportsV24(st.version);
		var supportsV25 = aetherCoreSupportsV25(st.version);
			var tbl = E('table', { 'class': 'table' });

			function row(label, val) {
				if (val == null || val === '') return;
				tbl.appendChild(E('tr', { 'class': 'tr' }, [
					E('td', { 'class': 'td', 'style': 'width:160px;font-weight:600' }, label),
					E('td', { 'class': 'td' }, val)
				]));
			}

			var color = st.running ? '#2ecc71' : '#e74c3c';
			row('State', E('span', {
				'style': 'font-weight:bold;color:' + color
			}, st.running ? 'Running' : 'Stopped'));
			row('Client Version', AETHER_CLIENT_VERSION);
			if (st.version) row('Core Version', st.version);
			row('Enable on Boot', st.enabled === '1' ? 'Yes' : 'No');

			if (st.running) {
				if (st.pid) row('PID', String(st.pid));
				if (st.endpoint) row('Endpoint', E('code', {}, st.endpoint));
				if (st.transport) row('Transport', 'MASQUE / ' + st.transport);
				if (st.protocol === 'gool' && supportsV23)
					row('gool Flavor', st.goolMode === 'classic' ? 'Classic (WireGuard inside WireGuard)' : 'Modern (WireGuard inside MASQUE)');
				if (st.obfuscation) row('Obfuscation', st.obfuscation);
				if (st.scan_mode) row('Scan Mode', st.scan_mode);
				if (st.socks_addr)
					row('SOCKS5 Proxy', E('code', {}, st.socks_addr));
				else if (st.running)
					row('SOCKS5 Proxy', 'opening (waiting for tunnel validation)');
				if (st.exit) row('Last Reported Exit', st.exit);
				if (st.identity) {
					row('Device ID', E('code', {
						'style': 'font-size:11px;word-break:break-all'
					}, st.identity));
				}
			} else {
				row('Info', 'Service is not running. Click Start to begin.');
			}

			if (supportsV20) {
				if (!st.torMode || st.torMode === 'off') {
					row('Tor', 'Disabled');
				} else if (st.torMode === 'only') {
					row('Tor', 'Enabled (Tor only, no WARP tunnel)');
				} else {
					var torAddr = String(st.torBind || '127.0.0.1:1820').replace(/0\.0\.0\.0/, '127.0.0.1');
					row('Tor', E('span', {}, ['Enabled at ', E('code', {}, torAddr)]));
				}
			} else {
				row('Tor', 'Needs core v2.0+');
			}

			if (supportsV21) {
				if (!st.psiphonMode || st.psiphonMode === 'off') {
					row('Psiphon', 'Disabled');
				} else if (st.psiphonMode === 'only') {
					row('Psiphon', 'Enabled (Psiphon only, no WARP tunnel)');
				} else {
					var psiAddr = String(st.psiphonBind || '127.0.0.1:1821').replace(/0\.0\.0\.0/, '127.0.0.1');
					row('Psiphon', E('span', {}, ['Enabled at ', E('code', {}, psiAddr)]));
				}
				if (st.exitLoc && st.exitLoc !== 'off' && st.exitLoc !== 'auto')
					row('Exit Policy', st.exitLoc);
			} else {
				row('Psiphon', 'Needs core v2.1+');
			}

			var btns = E('div', {
				'style': 'margin-top:10px;display:flex;gap:8px;align-items:center;flex-wrap:wrap'
			});

			if (st.running) {
				btns.appendChild(E('input', {
					'type': 'button',
					'class': 'cbi-button cbi-button-remove',
					'value': 'Stop',
					'click': doServiceAction('stop')
				}));
				btns.appendChild(E('input', {
					'type': 'button',
					'class': 'cbi-button cbi-button-reset',
					'value': 'Restart',
					'click': doServiceAction('restart')
				}));
			} else {
				btns.appendChild(E('input', {
					'type': 'button',
					'class': 'cbi-button cbi-button-apply',
					'value': 'Start',
					'click': doServiceAction('start')
				}));
			}

			btns.appendChild(E('span', {
				'style': 'font-size:12px;color:#888;margin-left:8px'
			}, 'Start/Stop controls the running tunnel. "Enable on Boot" below controls auto-start on reboot.'));

			el.appendChild(E('div', { 'class': 'cbi-section' }, [
				E('h3', { 'style': 'margin-top:0' }, 'Status'),
				tbl,
				btns
			]));

			el.appendChild(routerDashboard(st.version));

			// --- Connection Test Section ---
			var testSection = E('div', { 'class': 'cbi-section' }, [
				E('h3', { 'style': 'margin-top:0' }, 'Connection Test'),
				E('p', { 'style': 'margin:4px 0 10px 0;color:#666;font-size:13px' },
					'Test if the tunnel can reach external services through the SOCKS5 proxy.')
			]);

			var testHosts = ['google.com', 'youtube.com', 'github.com', 'telegram.org'];
			var testRow = E('div', {
				'style': 'display:flex;gap:10px;align-items:center;flex-wrap:wrap'
			});

			testHosts.forEach(function(host) {
				var wrapper = E('div', {
					'style': 'display:flex;align-items:center;gap:6px'
				});

				var btn = E('input', {
					'type': 'button',
					'class': 'cbi-button cbi-button-apply',
					'value': host,
					'click': doTestConnection(host)
				});

				var result = E('span', {
					'id': 'test-result-' + host,
					'style': 'font-size:13px;color:#888;min-width:100px'
				}, '');

				wrapper.appendChild(btn);
				wrapper.appendChild(result);
				testRow.appendChild(wrapper);
			});
			var ipWrapper = E('div', {
				'style': 'display:flex;align-items:center;gap:6px'
			});

			var ipBtn = E('input', {
				'type': 'button',
				'class': 'cbi-button cbi-button-apply',
				'value': 'Check Public IP',
				'click': doCheckIp()
			});

			var ipResult = E('span', {
				'id': 'test-result-ip',
				'style': 'font-size:13px;color:#888;min-width:140px'
			}, '');

			ipWrapper.appendChild(ipBtn);
			ipWrapper.appendChild(ipResult);
			testRow.appendChild(ipWrapper);

			if (supportsV20 && (st.torMode === 'tunnel' || st.torMode === 'reverse' || st.torMode === 'only')) {
				var torWrapper = E('div', {
					'style': 'display:flex;align-items:center;gap:6px'
				});

				var torBtn = E('input', {
					'type': 'button',
					'class': 'cbi-button cbi-button-apply',
					'value': 'Check Tor IP',
					'click': doCheckTor()
				});

				var torResult = E('span', {
					'id': 'test-result-tor',
					'style': 'font-size:13px;color:#888;min-width:140px'
				}, '');

				torWrapper.appendChild(torBtn);
				torWrapper.appendChild(torResult);
				testRow.appendChild(torWrapper);
			}

			if (supportsV21 && (st.psiphonMode === 'tunnel' || st.psiphonMode === 'reverse' || st.psiphonMode === 'only')) {
				var psiWrapper = E('div', {
					'style': 'display:flex;align-items:center;gap:6px'
				});

				var psiBtn = E('input', {
					'type': 'button',
					'class': 'cbi-button cbi-button-apply',
					'value': 'Check Psiphon IP',
					'click': doCheckPsiphon()
				});

				var psiResult = E('span', {
					'id': 'test-result-psiphon',
					'style': 'font-size:13px;color:#888;min-width:140px'
				}, '');

				psiWrapper.appendChild(psiBtn);
				psiWrapper.appendChild(psiResult);
				testRow.appendChild(psiWrapper);
			}

			testSection.appendChild(testRow);
			el.appendChild(testSection);
			// --- Live Logs Section ---
			var logSection = E('div', { 'class': 'cbi-section' }, [
				E('h3', { 'style': 'margin-top:0' }, 'Live Logs'),
				E('p', { 'style': 'margin:4px 0 10px 0;color:#666;font-size:13px' },
					'Clear hides displayed entries until you reload this page. System logs are unchanged.')
			]);

			var logContent = E('pre', {
				'id': 'aether-log-content',
				'style': 'background:#1a1a2e;color:#e0e0e0;padding:12px;border-radius:6px;max-height:400px;overflow-y:auto;font-size:12px;line-height:1.5;white-space:pre-wrap;word-break:break-all;margin:0'
			}, st.logs || '(no logs)');

			// Auto-scroll toggle
			var autoScroll = true;
			var autoScrollLabel = E('label', {
				'style': 'font-size:13px;color:#666;display:flex;align-items:center;gap:6px;cursor:pointer'
			});
			var autoScrollCheckbox = E('input', {
				'type': 'checkbox',
				'checked': true,
				'style': 'margin:0',
				'click': function() { autoScroll = autoScrollCheckbox.checked; }
			});
			autoScrollLabel.appendChild(autoScrollCheckbox);
			autoScrollLabel.appendChild(document.createTextNode('Auto-scroll'));

			// Pause/resume button
			var isPaused = false;
			var pauseBtn = E('input', {
				'type': 'button',
				'class': 'cbi-button cbi-button-reset',
				'value': 'Pause',
				'click': function() {
					isPaused = !isPaused;
					pauseBtn.value = isPaused ? 'Resume' : 'Pause';
					pauseBtn.className = isPaused ? 'cbi-button cbi-button-apply' : 'cbi-button cbi-button-reset';
					if (!isPaused) {
						fetchLatestLogs();
					}
				}
			});

			// Keep the polling position independent of the visible log.
			function logLines(text) {
				return text.split('\n').filter(function(line) { return line.trim() !== ''; });
			}
			var previousLogs = logLines(st.logs || '');

			// Clear button
			var clearBtn = E('input', {
				'type': 'button',
				'class': 'cbi-button',
				'value': 'Clear',
				'click': function() {
					logContent.textContent = '';
				}
			});

			var logControls = E('div', {
				'style': 'display:flex;justify-content:space-between;align-items:center;margin-bottom:8px;gap:8px'
			}, [ autoScrollLabel, E('div', { 'style': 'display:flex;gap:6px' }, [ pauseBtn, clearBtn ]) ]);

			logSection.appendChild(logControls);
			logSection.appendChild(logContent);
			el.appendChild(logSection);

			// --- Real live log streaming ---
			var logPollTimer = null, logPending = false;

			function fetchLatestLogs() {
				if (isPaused || document.hidden || logPending) return;
				logPending = true;
				callFileExec('logread', [ '-e', 'aether', '-l', '50' ]).then(function(r) {
					var logs = (r && r.stdout) ? r.stdout : '';
					if (!logs) return;

					// Match the longest overlap so repeated messages are counted.
					var rows = logLines(logs);
					var overlap = Math.min(previousLogs.length, rows.length);
					for (; overlap > 0; overlap--) {
						var offset = previousLogs.length - overlap;
						var i = 0;
						while (i < overlap && previousLogs[offset + i] === rows[i]) i++;
						if (i === overlap) break;
					}
					previousLogs = rows;
					if (overlap === rows.length) return;
					var visible = overlap && logContent.textContent !== '(no logs)' ? logContent.textContent : '';
					if (visible && visible.slice(-1) !== '\n') visible += '\n';
					logContent.textContent = visible + rows.slice(overlap).join('\n') + '\n';

					/* Trim to last 500 lines */
					var allLines = logContent.textContent.split('\n');
					if (allLines.length > 500) {
						logContent.textContent = allLines.slice(-500).join('\n');
					}

					if (autoScroll) {
						logContent.scrollTop = logContent.scrollHeight;
					}
				}).catch(function() {}).then(function() { logPending = false; });
			}

			// Poll every 2 seconds for new logs
			logPollTimer = setInterval(fetchLatestLogs, 2000);

			// Clean up timer when leaving the page
			window.addEventListener('beforeunload', function() {
				if (logPollTimer) clearInterval(logPollTimer);
			});

			el.appendChild(E('hr', {
				'style': 'margin:12px 0;border:none;border-top:1px solid #ddd'
			}));

			var m = new form.Map('aether', '',
				'Configure Aether tunnel settings below. Click "Save & Apply" to persist changes.');
			var s, o;

			s = m.section(form.NamedSection, 'main', 'aether', 'Basic Settings');
			s.anonymous = true;

			o = s.option(form.Flag, 'enabled', 'Enable on Boot',
				'Auto-start Aether when the router boots');
			o.default = '0';
			o.rmempty = false;
			o.write = function(section_id, value) {
				uci.set('aether', section_id, 'enabled', value);
				return callRCInit('aether', value === '1' ? 'enable' : 'disable');
			};

			if (supportsV24) {
				// Use the existing controls as the only source of truth. No hidden
				// route flag can override a later change to an individual option.
				o = s.option(form.DummyValue, '_reverse_routes', 'Quick routes',
					'Choose the first hop and WARP exit. WireGuard needs a MASQUE HTTP/2 hop because both carriers are TCP-only. A preset switches off the other carrier. Save & Apply to activate.');
				o.depends('command_mode', 'generated');
				o.renderWidget = function() {
					var result = E('div', { role: 'status' });
					var box = E('div', { style: 'display:flex;gap:6px;flex-wrap:wrap' });
					function control(key) {
						var entry = m.lookupOption(key, 'main');
						return entry && entry[0].getUIElement('main');
					}
					function choose(first, wireguard) {
						var helper = control('handshake_via'), upstream = control('upstream_proxy');
						if ((helper && helper.getValue()) || (upstream && upstream.getValue())) {
							result.textContent = 'Clear Handshake Via and Upstream Proxy first. No settings changed.';
							return;
						}
						var values = { protocol: wireguard ? 'gool' : 'masque', http2_mode: '1',
							tor_mode: first === 'Tor' ? 'reverse' : 'off',
							psiphon_mode: first === 'Psiphon' ? 'reverse' : 'off' };
						if (wireguard) values.gool_mode = 'modern';
						var keys = Object.keys(values);
						if (!keys.every(control)) {
							result.textContent = 'Cannot find route controls. Reload the page.';
							return;
						}
						keys.forEach(function(key) { control(key).setValue(values[key]); });
						protocolOpt.onchange(null, 'main', values.protocol);
						m.checkDepends();
						keys.forEach(function(key) { control(key).triggerValidation(); });
						result.textContent = 'Preset applied to the form. Review settings below, then Save & Apply.';
					}
					['Tor', 'Psiphon'].forEach(function(first) {
						[false, true].forEach(function(wireguard) {
							box.appendChild(E('button', {
								type: 'button', 'class': 'cbi-button cbi-button-action',
								click: function() { choose(first, wireguard); }
							}, first + ' → MASQUE (H2)' + (wireguard ? ' → WARP (WireGuard)' : '')));
						});
					});
					return E('div', {}, [box, result]);
				};
			}
			o = s.option(form.ListValue, 'protocol', 'Protocol');
			o.value('masque', 'MASQUE (recommended)');
			o.value('wg', 'WireGuard');
			o.value('gool', 'WARP-in-WARP (gool)');
			if (supportsV20)
				o.value('mim', 'MASQUE-in-MASQUE');
			o.default = 'masque';
			var protocolOpt = o;
			var masqueOptionOpts = [];
			var goolModeOpt = null;

			/* Effective profile/option family for the values currently on screen. */
			function currentEffectiveProto(section_id) {
				var proto = 'masque', mode = 'modern';
				try {
					proto = protocolOpt.formvalue(section_id) || protocolOpt.cfgvalue(section_id) || 'masque';
				}
				catch (e) {
					proto = uci.get('aether', section_id, 'protocol') || 'masque';
				}
				try {
					if (goolModeOpt)
						mode = goolModeOpt.formvalue(section_id) || goolModeOpt.cfgvalue(section_id) || 'modern';
				}
				catch (e) {
					mode = uci.get('aether', section_id, 'gool_mode') || 'modern';
				}
				return aetherEffectiveProto(proto, mode, supportsV23);
			}

			function validateCarrier(section, value) {
				var map = this.map;
				function field(name, fallback) {
					var opt = (map.lookupOption(name, section) || [])[0];
					return opt && opt.formvalue(section) || fallback;
				}
				if (field('command_mode', 'generated') === 'manual')
					return true;
				if (supportsV25 && value === 'reverse' && field('handshake_via', ''))
					return 'Clear Handshake Via before choosing reverse mode.';
				return aetherCheckCarriers(this.option === 'tor_mode' ? value : field('tor_mode', 'off'),
					this.option === 'psiphon_mode' ? value : field('psiphon_mode', 'off'), currentEffectiveProto(section));
			}

			function advancedValues(section, fields, carrier) {
				fields.forEach(function(spec) {
					var opt = carrier === 'tor_mode' ? section.taboption('tor_advanced', form.Value, spec[0], spec[1], spec[2] || '') :
						section.option(form.Value, spec[0], spec[1], spec[2] || '');
					opt.rmempty = true;
					opt.retain = true;
					if (carrier)
						opt.depends(carrier, /^(tunnel|reverse|only)$/);
				});
			}

			if (supportsV23) {
				o = s.option(form.ListValue, 'gool_mode', 'gool Flavor',
					'Modern gool (default since core v2.3) runs WireGuard inside a MASQUE tunnel and supports the MASQUE options and reverse Tor/Psiphon. Classic gool is the older WireGuard-inside-WireGuard transport and uses the dual-hop settings below.');
				o.value('modern', 'Modern (WireGuard inside MASQUE)');
				o.value('classic', 'Classic (WireGuard inside WireGuard)');
				o.default = 'modern';
				o.depends('protocol', 'gool');
				goolModeOpt = o;

				o = s.option(form.Value, 'gool_peer', 'gool MASQUE Hop',
					'Optional ip:port of the WireGuard endpoint modern gool dials inside the tunnel. Leave empty to auto-select.');
				o.datatype = 'ipaddrport(1)';
				o.rmempty = true;
				o.depends({ protocol: 'gool', gool_mode: 'modern' });
			}

			if (supportsV25) {
				o = s.option(form.Value, 'nat64', 'gool NAT64',
					'Auto tries gateways allowed by Exit Location, then falls back to direct. Handshake Via bypasses automatic NAT64. Use off, NL,GB,FI,US or IPv6 /96 prefixes.');
				o.placeholder = 'auto';
				o.retain = true;
				o.depends({ protocol: 'gool', gool_mode: 'modern', command_mode: 'generated' });
				o.validate = function(section_id, value) {
					return aetherCheckNat64(value, function(ip) { return validation.parseIPv6(ip); });
				};
			}

			o = s.option(form.Value, 'socks_listen', 'SOCKS5 Listen Address');
			o.default = '0.0.0.0:1819';
			o.datatype = 'ipaddrport(1)';
			o.validate = function(section_id, value) {
				return Number(value.split(':').pop()) > 0 || 'Use a port between 1 and 65535';
			};
			o.rmempty = false;

			if (supportsV16) {
				o = s.option(form.Value, 'http_proxy', 'HTTP CONNECT Proxy',
					'WARP HTTP CONNECT listener. In only mode use Tor HTTP or Psiphon HTTP instead.');
				o.datatype = 'ipaddrport(1)';
				o.rmempty = true;
			}

			if (supportsV17) {
				o = s.option(form.Value, 'upstream_proxy', 'Upstream Proxy',
					'Dial out through another proxy before reaching Cloudflare ' +
					'(requires core v1.7+). Accepts socks5://[user:pass@]host:port, ' +
					'http://host:port or bare host:port. A SOCKS5 upstream carries all ' +
					'transports; an HTTP CONNECT upstream requires HTTP/2 mode.' +
					(supportsV24 ? ' Core v2.4 exits when the upstream cannot be dialled, so an invalid value is rejected here.' : ''));
				o.rmempty = true;
				o.password = true;
				o.validate = function(section_id, value) {
					var m;
					if (!value)
						return true;
					m = String(value).match(/^(?:(socks5h?|http|https):\/\/)?(?:[^@\/]*@)?(\[[0-9A-Fa-f:.]+\]|[^:\/\[\]@\s]+):(\d{1,5})(?:\/.*)?$/);
					if (!m || Number(m[3]) < 1 || Number(m[3]) > 65535)
						return 'Use [socks5|socks5h|http://][user:pass@]host:port';
					if (m[1] === 'https' && /@/.test(String(value)))
						return 'An https upstream cannot carry credentials';
					return true;
				};
			}

			if (!supportsV16) {
				el.appendChild(E('div', { 'class': 'alert-message warning' },
					'Aether v1.5 compatibility mode: HTTP CONNECT proxy, MASQUE startup deadline, and core log-level controls require core v1.6.0 or newer.'));
			} else if (!supportsV17) {
				el.appendChild(E('div', { 'class': 'alert-message warning' },
					'Aether v1.6 compatibility mode: upstream proxy chaining requires core v1.7.0 or newer.'));
			}
			if (supportsV20 && !supportsV21) {
				el.appendChild(E('div', { 'class': 'alert-message notice' },
					'Aether Core v2.0.0 compatibility mode: MASQUE-in-MASQUE, QUIC v2 controls, and Tor are available.'));
			}
			if (supportsV21 && !supportsV23) {
				el.appendChild(E('div', { 'class': 'alert-message notice' },
					'Aether Core v2.1.0 compatibility mode: exit-country filtering, Psiphon, Tor relays/HTTP, and stats logging are available. Core v2.3 adds modern gool and register; v2.4 adds SNI, API and TLS controls.'));
			}
			if (supportsV23 && !supportsV24) {
				el.appendChild(E('div', { 'class': 'alert-message notice' },
					'Aether Core v2.3 compatibility mode: modern gool (WireGuard inside MASQUE), reverse Tor/Psiphon over modern gool, ECH resolver and certificate-pinning controls are available. MASQUE SNI, WARP API and TLS fingerprint options need core v2.4.'));
			}
			if (supportsV24) {
				el.appendChild(E('div', { 'class': 'alert-message notice' },
					(supportsV25 ? 'Core v2.5 supports HTTP/3 handshake helpers, opener selection, gool NAT64 and SNI lists. In manual mode --protocol warp selects WireGuard.' :
						'Core v2.4 supports MASQUE SNI, WARP API settings and TLS tuning.') +
					' Listeners queue clients until the tunnel validates. Use a proxy request to test connectivity.'));
			}
			if (!supportsV18) {
				el.appendChild(E('div', { 'class': 'alert-message warning' },
					'Aether v1.7 compatibility mode: the performance profile requires core v1.8.0 or newer.'));
			} else if (!supportsV19) {
				el.appendChild(E('div', { 'class': 'alert-message warning' },
					'Aether v1.8 compatibility mode: dual-hop gool endpoints require core v1.9.0 or newer.'));
			}

			s = m.section(form.NamedSection, 'main', 'aether', 'Network');

			o = s.option(form.ListValue, 'scan_mode', 'Scan Mode',
				'turbo=fastest, balanced=default, thorough=best quality, verified=quietest scan (core v2.4; stealth is its older name), ironclad=real tunnel test');
			o.value('turbo', 'Turbo');
			o.value('balanced', 'Balanced (default)');
			o.value('thorough', 'Thorough');
			if (supportsV24)
				o.value('verified', 'Verified (quiet, v2.4)');
			o.value('stealth', 'Stealth');
			o.value('ironclad', 'Ironclad (real tunnel test)');
			o.default = 'balanced';

			o = s.option(form.ListValue, 'ip_version', 'IP Version');
			o.value('ipv4', 'IPv4 only');
			o.value('ipv6', 'IPv6 only');
			o.value('both', 'Both');
			o.default = 'ipv4';

			o = s.option(form.Value, 'peer', 'Force Peer',
				'ip:port, or leave empty for auto-scan');
			o.rmempty = true;

			if (supportsV21) {
				o = s.option(form.Value, 'exit_loc', 'Exit Location Policy',
					'Refuse a finished tunnel whose Cloudflare loc is unwanted before SOCKS opens, and recheck every minute. !IR,AZ,RU blocks those countries; DE,SE allows only those. off disables the check (empty is stored as off).');
				o.placeholder = '!IR';
				o.rmempty = true;
				o.validate = function(section_id, value) {
					var v = String(value == null ? '' : value).replace(/\s+/g, '').toUpperCase();

					if (v === '' || v === 'OFF' || v === 'AUTO')
						return true;

					var body = v.replace(/^[!=]+/, '');

					if (!body)
						return 'Use !IR,AZ,RU (deny) or DE,SE (allow), or off';

					var toks = body.split(','), i;

					for (i = 0; i < toks.length; i++) {
						if (toks[i] !== '' && !/^[A-Z]{2}$/.test(toks[i]))
							return 'Invalid country code "' + toks[i] + '": use two letters, e.g. !IR,AZ';
					}

					return true;
				};

				o = s.option(form.Value, 'exit_loc_secs', 'Exit Recheck Interval (s)',
					'How often to re-read the exit country after SOCKS is open (default 60).');
				o.default = '60';
				o.datatype = 'min(1)';
				o.rmempty = true;
			}

			s = m.section(form.NamedSection, 'main', 'aether', 'Obfuscation');

			o = s.option(form.ListValue, 'obfuscation_profile', 'Profile',
				'Choices change with Protocol (MASQUE vs WireGuard/gool). Core v2.1.0 implements firewall and gfw for real; earlier cores fell through to balanced.');
			o.rmempty = false;
			o.value('firewall', 'Firewall (recommended)');
			o.value('gfw', 'GFW');
			o.value('off', 'Off');
			o.value('balanced', 'Balanced (recommended)');
			o.value('aggressive', 'Aggressive');
			o.value('light', 'Light');
			o.default = 'firewall';
			var profileOpt = o;
			o.cfgvalue = function(section_id) {
				var proto = aetherEffectiveProto(uci.get('aether', section_id, 'protocol') || 'masque',
					uci.get('aether', section_id, 'gool_mode') || 'modern', supportsV23);
				var v = uci.get('aether', section_id, 'obfuscation_profile');
				var labels = aetherProfileLabels(proto);
				if (!v || !labels.hasOwnProperty(v))
					return aetherProfileDefault(proto);
				return v;
			};
			o.renderWidget = function(section_id, option_index, cfgvalue) {
				var proto = currentEffectiveProto(section_id);
				var labels = aetherProfileLabels(proto);
				var keys = Object.keys(labels);
				this.keylist = keys.slice();
				this.vallist = keys.map(function(k) { return labels[k]; });
				if (cfgvalue == null || !labels.hasOwnProperty(cfgvalue))
					cfgvalue = aetherProfileDefault(proto);
				return new ui.Select(cfgvalue, labels, {
					id: this.cbid(section_id),
					sort: keys,
					widget: this.widget,
					optional: this.optional,
					validate: (typeof this.getValidator === 'function') ? this.getValidator(section_id) : null,
					disabled: (this.readonly != null) ? this.readonly : this.map.readonly
				}).render();
			};

			protocolOpt.onchange = function(ev, section_id, value) {
				var proto = currentEffectiveProto(section_id);
				aetherSyncProfileChoices(profileOpt, section_id, proto);
				aetherSyncMasqueOptions(masqueOptionOpts, section_id, proto);
			};
			if (goolModeOpt) {
				goolModeOpt.onchange = function(ev, section_id, value) {
					var proto = currentEffectiveProto(section_id);
					aetherSyncProfileChoices(profileOpt, section_id, proto);
					aetherSyncMasqueOptions(masqueOptionOpts, section_id, proto);
				};
			}

			s = m.section(form.NamedSection, 'main', 'aether', 'Zero Trust',
				'Optional Cloudflare Zero Trust enrollment using a headless service token.');

			o = s.option(form.Value, 'team', 'Team Name',
				'The organization subdomain from <team>.cloudflareaccess.com');
			o.rmempty = true;

			o = s.option(form.Value, 'access_id', 'Access Client ID',
				'Service-token client ID created in the Zero Trust dashboard');
			o.rmempty = true;
			o.depends('team', /.+/);

			o = s.option(form.Value, 'access_secret', 'Access Client Secret',
				'Stored in the root-only UCI configuration and never written to service logs');
			o.password = true;
			o.rmempty = true;
			o.depends('team', /.+/);

			o = s.option(form.Value, 'access_token', 'Existing Access Token',
				'Optional existing Zero Trust token. It replaces service-token credentials when set.');
			o.password = true;
			o.rmempty = true;
			o.depends('team', /.+/);

			o = s.option(form.Flag, 'gateway', 'Use Organization Gateway',
				'Opt in to organization filtering and logging for HTTP/HTTPS traffic');
			o.default = '0';
			o.depends('team', /.+/);

			s = m.section(form.NamedSection, 'main', 'aether', 'MASQUE Options');

			if (supportsV20) {
				o = s.option(form.Flag, 'quic_v2', 'Use QUIC v2 Opener',
					'Enabled by default for HTTP/3. Disable only when the v2 opener is incompatible with your network.');
				o.default = '1';
				masqueOptionOpts.push(o);
			}

			if (supportsV19) {
				o = s.option(form.Value, 'ech', 'Encrypted Client Hello (ECH)',
					'Leave empty for the core default. Use auto or paste a base64 ECH configuration.');
				o.rmempty = true;
				masqueOptionOpts.push(o);
			}

			o = s.option(form.Flag, 'http2_mode', 'HTTP/2 Mode',
				'Enable if UDP/QUIC is blocked');
			o.default = '0';
			masqueOptionOpts.push(o);

			if (supportsV25) {
				var h3Options = [];
				o = s.option(form.Value, 'handshake_via', 'Handshake Via',
					'HTTP/3 over IPv4 only. Use a Psiphon region or a proxy URL for the initial handshake. Clear before enabling HTTP/2 or reverse modes. A proxy URL conflicts with Upstream Proxy.');
				o.password = true;
				o.validate = function(section_id, value) {
					if (value === 'private' && uci.get('aether', section_id, 'handshake_via') !== 'private')
						return 'Configure a private proxy with aether-ctl set handshake_via';
					if (value && (value === 'private' || value.indexOf('://') >= 0) && this.map.lookupOption('upstream_proxy', section_id)[0].formvalue(section_id))
						return 'Clear Upstream Proxy before using a handshake proxy';
					return aetherCheckHandshake(value);
				};
				h3Options.push(o);
				o = s.option(form.ListValue, 'opener', 'HTTP/3 Opener', 'Packet sent before the QUIC handshake.');
				o.value('', 'Automatic');
				o.value('stun', 'STUN');
				o.value('quic-v2', 'QUIC v2');
				o.value('off', 'Off');
				h3Options.push(o);
				h3Options.forEach(function(opt) {
					opt.retain = true;
					['masque', 'mim', 'gool'].forEach(function(proto) {
						var dep = { protocol: proto, command_mode: 'generated', http2_mode: '0',
							tor_mode: /^(off|tunnel)$/, psiphon_mode: /^(off|tunnel)$/ };
						if (proto === 'gool')
							dep.gool_mode = 'modern';
						opt.depends(dep);
					});
				});
			}

			o = s.option(form.Value, 'h2_peer', 'H2 Peer',
				'Manual destination for h2 mode (ip:port), leave empty for auto');
			o.rmempty = true;
			masqueOptionOpts.push(o);

			if (supportsV23) {
				o = s.option(form.Value, 'ech_dns', 'ECH Resolver',
					'Resolver used to fetch the ECH configuration, as a URL: udp://1.1.1.1:53, tcp://1.1.1.1:53 or https://1.1.1.1/dns-query. A bare IP makes the core stop. Only used when ECH is set; leave empty for the core default.');
				o.rmempty = true;
				o.validate = function(section_id, value) {
					if (!value)
						return true;
					return /^(udp|tcp|https):\/\/\S+$/.test(value) ? true : 'Use udp://host[:port], tcp://host[:port] or https://host/path';
				};
				masqueOptionOpts.push(o);

				o = s.option(form.Value, 'ech_domain', 'ECH Domain',
					'Domain whose ECH configuration is looked up. Leave empty for the core default.');
				o.rmempty = true;
				o.validate = function(section_id, value) { return aetherCheckDomain(value); };
				masqueOptionOpts.push(o);
			}

			if (supportsV24) {
				o = s.option(form.Value, 'masque_sni', 'MASQUE SNI',
					supportsV25 ? 'Use auto or comma-separated DNS names. The core selects a name per handshake.' : 'One DNS name. Lists require core v2.5.');
				o.rmempty = true;
				o.validate = function(section_id, value) {
					if (!supportsV25 && value === uci.get('aether', section_id, 'masque_sni'))
						return true;
					if (!value || !supportsV25)
						return aetherCheckDomain(value);
					return value === 'auto' || value.split(',').every(function(name) {
						return name && aetherCheckDomain(name) === true;
					}) || 'Use auto or comma-separated DNS names';
				};
				masqueOptionOpts.push(o);
			}

			o = s.option(form.Flag, 'fragment_tls', 'TLS Fragmentation',
				supportsV24 ? 'Fragment the ClientHello. Core v2.4 also fragments the WARP API calls on every transport. Shown here for MASQUE; it also applies to WireGuard and classic gool on v2.4.' :
					'Fragment ClientHello (HTTP/2 only)');
			o.default = '0';
			masqueOptionOpts.push(o);

			o = s.option(form.Value, 'fragment_size', 'Fragment Size',
				'Bytes per fragment (core default 8-16).');
			o.default = '8-16';
			masqueOptionOpts.push(o);

			o = s.option(form.Value, 'fragment_delay', 'Fragment Delay (ms)');
			o.default = '2-10';
			masqueOptionOpts.push(o);

			if (supportsV23) {
				s = m.section(form.NamedSection, 'main', 'aether', 'Security');
				o = s.option(form.ListValue, 'tls_verify', 'Gateway Certificate Pinning',
					'Core v2.4 pins the gateway certificate by default when a Zero Trust team is set. Disable only to debug a TLS-intercepting network; it is passed to the core through the environment, never as a flag.');
				o.value('', 'Core default');
				o.value('1', 'Always verify');
				o.value('0', 'Disable verification');
				o.default = '';
				o.rmempty = true;
			}

			if (supportsV24) {
				s = m.section(form.NamedSection, 'main', 'aether', 'WARP API and TLS (Core v2.4)',
					'Where registration calls go and how the TLS ClientHello looks. Leave everything empty to keep the core defaults. Core v2.4 exits on a value it cannot parse, so each field is checked here before it is saved.');
				o = s.option(form.Value, 'api_address', 'API Address',
					'ip, name, ip:port or [ipv6]:port to reach the WARP API through instead of the default fallback chain.');
				o.rmempty = true;
				o.validate = function(section_id, value) {
					if (!value)
						return true;
					return aetherCheckApiAddress(value);
				};
				o = s.option(form.Value, 'api_host', 'API Host Header', 'Overrides the HTTP Host header of API calls.');
				o.rmempty = true;
				o.validate = function(section_id, value) { return aetherCheckDomain(value); };
				o = s.option(form.Value, 'api_sni', 'API SNI', 'Overrides the TLS server name of API calls.');
				o.rmempty = true;
				o.validate = function(section_id, value) { return aetherCheckDomain(value); };

				[ ['tls_ciphers', 'TLS Ciphers', 'ciphers', 'BoringSSL cipher names separated by ":", e.g. ECDHE-ECDSA-AES128-GCM-SHA256:ECDHE-RSA-AES128-GCM-SHA256'],
				  ['tls13_ciphers', 'TLS 1.3 Ciphers', 'ciphers', 'TLS 1.3 suite names separated by ":", e.g. TLS_AES_128_GCM_SHA256:TLS_CHACHA20_POLY1305_SHA256'],
				  ['tls_groups', 'TLS Groups', 'groups', 'TLS groups in order, separated by ":", e.g. P-256:X25519:P-384'],
				  ['tls_key_shares', 'TLS Key Shares', 'groups', 'Groups that get a key share, separated by ":" (each one must be in TLS Groups)'],
				  ['tls_sigalgs', 'TLS Signature Algorithms', 'sigalgs', 'BoringSSL signature algorithm names separated by ":", e.g. ecdsa_secp256r1_sha256:rsa_pss_rsae_sha256'],
				  ['tls_cert_compression', 'TLS Certificate Compression', 'compression', 'zlib, brotli and/or zstd separated by ":", e.g. brotli:zlib'],
				  ['tls_trust_anchors', 'TLS Trust Anchors', 'trustanchors', 'Trust anchor IDs in dotted decimal, separated by ":", e.g. 11129.9.1:11129.9.4'] ].forEach(function(p) {
					var opt = s.option(form.Value, p[0], p[1], p[3] + '. Empty keeps the core default.');
					opt.rmempty = true;
					opt.validate = function(section_id, value) {
						if (!value)
							return true;
						return aetherCheckTlsList(value, p[2]);
					};
				});

				o = s.option(form.ListValue, 'tls_alps', 'TLS ALPS',
					'Offer ALPS for h2 and h3 under the codepoint Chrome sends now (new) or sent before (old).');
				o.value('', 'Core default (none)');
				o.value('new', 'New (0x44cd)');
				o.value('old', 'Old (0x4469, Chrome 120)');
				o.default = '';
				o.rmempty = true;

				o = s.option(form.Value, 'tls_server_padding', 'TLS Server Padding',
					'Bytes of padding asked of the server, 0-65535 (Chrome asks 6000). Empty keeps the core default.');
				o.rmempty = true;
				o.validate = function(section_id, value) {
					if (!value)
						return true;
					return aetherCheckTlsPadding(value);
				};

				[ ['disable_grease', 'Disable GREASE'], ['enable_grease_sigalgs', 'Enable GREASE Signature Algorithms'],
				  ['enable_ech_grease', 'Enable ECH GREASE'], ['disable_ocsp_stapling', 'Disable OCSP Stapling'],
				  ['disable_sct', 'Disable SCT'], ['disable_session_ticket', 'Disable Session Tickets'],
				  ['disable_extension_permutation', 'Disable Extension Permutation'] ].forEach(function(p) {
					var opt = s.option(form.Flag, p[0], p[1]);
					opt.default = '0';
				});
			}

			s = m.section(form.NamedSection, 'main', 'aether', 'Advanced');

			if (supportsV16) {
				o = s.option(form.ListValue, 'log_level', 'Log Level');
				o.value('error', 'Error');
				o.value('warn', 'Warning');
				o.value('info', 'Info');
				o.value('debug', 'Debug');
				o.value('trace', 'Trace');
				o.default = 'info';
			}

			o = s.option(form.Value, 'keepalive', 'Keepalive (s)');
			o.default = '5';
			o.datatype = 'min(1)';
			o.depends('protocol', 'wg');
			o.depends('protocol', 'gool');

			o = s.option(form.Value, 'reconnect_secs', 'Reconnect Delay (s)',
				'Delay before auto-reconnect after tunnel drops');
			o.default = '2';
			o.datatype = 'min(1)';
			if (!supportsV16)
				o.depends('protocol', 'masque');

			o = s.option(form.Value, 'validate_secs', 'Validation Timeout (s)',
				'Seconds to wait for data-plane probe before giving up on a gateway');
			o.default = '10';
			o.datatype = 'min(1)';
			if (!supportsV16)
				o.depends('protocol', 'masque');

			if (supportsV16) {
				o = s.option(form.Value, 'startup_secs', 'MASQUE Startup Deadline (s)',
					'Maximum total time for MASQUE connection and first data validation.');
				o.default = '30';
				o.datatype = 'min(1)';
				o.depends('protocol', 'masque');
				o.depends('protocol', 'mim');
				if (supportsV23)
					o.depends({ protocol: 'gool', gool_mode: 'modern' });
			}

			o = s.option(form.Flag, 'quick_reconnect', 'Quick Reconnect',
				'Re-verify the last known-good gateway first, then scan if it is unavailable');
			o.default = '1';

			o = s.option(form.Flag, 'no_data_check', 'Skip Data Validation',
				'Trust gateway after handshake only (faster but less reliable)');
			o.default = '0';

			o = s.option(form.Flag, 'no_profile_retry', 'Disable Profile Retry',
				'Do not retry alternate noise profiles after a WireGuard or gool scan failure.');
			o.default = '0';
			o.depends('protocol', 'wg');
			o.depends('protocol', 'gool');

			o = s.option(form.Value, 'config_path', 'Config Path');
			o.default = '/etc/aether/aether.toml';
			o.readonly = true;

			o = s.option(form.Flag, 'dashboard', 'Dashboard sampling', 'Sample every 15 seconds in RAM. Enable Stats for traffic.');
			o = s.option(form.Flag, 'auto_exit', 'Check exits automatically', 'Uses external IP services via the proxy after reconnection and every five minutes. Requires curl.');
			o.depends('dashboard', '1');
			o = s.option(form.Flag, 'update_notice', 'Daily GitHub version check');
			o.depends('dashboard', '1');

			o = s.option(form.Flag, 'watchdog_enabled', 'Data-plane Watchdog',
				'Recover a stuck tunnel after repeated end-to-end SOCKS5 probe failures (requires curl)');
			o.default = '1';

			o = s.option(form.Flag, 'watchdog_wait_ready', 'Wait for WARP Connection',
				'Read core logs and start the grace period after the full tunnel connects. Registration never counts as a failure. With no readiness log, a successful SOCKS request confirms the connection. Disable to start the timer at process launch.');
			o.default = '1';
			o.rmempty = false;
			o.depends('watchdog_enabled', '1');

			o = s.option(form.Value, 'watchdog_interval', 'Watchdog Interval (s)');
			o.default = '60';
			o.datatype = 'min(30)';
			o.depends('watchdog_enabled', '1');

			o = s.option(form.Value, 'watchdog_failures', 'Failures Before Recovery');
			o.default = '3';
			o.datatype = 'range(2,10)';
			o.depends('watchdog_enabled', '1');

			if (supportsV21) {
				o = s.option(form.Flag, 'stats', 'Log Traffic Stats',
					'Write bytes up/down and uptime to syslog (logread -e aether). Off by default.');
				o.default = '0';

				o = s.option(form.Value, 'stats_secs', 'Stats Interval (s)',
					'How often to log the stats line (default 60).');
				o.default = '60';
				o.datatype = 'min(1)';
				o.depends('stats', '1');
			}

			if (supportsV18) {
				o = s.option(form.ListValue, 'perf_profile', 'Performance Profile',
					'Core resource profile.');
				o.value('low', 'Low');
				o.value('medium', 'Medium');
				o.value('high', 'High');
				o.default = 'low';
				o.rmempty = false;
			}

			if (supportsV19) {
				o = s.option(form.Value, 'wiw_outer', 'gool Outer Hop',
					'Outer WARP-in-WARP endpoint (ip:port), the one your network sees. Classic gool only; leave empty to auto-scan.');
				o.datatype = 'ipaddrport(1)';
				o.rmempty = true;
				if (supportsV23)
					o.depends({ protocol: 'gool', gool_mode: 'classic' });
				else
					o.depends('protocol', 'gool');

				o = s.option(form.Value, 'wiw_inner', 'gool Inner Hop',
					'Inner WARP-in-WARP endpoint (ip:port). Classic gool only; leave empty to auto-scan.');
				o.datatype = 'ipaddrport(1)';
				o.rmempty = true;
				if (supportsV23)
					o.depends({ protocol: 'gool', gool_mode: 'classic' });
				else
					o.depends('protocol', 'gool');
			}

			if (supportsV20) {
				o = s.option(form.Value, 'mim_outer', 'MIM Outer Hop',
					'Outer MASQUE-in-MASQUE endpoint (ip:port). Leave empty to auto-scan.');
				o.datatype = 'ipaddrport(1)';
				o.rmempty = true;
				o.depends('protocol', 'mim');

				o = s.option(form.Value, 'mim_inner', 'MIM Inner Hop',
					'Inner MASQUE-in-MASQUE endpoint (ip:port). Leave empty to auto-select.');
				o.datatype = 'ipaddrport(1)';
				o.rmempty = true;
				o.depends('protocol', 'mim');

				o = s.option(form.Value, 'mim_peers', 'MIM Peers',
					'Optional outer[,inner] ip:port endpoint pair. Leave empty to auto-scan.');
				o.rmempty = true;
				o.depends('protocol', 'mim');

				s = m.section(form.NamedSection, 'main', 'aether', 'Tor (Core v2)');
				var torSection = s;
				['Dashboard', 'Connection', 'Bridges', 'Smart Connect', 'Advanced', 'Diagnostics'].forEach(function(name) {
					torSection.tab('tor_' + name.toLowerCase().replace(' ', '_'), 'Tor ' + name);
				});
				var torStatus = E('div'), torBar = E('progress', { max: 100, style: 'width:100%' });
				var torReport = E('pre'), torLog = E('pre', {style: 'max-height:22em;overflow:auto;white-space:pre-wrap;overflow-wrap:anywhere'});
				var torFilter = E('select', {}, ['All', 'Warnings', 'Errors', 'Activity'].map(function(label) {
					return E('option', {value: label}, label);
				}));
				var torPID, torLast = '', torBusy = false, torRows = [];
				function drawTorLog() {
					torLog.textContent = torRows.filter(function(line) {
						var type = /\bERROR\b|failed:/i.test(line) ? 'Errors' : /\bWARN\b|warning/i.test(line) ? 'Warnings' : 'Activity';
						return torFilter.value === 'All' || type === torFilter.value;
					}).join('\n');
				}
				torFilter.onchange = drawTorLog;
				function showTor(pid, logs, command) {
					var snap = torSnapshot(logs, pid, Date.now());
					if (pid !== torPID) { torReport.textContent = ''; torLast = ''; }
					torPID = pid;
					var active = Array.isArray(command) ? command.some(function(arg) { return /^--tor(?:-reverse|-only)?$/.test(arg); }) : st.torMode !== 'off';
					torStatus.textContent = pid && !active ? 'Disabled' : snap.state + (snap.pct == null ? '' : ' · ' + snap.pct + '%');
					torBar.hidden = !active || snap.pct == null;
					torBar.value = snap.pct || 0;
					var start = torLast ? snap.lines.lastIndexOf(torLast) + 1 : 0;
					torRows = snap.lines.slice(start).slice(-60);
					drawTorLog();
				}
				showTor(st.pid, st.logs, st.command);
				var torTimer = setInterval(function() {
					if (!el.isConnected) { clearInterval(torTimer); return; }
					if (torBusy || document.hidden || (!torStatus.offsetWidth && !torFilter.offsetWidth)) return;
					torBusy = true;
					Promise.all([callServiceList('aether'), callFileExec('logread', ['-e', 'aether', '-l', '250'])]).then(function(res) {
						var instances = (res[0].aether || {}).instances || {};
						var inst = instances.core || instances.instance1 || {};
						showTor(inst.running && inst.pid, res[1].stdout, inst.command);
					}).catch(function() { torStatus.textContent = 'Status unavailable'; torBar.hidden = true; }).then(function() { torBusy = false; });
				}, 5000);
				window.addEventListener('beforeunload', function() { clearInterval(torTimer); });
				function torRun(label, output, commands, confirmText) {
					return panelAction(label, output, function() {
						var pid = torPID;
						return commands.reduce(function(task, entry) {
							return task.then(function(rows) {
								if (pid !== torPID) throw new Error('Aether restarted. Repeat the check.');
								return callFileExec('/usr/bin/aether-ctl', entry.slice(1)).then(function(r) {
									var output = [r.stdout, r.stderr].filter(Boolean).join(' ').replace(/\x1b\[[0-9;]*m/g, '').trim();
									return r.code ? 'Failed: ' + (output || r.code) : torCountry(output);
								}).catch(function(err) {
									return 'Unavailable: ' + err.message;
								}).then(function(text) {
									rows.push(entry[0] + ' · ' + text);
									output.textContent = rows.join('\n');
									return rows;
								});
							});
						}, Promise.resolve([])).then(function(rows) { return pid === torPID ? rows.join('\n') : 'Process changed'; });
					}, confirmText);
				}
				var exitChecks = [['Tor Project', 'check-tor'], ['Cloudflare exit', 'tor-probe', 'exit']];
				o = s.taboption('tor_dashboard', form.DummyValue, '_tor_live', 'Bootstrap',
					'Uses recent logs for this process. Exit checks may use different circuits. Times include HTTPS.');
				o.renderWidget = function() {
					return E('div', {}, [torStatus, torBar, torRun('Verify Tor exit', torReport, exitChecks),
						torRun('Compare direct IP', torReport, exitChecks.concat([['Router route', 'tor-probe', 'direct']]),
							'Contact Cloudflare outside the Tor proxy? This can disclose your network IP. Router routing rules still apply.'), torReport]);
				};
				o = s.taboption('tor_diagnostics', form.DummyValue, '_tor_tests', 'Network checks',
					'HTTPS uses remote SOCKS resolution. IPv6 tests exit reachability only. These tests cannot certify LAN leak protection.');
				o.renderWidget = function() {
					var result = E('pre', {style: 'white-space:pre-wrap'}), url = E('input', {type: 'url', placeholder: 'https://example.org/'});
					return E('div', {}, [torRun('Run all Tor checks', result, exitChecks.concat([
						['SOCKS5', 'tor-probe', 'socks'], ['Remote DNS', 'tor-probe', 'dns'], ['IPv6 exit', 'tor-probe', 'ipv6'], ['Local paths', 'tor-inspect'], ['Transport', 'tor-companion']
					])), torRun('Compare IPv6 routes', result, [['Tor IPv6 exit', 'tor-probe', 'ipv6'], ['Direct router IPv6', 'tor-probe', 'direct6']],
						'Make a direct IPv6 request to Cloudflare? This may disclose the router IPv6 address and cannot rule out leaks on other devices.'),
						torRun('Speed · 256 KiB', result, [['Download', 'tor-probe', 'speed']]), E('br'), url,
						panelAction('Test URL via Tor', result, function() { return panelCtl(['tor-probe', 'url', url.value.trim()]); }), result]);
				};
				o = s.taboption('tor_diagnostics', form.DummyValue, '_tor_events', 'Tor log', 'Review before sharing. Clearing only affects this view.');
				o.renderWidget = function() {
					return E('div', {}, [torFilter, E('button', {type: 'button', 'class': 'cbi-button', click: function() {
						if (navigator.clipboard) navigator.clipboard.writeText(torLog.textContent).catch(function() { window.prompt('Copy log', torLog.textContent); });
						else window.prompt('Copy log', torLog.textContent);
					}}, 'Copy log'), E('button', {type: 'button', 'class': 'cbi-button', click: function() {
						torLast = torRows[torRows.length - 1] || torLast; torRows = []; drawTorLog();
					}}, 'Clear view'), torLog]);
				};
				if (supportsV24) {
					o = s.taboption('tor_bridges', form.Flag, 'tor_manual', 'Use saved bridge lines',
						'Overrides the external file when enabled. Pluggable transports may dial outside WARP. Saved lines are visible to administrators in UCI and backups.');
					o.default = '0';
					o.retain = true;
					o.depends('tor_mode', /^(tunnel|reverse|only)$/);
					o = s.taboption('tor_bridges', form.TextValue, 'tor_lines', 'Bridge lines',
						'One per line. Duplicate lines and comments are removed on save. Keep sensitive bridges in an external private file instead.');
					o.rows = 5;
					o.rmempty = false;
					o.retain = true;
					o.depends({tor_manual: '1', tor_mode: /^(tunnel|reverse|only)$/});
					o.cfgvalue = function(id) { return [].concat(uci.get('aether', id, this.option) || []).join('\n'); };
					o.write = function(id, value) { return uci.set('aether', id, this.option, torLines(value)); };
					o.validate = function(id, value) {
						try {
							var lines = torLines(value), opt = m.lookupOption('tor_kind', id);
							var kind = opt && opt[0].formvalue(id) || 'all';
							return lines.some(function(line) {
								return kind === 'all' || (kind === 'vanilla' ? line.split(' ')[0].includes(':') : line.startsWith(kind + ' '));
							}) || 'Enter a matching bridge or disable saved lines.';
						} catch (err) { return err.message; }
					};
					['tor_kind', 'tor_priority'].forEach(function(key) {
						var filter = key === 'tor_kind';
						var opt = torSection.taboption('tor_bridges', form.ListValue, key, filter ? 'Use transport' : 'List first',
							filter ? 'Filters the saved lines. Requires a compatible binary for non-plain bridges.' : 'Reorders the file. Arti controls actual dialing order.');
						opt.value(filter ? 'all' : 'none', filter ? 'All saved types' : 'As entered');
						['vanilla', 'obfs4', 'webtunnel', 'snowflake', 'meek_lite'].forEach(function(t) { opt.value(t, t); });
						opt.depends({tor_manual: '1', tor_mode: /^(tunnel|reverse|only)$/});
						opt.retain = true;
					});
					[['direct', 'Direct probe', 75], ['bridge', 'Automatic bridge attempt', 360], ['stall', 'Stalled attempt', 75]].forEach(function(item) {
						var opt = torSection.taboption('tor_smart_connect', form.Value, 'tor_' + item[0] + '_secs', item[1] + ' (seconds)',
							'Only applies when the core uses this fallback stage.');
						opt.datatype = 'range(10,1800)';
						opt.placeholder = String(item[2]);
					});
					o = s.taboption('tor_smart_connect', form.DummyValue, '_tor_memory', 'Automatic fallback',
						'The core remembers successful transport types during automatic attempts. Manual lists bypass automatic discovery. Tor inside WARP may require forcing bridges.');
					o.renderWidget = function() {
						var report = E('pre');
						return E('div', {}, [torRun('Inspect memory, paths and transports', report, [['Tor', 'tor-inspect']]),
							torRun('Forget preference', report, [['Tor', 'tor-forget']], 'Forget the preferred automatic transport while stopped?'), report]);
					};
					o = s.taboption('tor_advanced', form.DummyValue, '_tor_maint', 'Maintenance',
						'Stop Aether before changes. Only the bundled Lyrebird for this exact release can be installed.');
					o.renderWidget = function() {
						var result = E('pre');
						return E('div', {}, [torRun('Verify Lyrebird', result, [['Lyrebird', 'tor-companion']]),
							torRun('Install matching Lyrebird', result, [['Lyrebird', 'tor-repair']], 'Replace the managed Lyrebird binary from the verified Aether archive?'),
							torRun('Clear directory cache', result, [['Tor', 'tor-cache']], 'Clear the default Arti directory database while stopped? State and keys are retained.'), result]);
					};
				}
				o = s.taboption('tor_connection', form.ListValue, 'tor_mode', 'Tor Mode');
				o.validate = validateCarrier;
				o.value('off', 'Off');
				o.value('tunnel', 'Tor through WARP');
				o.value('reverse', supportsV23 ? 'WARP through Tor (MASQUE or modern gool)' : 'WARP through Tor (MASQUE only)');
				o.value('only', 'Tor only (no WARP tunnel)');
				o.default = 'off';

				o = s.taboption('tor_connection', form.Value, 'tor_bind', 'Tor SOCKS5 Listen Address');
				o.retain = true;
				o.default = '127.0.0.1:1820';
				o.datatype = 'ipaddrport(1)';
				o.depends('tor_mode', 'tunnel');
				o.depends('tor_mode', 'reverse');

				if (supportsV24)
					advancedValues(s, [
						['tor_pt', 'Tor transport binary', 'Trusted [name=]/absolute/path. Runs with service privileges.'],
						['tor_pt_dir', 'Tor transport search directory', 'Use a trusted directory only.']
					], 'tor_mode');

				o = s.taboption('tor_advanced', form.Value, 'tor_dir', 'Tor State Directory');
				o.rmempty = true;
				o.retain = true;
				o.depends('tor_mode', /^(tunnel|reverse|only)$/);

				o = s.taboption('tor_bridges', form.ListValue, 'tor_bridges', 'Tor Bridge Policy', 'Off disables all bridge files and saved lines. Auto uses any active manual list first.');
				o.value('auto', 'Automatic fallback');
				o.value('on', 'Use bridges immediately');
				o.value('off', 'Never use bridges');
				o.default = 'auto';
				o.retain = true;
				o.depends('tor_mode', /^(tunnel|reverse|only)$/);

				if (supportsV21) {
					o = s.taboption('tor_advanced', form.ListValue, 'tor_relays', 'Onionoo Relays as Bridges',
						'Core v2.1 fetches bridgedb through the WARP tunnel when Tor rides inside it. Onionoo lists thousands of running relays as a second pool.');
					o.value('auto', 'Automatic (alongside bridgedb)');
					o.value('only', 'Onionoo relays only');
					o.value('off', 'Do not use onionoo relays');
					o.default = 'auto';
					o.retain = true;
					o.depends('tor_mode', /^(tunnel|reverse|only)$/);

					o = s.taboption('tor_advanced', form.ListValue, 'tor_relay_ports', 'Relay Ports');
					o.value('web', '80 and 443 only (default)');
					o.value('any', 'Any port except Tor defaults');
					o.default = 'web';
					o.retain = true;
					o.depends('tor_mode', /^(tunnel|reverse|only)$/);

					o = s.taboption('tor_bridges', form.Value, 'tor_bridge_file', 'Bridge File',
						'Absolute path to torrc-style bridge lines. Leave empty to skip.');
					o.rmempty = true;
					o.retain = true;
					o.depends('tor_mode', /^(tunnel|reverse|only)$/);

					o = s.taboption('tor_connection', form.Value, 'tor_http', 'Tor HTTP CONNECT',
						'Optional ip:port for an HTTP CONNECT listener on the Tor exit. Leave empty to disable.');
					o.datatype = 'ipaddrport(1)';
					o.rmempty = true;
					o.retain = true;
					o.depends('tor_mode', /^(tunnel|reverse|only)$/);
				}
			}

			if (supportsV21) {
				s = m.section(form.NamedSection, 'main', 'aether', 'Psiphon (Core v2.1)');
				s.tab('dashboard', 'Dashboard');
				s.tab('connection', 'Connection');
				s.tab('cdn', 'CDN');
				s.tab('advanced', 'Advanced');
				s.tab('diagnostics', 'Diagnostics');

				var psiInfo = E('div'), psiLogs = E('pre', { style: 'white-space:pre-wrap;overflow-wrap:anywhere;max-height:24em;overflow:auto' });
				var psiExit = E('pre'), psiLastPid, psiPending = false, lastReady = '';
				var initial = psiSnapshot(st.logs, st.pid, Date.now());
				function renderPsi(pid, logs) {
					var info = psiSnapshot(logs, pid, Date.now());
					if (pid !== psiLastPid || (lastReady && info.state.indexOf('Ready') !== 0)) psiExit.textContent = '';
					lastReady = info.state.indexOf('Ready') === 0;
					psiLastPid = pid;
					psiInfo.textContent = (pid && st.psiphonMode === 'off' && !(st.command || []).some(function(a) { return /^--psiphon(-only|-reverse)?$/.test(a); }) ? 'Disabled' : info.state) + ' · Available regions: ' + (info.regions.join(', ') || 'not reported');
					psiLogs.textContent = info.logs || 'No Psiphon messages for this process.';
				}
				function refreshPsi() {
					if (psiPending || document.hidden || (!psiInfo.offsetWidth && !psiLogs.offsetWidth)) return;
					psiPending = true;
					Promise.all([callServiceList('aether'), callFileExec('logread', ['-e', 'aether', '-l', '250'])]).then(function(res) {
						var instances = (res[0].aether || {}).instances || {};
						var inst = instances.core || instances.instance1 || {};
						renderPsi(inst.running && inst.pid, res[1].stdout || '');
					}).catch(function() { psiExit.textContent = ''; psiInfo.textContent = 'Status unavailable'; }).then(function() { psiPending = false; });
				}
				renderPsi(st.pid, st.logs);
				var psiTimer = setInterval(function() {
					if (!el.isConnected) { clearInterval(psiTimer); return; }
					refreshPsi();
				}, 5000);
				window.addEventListener('beforeunload', function() { clearInterval(psiTimer); });
				o = s.taboption('dashboard', form.DummyValue, '_psi_status', 'Live status');
				o.renderWidget = function() {
					return E('div', {}, [psiInfo, panelAction('Check exit IP, country and latency', psiExit, function() {
						var pid = psiLastPid;
						return panelCtl(['check-psiphon']).then(function(text) {
							return pid === psiLastPid ? text : 'Process changed. Check again.';
						});
					}), psiExit]);
				};
				o = s.taboption('diagnostics', form.DummyValue, '_psi_logs', 'Current process');
				o.renderWidget = function() { return psiLogs; };

				o = s.taboption('connection', form.ListValue, 'psiphon_mode', 'Psiphon Mode',
					'Needs the psiphon-tunnel-core binary in /usr/bin/pt (installed from the core archive). Reverse forces MASQUE HTTP/2.');
				o.validate = validateCarrier;
				o.value('off', 'Off');
				o.value('tunnel', 'Psiphon through WARP');
				o.value('reverse', supportsV23 ? 'WARP through Psiphon (MASQUE or modern gool)' : 'WARP through Psiphon (MASQUE only)');
				o.value('only', 'Psiphon only (no WARP tunnel)');
				o.default = 'off';

				o = s.taboption('connection', form.Value, 'psiphon_bind', 'Psiphon SOCKS5 Listen Address');
				o.retain = true;
				o.default = '127.0.0.1:1821';
				o.datatype = 'ipaddrport(1)';
				o.depends('psiphon_mode', 'tunnel');
				o.depends('psiphon_mode', 'reverse');

				o = s.taboption('connection', form.Value, 'psiphon_http', 'Psiphon HTTP CONNECT',
					'Optional ip:port for an HTTP CONNECT listener on the Psiphon exit.');
				o.datatype = 'ipaddrport(1)';
				o.rmempty = true;
				o.retain = true;
				o.depends('psiphon_mode', /^(tunnel|reverse|only)$/);

				o = s.taboption('cdn', form.ListValue, 'psiphon_front', 'Psiphon Fronting');
				o.value('auto', 'Auto (let Psiphon pick)');
				o.value('cdn', 'CDN meek fronting only');
				o.value('direct', 'Direct, no fronting');
				o.default = 'auto';
				o.retain = true;
				o.depends('psiphon_mode', /^(tunnel|reverse|only)$/);

				o = s.taboption('connection', form.Value, 'psiphon_region', 'Psiphon Exit Country',
					'Two-letter code such as DE. Leave empty for any exit.');
				o.value('', 'Automatic');
				Array.from(new Set(initial.regions.concat(['DE', 'NL', 'GB', 'US', 'CA', 'FR', 'JP', 'SG']))).forEach(function(cc) {
					o.value(cc, countryFlag(cc) + (initial.regions.indexOf(cc) >= 0 ? ' · available' : ''));
				});
				o.validate = function(id, value) { return !value || /^[A-Za-z]{2}$/.test(value) || 'Use a two-letter country code.'; };
				o.rmempty = true;
				o.retain = true;
				o.depends('psiphon_mode', /^(tunnel|reverse|only)$/);

				if (supportsV24) {
					function psiField(tab, type, key, label, hint) {
						var opt = s.taboption(tab, type, key, label, hint || '');
						opt.retain = true;
						opt.depends('psiphon_mode', /^(tunnel|reverse|only)$/);
						return opt;
					}
					o = psiField('connection', form.ListValue, 'psiphon_transport', 'Transport', 'Manual protocol selection disables dynamic tactics.');
					o.value('auto', 'Automatic');
					o.value('tls', 'TLS / HTTPS');
					o.value('quic', 'QUIC');
					o.value('ssh', 'SSH / OSSH');
					o.value('custom', 'Custom');
					o.default = 'auto';
					o.validate = function(id, value) {
						function field(key) { var opt = m.lookupOption(key, id); return opt && opt[0].formvalue(id); }
						if (value === 'custom') {
							var selected = field('psiphon_protocols') || [];
							if (!selected.length) return 'Select at least one protocol.';
							if (selected.indexOf('QUIC-OSSH') >= 0) value = 'quic';
						}
						return psiTransportError(value, field('psiphon_mode'), field('psiphon_front'), field('upstream_proxy'));
					};
					o = psiField('connection', form.MultiValue, 'psiphon_protocols', 'Custom protocols', 'Used only with Custom transport. QUIC requires direct access.');
					['SSH','OSSH','TLS-OSSH','QUIC-OSSH','SHADOWSOCKS-OSSH','UNFRONTED-MEEK-OSSH','UNFRONTED-MEEK-HTTPS-OSSH'].forEach(function(proto) { o.value(proto); });
					o = psiField('advanced', form.Value, 'psiphon_workers', 'Parallel attempts (Beast Mode)', '10–250. Overrides Fast connect. Capped at startup using available RAM and CPU count.');
					o.value('', 'Default');
					o.value('10', 'Eco • 10');
					o.value('16', 'Balanced • 16');
					o.value('64', 'Performance • 64');
					o.value('250', 'Maximum • 250');
					o.datatype = 'range(10,250)';
					o = psiField('advanced', form.Flag, 'psiphon_history', 'Remember 100 recent servers', 'Requires the optional /usr/bin/psiphon-shiro executable selected below. History stays in RAM.');
					o.default = '0';
					['prefer','avoid'].forEach(function(action) {
						var field = psiField('advanced', form.Value, 'psiphon_' + action, action === 'prefer' ? 'Try first' : 'Try last',
							'Comma-separated six-character codes from history. Requires history. Try last does not block a server.');
						field.validate = function(id,v) { return !v || /^([0-9A-HJKMNP-TV-Z]{6},)*[0-9A-HJKMNP-TV-Z]{6}$/.test(v) || 'Invalid server codes'; };
					});
					o = psiField('advanced', form.Flag, 'psiphon_fast', 'Fast connect', 'Use 16 workers instead of 10. Increases CPU and memory use.');
					o.default = '0';
					o = psiField('advanced', form.Value, 'psiphon_dns', 'Preferred bootstrap DNS',
						'Optional comma-separated IPv4 addresses for Psiphon connection setup. Does not change router or client DNS. Managed overrides disable tactics.');
					o.value('', 'Automatic');
					o.value('1.1.1.1,1.0.0.1', 'Cloudflare');
					o.value('8.8.8.8,8.8.4.4', 'Google');
					o.value('9.9.9.9,149.112.112.112', 'Quad9');
					o.validate = function(id, value) {
						return !value || (value.split(',').length <= 6 && value.split(',').every(function(ip) {
							return !!validation.parseIPv4(ip);
						})) || 'Enter up to six IPv4 addresses separated by commas.';
					};
					o = psiField('advanced', form.Value, 'psiphon_config', 'Custom JSON file',
						'Incompatible with managed transport, Fast connect and preferred DNS. These overrides also conflict with a regional Handshake Via.');
					o.validate = function(id, value) {
						function field(key) { var opt = m.lookupOption(key, id); return opt && opt[0].formvalue(id) || ''; }
						if (field('psiphon_history') === '1' && (field('psiphon_bin') !== '/usr/bin/psiphon-shiro' || field('psiphon_cdn_sets')))
							return 'Select /usr/bin/psiphon-shiro and clear built-in CDN sets for history.';
						var managed = field('psiphon_workers') || field('psiphon_history') === '1' || /^(custom|tls|ssh|quic)$/.test(field('psiphon_transport')) || field('psiphon_fast') === '1' || field('psiphon_dns');
						if (managed && (value || (supportsV25 && /^[A-Za-z]{2}$/.test(field('handshake_via')))))
							return 'Clear custom JSON and regional Handshake Via before using managed overrides.';
						return true;
					};
					psiField('advanced', form.Value, 'psiphon_bin', 'Psiphon executable', 'Trusted absolute path only. Runs with service privileges.');
					psiField('advanced', form.Value, 'psiphon_server_entries', 'Server entries file');
					var edges = psiField('cdn', form.Value, 'psiphon_cdn_ips', 'CDN edge IPs');
					var names = psiField('cdn', form.Value, 'psiphon_cdn_sni', 'CDN server names');
					psiField('cdn', form.Value, 'psiphon_cdn_sets', 'Built-in CDN sets', 'Comma-separated names. Empty uses core defaults.');
					o = psiField('cdn', form.Flag, 'psiphon_precheck', 'Pre-check before CDN startup',
						'Direct TLS checks use the first SNI and up to four configured IPv4 edges. Adds up to three seconds. Failed edges are retained.');
					o.default = '0';
					o = psiField('cdn', form.DummyValue, '_psi_edges', 'Check configured edges', 'Tests TLS only, outside the proxy. No IPs are removed.');
					o.renderWidget = function() {
						var result = E('pre');
						return E('div', {}, [panelAction('Test edge IPs', result, function() {
							var host = (names.formvalue('main') || '').trim().split(/[\s,;]+/)[0];
							var list = (edges.formvalue('main') || '').trim().split(/[\s,;]+/);
							if (!host || !list[0] || list.length > 16) return 'Enter SNI and 1–16 public IPv4 addresses.';
							return list.reduce(function(chain, ip) {
								return chain.then(function(rows) {
									return panelCtl(['psi-edge', host, ip]).then(function(row) {
										rows.push(row);
										result.textContent = rows.join('\n');
										return rows;
									});
								});
							}, Promise.resolve([])).then(function(rows) { return rows.join('\n'); });
						}), result]);
					};
					o = s.taboption('diagnostics', form.DummyValue, '_psi_maintenance', 'Bundled Psiphon',
						'Updates match the installed Aether release. Stop Aether before maintenance. Custom binaries are excluded.');
					o.renderWidget = function() {
						var result = E('pre', { style: 'white-space:pre-wrap;overflow-wrap:anywhere' });
						return E('div', {}, [
							panelAction('Verify version', result, function() { return panelCtl(['psi-check']); }),
							panelAction('Install matching version', result, function() { return panelCtl(['psi-repair']); },
								'Download the official archive and replace only the managed Psiphon executable?'),
							panelAction('Clear server cache', result, function() { return panelCtl(['psi-cache']); },
								'Delete the default Psiphon server database and cached downloads? The next connection may take longer.'),
							result
						]);
					};
				}

				o = s.taboption('advanced', form.Value, 'psiphon_dir', 'Psiphon State Directory');
				o.rmempty = true;
				o.retain = true;
				o.depends('psiphon_mode', /^(tunnel|reverse|only)$/);
			}
			if (supportsV24) {
				s = m.section(form.NamedSection, 'main', 'aether', 'Advanced core settings',
					'Optional overrides for generated commands. Leave empty to keep core defaults.');
				advancedValues(s, [
					['dns', 'Tunnel DNS servers', 'Comma-separated IP addresses.'],
					['mark', 'Outbound socket mark (SO_MARK)'],
					['routes', 'Routing rules file', 'Path to a file with [block] and [direct] sections.'],
					['route_block', 'Block destinations'],
					['route_direct', 'Direct destinations', 'Matching traffic bypasses the tunnel.'],
					['wg_config', 'WireGuard identity file', 'Use a private path separate from the MASQUE identity.'],
					['masque_config', 'MASQUE identity file']
				]);
				o = s.option(form.Flag, 'wiw_scan', 'Scan both classic gool hops', 'Overrides saved hop addresses.');
				o.depends({ protocol: 'gool', gool_mode: 'classic' });
				o.retain = true;
				o = s.option(form.Flag, 'mim_scan', 'Scan MIM outer hop', 'Overrides saved MIM addresses.');
				o.depends('protocol', 'mim');
				o.retain = true;
				if (supportsV25) {
					o = s.option(form.Flag, 'insecure', 'Skip certificate root checks (unsafe)',
						'Diagnostic use only. Allows interception, including Zero Trust sign-in. Disable after testing.');
					o.default = '0';
				}
			}

			s = m.section(form.NamedSection, 'main', 'aether', 'Custom Command',
				'Take full control of the core command line. Generated mode shows the running command read-only; switch to Manual to type your own arguments (space-separated, no quotes). Manual commands still launch through aether-run, so Zero Trust secrets stay out of process listings. Applies on restart.');

			o = s.option(form.ListValue, 'command_mode', 'Command Mode');
			o.value('generated', 'Generated (recommended)');
			o.value('manual', 'Manual');
			o.default = 'generated';

			o = s.option(form.DummyValue, '_generated_cmd', 'Generated Command');
			o.cfgvalue = function(section_id) { return (st.command || []).join(' '); };
			o.depends('command_mode', 'generated');

			o = s.option(form.TextValue, 'custom_command', 'Manual Arguments');
			o.rows = 5;
			o.rmempty = true;
			o.depends('command_mode', 'manual');

			return m.render().then(function(formNode) {
				el.appendChild(formNode);
				var proto = currentEffectiveProto('main');
				aetherSyncProfileChoices(profileOpt, 'main', proto);
				aetherSyncMasqueOptions(masqueOptionOpts, 'main', proto);
				// --- Passwall2 Integration (rendered under Advanced settings) ---
				var pwSection = E('div', { 'class': 'cbi-section' });

				function pwRow(tbl, label, val) {
					tbl.appendChild(E('tr', { 'class': 'tr' }, [
						E('td', { 'class': 'td', 'style': 'width:160px;font-weight:600' }, label),
						E('td', { 'class': 'td' }, val)
					]));
				}

				function refreshPasswall() {
					while (pwSection.firstChild)
						pwSection.removeChild(pwSection.firstChild);

					pwSection.appendChild(E('h3', { 'style': 'margin-top:0' }, 'Passwall2 Integration'));

					callFileExec('/usr/bin/aether-ctl', [ 'passwall', 'status' ]).then(function(r) {
						var st = parseKeyValues(r && r.stdout);

						if (String(st.passwall2_present) !== '1') {
							pwSection.appendChild(E('p', {
								'style': 'margin:4px 0 10px 0;color:#666;font-size:13px'
							}, 'Passwall2 was not detected on this router. Install luci-app-passwall2 to use this integration.'));
							return;
						}

						if (st.localhost_proxy === '1' && !st.route_risk) {
							pwSection.appendChild(E('div', { 'class': 'alert-message warning' },
								'Passwall2 is proxying router-local traffic (localhost_proxy=1). This competes with Aether for local connections and can route Aether\'s own probes through Passwall2. Disable it unless you deliberately chain the two proxies.'));
						}

						if (st.route_risk)
							pwSection.appendChild(E('div', { 'class': 'alert-message warning' }, st.route_risk));
						var tbl = E('table', { 'class': 'table' });
						pwRow(tbl, 'Global node', st.selected_node || 'None');
						pwRow(tbl, 'Global Enabled', st.passwall2_enabled === '1' ? 'Yes' : 'No');
						pwRow(tbl, 'Localhost Proxy', st.localhost_proxy === '1' ? 'Enabled' : 'Disabled');
						pwRow(tbl, 'Client Proxy', st.client_proxy === '1' ? 'Enabled' : 'Disabled');
						pwRow(tbl, 'Aether SOCKS5', E('code', {}, st.aether_socks_addr || '?'));

						var found = parseInt(st.node_found, 10) || 0;
						var conflicts = parseInt(st.conflict_count, 10) || 0;
						if (found > 0) {
							pwRow(tbl, 'Aether Node', E('code', {}, String(st.matched_nodes || '').trim()));
						} else if (conflicts > 0) {
							pwRow(tbl, 'Aether Node', E('span', {
								'style': 'color:#e67e22'
							}, 'Points elsewhere:' + (st.conflict_nodes || '')));
						} else {
							pwRow(tbl, 'Aether Node', E('span', { 'style': 'color:#888' }, 'Not configured'));
						}
						pwSection.appendChild(tbl);

						if (conflicts > 0) {
							/* Never offer to create a second node — instruct instead. */
							var firstName = String(st.conflict_names || '').trim().split(/\s+/)[0] || '';
							pwSection.appendChild(E('div', { 'class': 'alert-message warning' }, [
								'A Passwall2 node for Aether already exists but points at a different address/port.',
								E('br'),
								'Fix it manually (pick one):',
								E('br'),
								'1. Services \u2192 Passwall2 \u2192 Nodes \u2192 edit "' + firstName + '": set Address/Port to ',
								E('strong', {}, st.aether_socks_addr || '?'),
								', then Save & Apply.',
								E('br'),
								'2. Delete that node, apply, and reload this page \u2014 the Create button will appear.'
							]));
						}

						var btnRow = E('div', {
							'style': 'margin-top:8px;display:flex;gap:8px;align-items:center;flex-wrap:wrap'
						});

						if (st.localhost_proxy === '1') {
							var offBtn = E('input', {
								'type': 'button',
								'class': 'cbi-button cbi-button-remove',
								'value': 'Disable Localhost Proxy',
								'click': function() {
									var btn = this;
									pwRunCtl([ 'passwall', 'localhost', 'off' ], btn, 'Disabling...').then(function(ok) {
										if (ok) setTimeout(refreshPasswall, 1200);
									});
								}
							});
							btnRow.appendChild(offBtn);
							btnRow.appendChild(E('span', {
								'style': 'font-size:12px;color:#888'
							}, 'Sets localhost_proxy=0 in /etc/config/passwall2 and restarts Passwall2 if it is enabled.'));
						}

						if (found === 0 && conflicts === 0 && !st.route_risk) {
							var addBtn = E('input', {
								'type': 'button',
								'class': 'cbi-button cbi-button-apply',
								'value': 'Create Aether Node',
								'click': function() {
									var btn = this;
									pwRunCtl([ 'passwall', 'add-node' ], btn, 'Creating...').then(function(ok) {
										if (ok) setTimeout(refreshPasswall, 1200);
									});
								}
							});
							btnRow.appendChild(addBtn);
							btnRow.appendChild(E('span', {
								'style': 'font-size:12px;color:#888'
							}, 'Adds a Passwall2 socks node named "aether_node" pointing at Aether (' + (st.aether_socks_addr || '127.0.0.1:1819') + ').'));
						}

						if (btnRow.firstChild)
							pwSection.appendChild(btnRow);
					}).catch(function() {
						pwSection.appendChild(E('p', {
							'style': 'margin:4px 0;color:#666;font-size:13px'
						}, 'Could not query Passwall2 status (aether-ctl passwall status failed).'));
					});
				}

				el.appendChild(pwSection);
				refreshPasswall();
				return el;
			});
		});
	}
});
