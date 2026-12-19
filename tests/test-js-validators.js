#!/usr/bin/env node
// Unit tests for the LuCI-side value validators.
//
//   node tests/test-js-validators.js
//
// The router has no node, so this is a development-host check; the shell suites
// (test-static.sh, test-helpers.sh) remain the ones that run on OpenWrt. The
// helpers below are extracted from the shipped view so the tests exercise the
// real code, the same way test-helpers.sh extracts shell functions.

'use strict';

const fs = require('fs');
const path = require('path');

const view = path.join(__dirname, '..', 'files', 'www', 'luci-static', 'resources', 'view', 'aether.js');
const src = fs.readFileSync(view, 'utf8');
const acl = require('../files/usr/share/rpcd/acl.d/luci-app-aether.json')['luci-app-aether'];
const assert = require('assert');
assert(!acl.read.file && !acl.read.ubus.file && !acl.read.ubus.rc);
assert(acl.write.file['/usr/bin/aether-ctl'].includes('exec'));
assert(!acl.write.file['/usr/bin/curl']);

const statusFns = src.slice(src.indexOf('function currentCoreLogs'), src.indexOf('function getServiceStatus'));
const { currentCoreLogs, extractLastFromLogs } = new Function(statusFns + 'return { currentCoreLogs, extractLastFromLogs };')();
const logs = 'aether-run[22]: exit: first\naether-run[22]: exit: current\naether-run[221]: exit: stale';
assert.strictEqual(extractLastFromLogs(currentCoreLogs(logs, 22), /exit: (\w+)/), 'current');
assert.strictEqual(currentCoreLogs(logs, 11), '');

// The aetherCheck* helpers are self-contained (no require, no outer state), so a
// body-only recompile is enough to exercise them.
const helpers = {};
const re = /\nfunction (aetherCheck\w+)\(([^)]*)\) \{\n([\s\S]*?)\n\}/g;
let m;

while ((m = re.exec(src)) !== null) {
	const name = m[1];
	const body = m[3];

	// eslint-disable-next-line no-new-func
	helpers[name] = new Function('return function (' + m[2] + ') {\n' + body + '\n}')();
}

let pass = 0;
let fail = 0;

function ok(desc, cond) {
	if (cond) {
		pass++;
	}
	else {
		fail++;
		console.log('FAIL: ' + desc);
	}
}

function accepts(desc, fn, args) {
	ok(desc + ' -> accepted', helpers[fn].apply(null, args) === true);
}

function rejects(desc, fn, args) {
	ok(desc + ' -> rejected', typeof helpers[fn].apply(null, args) === 'string');
}

function loaded(name) {
	ok('helper shipped: ' + name, typeof helpers[name] === 'function');
}

['aetherCheckDomain', 'aetherCheckApiAddress', 'aetherCheckTlsList', 'aetherCheckTlsPadding'].forEach(loaded);

// --- DNS names (masque_sni, api_host, api_sni, ech_domain) ---------------
accepts('domain www.cloudflare.com', 'aetherCheckDomain', ['www.cloudflare.com']);
accepts('domain a-b.example.org', 'aetherCheckDomain', ['a-b.example.org']);
accepts('domain empty (unset)', 'aetherCheckDomain', ['']);
rejects('domain ipv4 literal', 'aetherCheckDomain', ['1.2.3.4']);
rejects('domain no dot', 'aetherCheckDomain', ['localhost']);
rejects('domain underscore', 'aetherCheckDomain', ['a_b.example.com']);
rejects('domain space', 'aetherCheckDomain', ['a b.example.com']);
rejects('domain leading hyphen', 'aetherCheckDomain', ['-a.example.com']);
rejects('domain trailing dot', 'aetherCheckDomain', ['example.com.']);

rejects('keep credentials out of UCI', 'aetherCheckHandshake', ['socks5://user:secret@localhost:1080']);
accepts('region', 'aetherCheckHandshake', ['DE']);
accepts('helper URL', 'aetherCheckHandshake', ['socks5://127.0.0.1:1081']);
rejects('helper port', 'aetherCheckHandshake', ['http://server:65536']);
rejects('helper scheme', 'aetherCheckHandshake', ['ftp://server:80']);
const ipv6 = ip => require('net').isIPv6(ip);
accepts('NAT64 list', 'aetherCheckNat64', ['NL,GB,64:ff9b::/96', ipv6]);
rejects('NAT64 length', 'aetherCheckNat64', ['64:ff9b::/64', ipv6]);
rejects('NAT64 region', 'aetherCheckNat64', ['DE', ipv6]);
rejects('empty NAT64 entry', 'aetherCheckNat64', ['NL,', ipv6]);

