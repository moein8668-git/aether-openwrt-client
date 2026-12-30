// node tests/test-psiphon-luci.js /path/to/luci/modules/luci-base/htdocs/luci-static/resources
// Run the actual LuCI form in Chromium. All RPC and filesystem responses are fixtures.
const { chromium } = require('playwright');
const fs = require('fs');
const path = require('path');
const assert = require('assert');
const root = path.resolve(process.argv[2]);
const view = path.join(__dirname, '../files/www/luci-static/resources/view/aether.js');
const pageHTML = `<html><body><div id="maincontent"><div id="view"></div></div>
<script src="/res/cbi.js"></script><script src="/res/luci.js"></script>
<script>window.L=new LuCI({scriptname:'/cgi-bin/luci',resource:'/res',ubuspath:'/ubus',sessionid:'test',requestpath:['admin','services','aether'],pollinterval:5,documentroot:'/www',media:'/media',token:'test'});
L.require('view.aether');</script></body></html>`;
(async () => {
 const browser = await chromium.launch({executablePath:process.env.CHROMIUM || '/usr/bin/chromium',args:['--no-sandbox']});
 try {
  for (const version of ['2.4.0','2.5.0']) for (const scenario of ['routes','torRoutes','normal','joint']) {
   const routes=scenario.endsWith('outes'), editTor=scenario==='joint';
   const page = await browser.newPage();
   const errors = [];
   page.on('pageerror', e => errors.push(e.stack));
   page.on('console', m => { if (m.type()==='error') errors.push(m.text()); });
   const config = {'.name':'main','.type':'aether','.index':0,psiphon_mode:'tunnel',tor_mode:'tunnel',tor_dir:'/private/tor',psiphon_bind:'127.0.0.1:1912',tor_bind:'127.0.0.1:1911',protocol:'masque',command_mode:'generated',psiphon_cdn_ips:'1.1.1.1',psiphon_cdn_sni:'edge.example'};
   const calls = [], writes = [], removals = [];
   function reply(q) {
    const [,object,method,args] = q.params || [];
    let data = {};
    if (object==='session') data={access:true};
    if (object==='uci' && method==='get') data={values:args.config==='aether'?{main:config}:{}};
    if (object==='uci' && method==='delete') removals.push(...(args.options||[]));
    if (object==='uci' && method==='set') writes.push(args.values);
    if (object==='service') data={aether:{instances:{core:{running:true,pid:77,command:['aether','--psiphon','--tor']}}}};
    if (object==='file' && method==='exec') {
     const cmd = (args.params||[])[0];
     calls.push(cmd);
     if(cmd==='tor-probe') calls.push(args.params[1]);
     data={code:0,stdout:cmd==='releases'?'Latest aether-openwrt-client 0.14.0\nLatest Aether 2.7.0':cmd==='dashboard'?'CPU 13% • available 201 MiB • PID 77\nsample 77 12 24\nsample 77 64 128\nFinal 192.0.2.73 NL 23ms\nServer 1 ABC123 DE OSSH 1798492000 3\nLatest Aether 2.7.0':cmd==='--version'?'aether '+version:cmd==='check-psiphon'?'Psiphon: IP: 192.0.2.2 (DE) 123ms':cmd==='psi-edge'?'TLS OK':'aether[77]: psiphon can leave from: DE NL\naether[77]: psiphon is ready; test\naether[77]: Tor private test\naether[77]: tor reaching the network: 46%: bootstrapping\naether[77]: tor bridge cert=DO_NOT_COPY'};
    }
    return {jsonrpc:'2.0',id:q.id,result:[0,data]};
   }
   await page.route('**/*', async route=>{
    const req=route.request(), file=new URL(req.url()).pathname;
    if(req.method()==='POST'){
     const q=req.postDataJSON();
     return route.fulfill({json:Array.isArray(q)?q.map(reply):reply(q)});
    }
    if(file==='/')return route.fulfill({contentType:'text/html',body:pageHTML});
    const src=file==='/res/view/aether.js'?view:path.join(root,path.basename(file));
    if(fs.existsSync(src)&&src.endsWith('.js'))return route.fulfill({contentType:'application/javascript',path:src});
    return route.fulfill({status:404,body:''});
   });
   try {
    await page.goto('http://luci.test/');
    page.setDefaultTimeout(4000);
    const tab = text=>page.getByText(text,{exact:true}).click();
    if (routes) {
     for (const carrier of (scenario==='torRoutes' ? ['Psiphon','Tor'] : ['Tor','Psiphon'])) for (const wg of [false,true]) {
      const label = carrier + ' → MASQUE (H2)' + (wg ? ' → WARP (WireGuard)' : '');
      await tab(label);
      const read = key => page.locator('[data-field="cbid.aether.main.'+key+'"] select').inputValue();
      assert.strictEqual(await read('tor_mode'),carrier==='Tor'?'reverse':'off');
      assert.strictEqual(await read('psiphon_mode'),carrier==='Tor'?'off':'reverse');
      assert.strictEqual(await read('protocol'),wg?'gool':'masque');
      if (wg) assert.strictEqual(await read('gool_mode'),'modern');
      assert(await page.locator('[data-field="cbid.aether.main.http2_mode"] input[type=checkbox]').isChecked());
     }
     await page.getByRole('button',{name:'Save',exact:true}).click();
     await page.waitForFunction(() => !document.querySelector('.spinning'), null, {timeout:2000});
     const torLast = scenario==='torRoutes';
     assert(writes.some(w=>w[torLast?'psiphon_mode':'tor_mode']==='off' && w[torLast?'tor_mode':'psiphon_mode']==='reverse' && w.protocol==='gool' && w.http2_mode==='1'));
     for (const key of ['tor_bind','psiphon_bind']) {
      assert(!removals.includes(key), key+' deleted on save');
      assert(writes.every(w=>!(key in w) || w[key]===config[key]),key+' overwritten');
     }
     assert.deepStrictEqual(errors,[]);
     console.log(version, 'four presets and save passed');
     await page.close();
     continue;
    }
    for (const label of ['Tor Dashboard','Tor Connection','Tor Smart Connect','Tor Advanced','Tor Diagnostics'])
     await tab(label);
    const torLog = page.locator('[data-field="cbid.aether.main._tor_events"] pre');
    const torText = await torLog.innerText();
    assert(torText.includes('46%') && !torText.includes('psiphon') && !torText.includes('DO_NOT_COPY'));
    await tab('Clear view');
    assert.strictEqual(await torLog.innerText(),'');
    await tab('Run all Tor checks');
    await page.locator('[data-field="cbid.aether.main._tor_tests"] pre').getByText(/Transport ·/).waitFor();
    assert(calls.includes('dns') && calls.includes('ipv6') && !calls.includes('direct'));
    if (editTor) {
     await tab('Tor Bridges');
     await page.locator('[data-field="cbid.aether.main.tor_manual"] input[type=checkbox]').check();
     await page.locator('[data-field="cbid.aether.main.tor_lines"] textarea').fill('Bridge 192.0.2.1:443\n192.0.2.1:443\n192.0.2.2:80');
     await tab('Tor Smart Connect');
     await page.locator('[data-field="cbid.aether.main.tor_direct_secs"] input').fill('90');
    }
    await page.getByText(/Requested Psiphon exit/).waitFor();
    assert((await page.getByText(/Requested Psiphon exit/).innerText()).includes('Update available'));
    assert(await page.locator('canvas').first().isVisible());
    await tab('Recent servers • newest first');
    await page.getByText(/ABC123.*connections 3/).waitFor();
    const pending = page.waitForEvent('download');
    await tab('Check releases');
    page.once('dialog', dialog => dialog.dismiss());
    await tab('Install client 0.14.0 and Aether 2.7.0');
    assert(!calls.includes('update'));
    await tab('Download diagnostics');
    const report = fs.readFileSync(await (await pending).path(),'utf8');
    assert(report.includes('CPU 13%') && !/192\.0|ABC123|DO_NOT_COPY/.test(report));
    await tab('Dashboard');
    await tab('Check exit IP, country and latency');
    await page.getByText(/192\.0\.2\.2/).first().waitFor();
    await tab('Connection');
    await tab('CDN');
    await tab('Test edge IPs');
    await page.getByText('TLS OK',{exact:true}).waitFor();
    await page.getByRole('link',{name:'Advanced',exact:true}).click();
    await page.locator('[data-field="cbid.aether.main.psiphon_fast"] input[type=checkbox]').check();
    await tab('Diagnostics');
    const logs=await page.locator('[data-field="cbid.aether.main._psi_logs"] pre').innerText();
    assert(logs.includes('DE NL')&&!logs.includes('Tor private'));
    assert(!calls.includes('psi-repair')&&!calls.includes('psi-cache'));
    await page.getByRole('button',{name:'Save',exact:true}).click();
    await page.waitForFunction(() => !document.querySelector('.spinning'), null, {timeout:2000}).catch(()=>{});
    if (editTor) assert.deepStrictEqual(writes.find(w=>w.tor_lines)?.tor_lines,['192.0.2.1:443','192.0.2.2:80']);
    if (editTor) assert(writes.some(w=>w.tor_direct_secs==='90'&&w.tor_manual==='1'));
    else assert(writes.every(w=>!w.tor_lines&&!w.tor_direct_secs&&!w.tor_manual));
    assert(writes.some(w=>w.psiphon_fast==='1'));
    assert(!removals.some(key=>key.startsWith('tor_')));
    assert(writes.every(w=>!w.tor_dir&&!w.tor_mode&&!w.tor_bind));
    assert.strictEqual(await page.locator('.cbi-input-invalid').count(),0);
    assert.deepStrictEqual(errors,[]);
    console.log(version,editTor ? "joint save" : "Psiphon-only save", 'LuCI Tor and Psiphon tabs, bridge save and exit tests passed');
   } catch(e) {
    console.error(errors.slice(0,3), (await page.locator('body').innerText()).slice(0,350)); throw e;
   }
   await page.close();
  }
 } finally { await browser.close(); }
})().catch(e=>{ console.error(e); process.exitCode=1; });