// --- API address --------------------------------------------------------
accepts('api ipv4', 'aetherCheckApiAddress', ['162.159.198.1']);
accepts('api name', 'aetherCheckApiAddress', ['api.cloudflareclient.com']);
accepts('api name:port', 'aetherCheckApiAddress', ['api.cloudflareclient.com:443']);
accepts('api v6 bracket', 'aetherCheckApiAddress', ['[2606:4700::1]']);
accepts('api v6 bracket port', 'aetherCheckApiAddress', ['[2606:4700::1]:443']);
rejects('api bare v6', 'aetherCheckApiAddress', ['2606:4700::1']);
rejects('api port 0', 'aetherCheckApiAddress', ['example.com:0']);
rejects('api port high', 'aetherCheckApiAddress', ['example.com:70000']);
rejects('api space', 'aetherCheckApiAddress', ['a b']);
rejects('api empty', 'aetherCheckApiAddress', ['']);

// --- TLS lists (colon separated, one alphabet per kind) -----------------
accepts('ciphers chrome default', 'aetherCheckTlsList', ['ALL:!aPSK:!ECDSA+SHA1:!3DES', 'ciphers']);
accepts('ciphers tls13', 'aetherCheckTlsList', ['TLS_AES_128_GCM_SHA256:TLS_CHACHA20_POLY1305_SHA256', 'ciphers']);
rejects('ciphers comma', 'aetherCheckTlsList', ['ALL,!aPSK', 'ciphers']);
rejects('ciphers empty item', 'aetherCheckTlsList', ['ALL::aPSK', 'ciphers']);
rejects('ciphers trailing colon', 'aetherCheckTlsList', ['ALL:', 'ciphers']);
accepts('groups', 'aetherCheckTlsList', ['P-256:X25519:P-384', 'groups']);
rejects('groups comma', 'aetherCheckTlsList', ['X25519,P-256', 'groups']);
accepts('sigalgs', 'aetherCheckTlsList', ['ecdsa_secp256r1_sha256:rsa_pss_rsae_sha256', 'sigalgs']);
accepts('compression single', 'aetherCheckTlsList', ['brotli', 'compression']);
accepts('compression list', 'aetherCheckTlsList', ['brotli:zlib', 'compression']);
rejects('compression comma', 'aetherCheckTlsList', ['brotli,zlib', 'compression']);
rejects('compression gzip', 'aetherCheckTlsList', ['gzip', 'compression']);
accepts('trust anchors', 'aetherCheckTlsList', ['11129.9.1:11129.9.4', 'trustanchors']);
rejects('trust anchors comma', 'aetherCheckTlsList', ['11129.9.1,11129.9.4', 'trustanchors']);
rejects('trust anchors double dot', 'aetherCheckTlsList', ['11129..9', 'trustanchors']);

// --- TLS server padding -------------------------------------------------
accepts('padding zero', 'aetherCheckTlsPadding', ['0']);
accepts('padding max', 'aetherCheckTlsPadding', ['65535']);
accepts('padding chrome', 'aetherCheckTlsPadding', ['6000']);
rejects('padding too big', 'aetherCheckTlsPadding', ['65536']);
rejects('padding text', 'aetherCheckTlsPadding', ['abc']);
rejects('padding empty', 'aetherCheckTlsPadding', ['']);
rejects('padding space', 'aetherCheckTlsPadding', ['6000 ']);

process.exitCode = (fail === 0 ? 0 : 1);

const carriers = src.slice(src.indexOf('function aetherCheckCarriers'), src.indexOf('function aetherEffectiveProto'));
const checkPair = new Function(carriers + 'return aetherCheckCarriers;')();
const modes = ['off', 'tunnel', 'reverse', 'only'];
for (const tor of modes) {
	for (const psi of modes) {
		const legal = tor === 'off' || psi === 'off' ||
			['reverse:tunnel', 'tunnel:reverse', 'tunnel:tunnel'].includes(tor + ':' + psi);
		for (const proto of ['masque', 'gool-modern', 'mim', 'wg', 'gool']) {
			const reverseOK = !['wg', 'gool'].includes(proto) || ![tor, psi].includes('reverse');
			assert.strictEqual(checkPair(tor, psi, proto) === true, legal && reverseOK, [tor, psi, proto].join(':'));
			pass++;
		}
	}
}
console.log('js validator tests: ' + pass + ' passed, ' + fail + ' failed');

const psiFns = src.slice(src.indexOf('function psiSnapshot'), src.indexOf('function panelAction'));
const psi = new Function('currentCoreLogs', psiFns + 'return { psiSnapshot, psiTransportError };')(currentCoreLogs);
const activity = [
	'aether[30]: psiphon can leave from: DE CA',
	'aether[31]: psiphon can leave from: US',
	'aether[30]: Tor started',
	'aether[30]: [2026-01-02T12:00:00.000Z INFO aether] psiphon is ready; test'
].join('\n');
const snap = psi.psiSnapshot(activity, 30, Date.parse('2026-01-02T12:05:00Z'));
assert.deepStrictEqual(snap.regions, ['DE', 'CA']);
assert(!snap.logs.includes('Tor') && !snap.logs.includes('US'));
assert(snap.state.includes('5 min'));
assert.strictEqual(psi.psiSnapshot(activity, null, Date.now()).logs, '');
assert.strictEqual(psi.psiTransportError('quic', 'only', 'auto', ''), true);
assert.notStrictEqual(psi.psiTransportError('quic', 'tunnel', 'auto', ''), true);
assert.notStrictEqual(psi.psiTransportError('tls', 'only', 'cdn', ''), true);
console.log('Psiphon activity and transport tests passed');

const torFns = src.slice(src.indexOf('function torLines'), src.indexOf('function psiSnapshot'));
const {torLines,torSnapshot,torCountry} = new Function('currentCoreLogs', 'validation',
	torFns + 'return {torLines,torSnapshot,torCountry};')(currentCoreLogs, {
	parseIPv4: require('net').isIPv4, parseIPv6: require('net').isIPv6
});
assert.deepStrictEqual(torLines('Bridge 192.0.2.1:80\n# Test\n192.0.2.1:80\n[2001:db8::1]:443'),
	['192.0.2.1:80','[2001:db8::1]:443']);
for (const bad of ['not-a-bridge', 'obfs4 192.0.2.1:443', '192.0.2.1:65536', '256.1.2.3:443', 'webtunnel 192.0.2.1:443 url=http://example.org'])
	assert.throws(()=>torLines(bad));
const boot = 'aether[4]: tor reaching the network: 24%: fetching\naether[4]: tor bridge cert=secret\naether[3]: tor is ready';
const observed = torSnapshot(boot,4,0);
assert.strictEqual(observed.pct,24);
assert(!observed.lines.join(' ').includes('secret'));
assert.strictEqual(torSnapshot(boot+'\naether[4]: tor is ready',4,0).pct,100);
assert.strictEqual(torCountry('192.0.2.1 DE'),'192.0.2.1 DE 🇩🇪');
console.log('Tor log, country and bridge validation passed');

// Exercise the actual Live Logs click handlers and polling callback.
(async function testLiveLogs() {
	const code = src.slice(src.indexOf('// Pause/resume button'), src.indexOf('// Poll every 2 seconds'));
	const logContent = { textContent: 'first\nold\n' };
	const stub = { appendChild() {} };
	let resolve;
	const controls = new Function('st', 'logContent', 'E', 'el', 'logSection', 'autoScrollLabel', 'autoScroll', 'document', 'callFileExec',
		code + '\nreturn { clearBtn, pauseBtn, fetchLatestLogs };'
	)({ logs: logContent.textContent }, logContent, (_, attrs) => attrs, stub, stub, {}, true, {}, () => new Promise(done => { resolve = done; }));
	async function poll(stdout, clear) {
		controls.fetchLatestLogs();
		if (clear) controls.clearBtn.click();
		resolve({ stdout });
		await new Promise(done => setImmediate(done));
	}
	await poll('first\nold\n', true);
	assert.strictEqual(logContent.textContent, '', 'pending poll restored cleared logs');
	await poll('old\n');
	assert.strictEqual(logContent.textContent, '');
	await poll('old\nnew\n');
	assert.strictEqual(logContent.textContent, 'new\n');
	controls.pauseBtn.click();
	controls.clearBtn.click();
	controls.pauseBtn.click();
	resolve({ stdout: 'old\nnew\nnew\n' });
	await new Promise(done => setImmediate(done));
	assert.strictEqual(logContent.textContent, 'new\n');
	await poll('rotated\n');
	assert.strictEqual(logContent.textContent, 'rotated\n');
	console.log('Live Logs clear, pause, duplicate and rotation checks passed');
})().catch(err => { console.error(err); process.exitCode = 1; });
