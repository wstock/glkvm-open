// Test of the Wi-Fi section of the System menu (kvmd patch 0013) against a
// running KVM that is ALREADY on a Wi-Fi network and also on the wire, for a
// Playwright "run code" tool (see macro-test.playwright.js for how the token
// file is made).
//
// It asks the KVM to join a network that does not exist. That takes Wi-Fi off
// its network for about 45 seconds and then puts it back on it, so run it
// over the wire (or the tailnet), not over the KVM's Wi-Fi address. It never
// presses Switch off and it sends no key events.
// Expect: state "Connected to <network>, address ..., signal ... dBm"; the
// name and country filled in; networks listed after Scan, the KVM's own among
// them; the refusal of a bad country code; "Trying ..." with the fields
// greyed; then the error "no network of that name in range. Retrying the
// previous network." and Connected again within a minute.
async (page) => {
  // Set these two: the KVM's address, and the token file as a file:// URL.
  const KVM = '192.168.1.50';
  const TOKEN_FILE = 'file:///path/to/token.txt';
  const SHOT = ''; // optional: a path for a screenshot of the open section
  await page.goto(TOKEN_FILE);
  const token = (await page.innerText('body')).trim();
  await page.goto('about:blank');
  const ctx = await page.context().browser().newContext({ ignoreHTTPSErrors: true, viewport: { width: 1400, height: 900 } });
  await ctx.addCookies([{ name: 'auth_token', value: token, domain: KVM, path: '/', secure: true }]);
  const p = await ctx.newPage();
  const errors = [];
  p.on('pageerror', (e) => errors.push(`${e}`));
  const out = {};
  await p.goto(`https://${KVM}/kvm/`, { waitUntil: 'load' });
  await p.waitForTimeout(6000);
  const modalText = () => p.evaluate(() => Array.from(document.querySelectorAll('.modal-window, .modal')).filter((m) => m.offsetParent !== null).map((m) => m.innerText).join(' | '));
  const modalButton = (name) => p.evaluate((n) => {
    const b = Array.from(document.querySelectorAll('.modal-window button, .modal button')).filter((x) => x.offsetParent !== null && x.innerText.trim() === n);
    if (b.length) { b[b.length - 1].click(); return true; }
    return false;
  }, name);
  const state = () => p.evaluate(() => document.getElementById('wifi-state').textContent);
  const set = (id, value) => p.evaluate(([i, v]) => { document.getElementById(i).value = v; }, [id, value]);
  const press = (id) => p.evaluate((i) => document.getElementById(i).click(), id);

  // 1. what the section says before anything is touched
  await p.click('#system-dropdown a.menu-button');
  await p.waitForTimeout(500);
  await p.evaluate(() => { document.getElementById('wifi-details').open = true; });
  await p.waitForTimeout(1500);
  out.section_visible = await p.evaluate(() => document.getElementById('wifi-connect-button').getClientRects().length > 0);
  out.state_before = await state();
  out.fields = await p.evaluate(() => [document.getElementById('wifi-ssid').value, document.getElementById('wifi-passphrase').value, document.getElementById('wifi-country').value]);
  const own = out.fields[0];
  if (!/^Connected to /.test(out.state_before)) { out.abort = 'the KVM is not on a Wi-Fi network: not going on'; await ctx.close(); return out; }

  // 2. scan
  await press('wifi-scan-button');
  await p.waitForTimeout(15000);
  const nets = await p.evaluate(() => Array.from(document.querySelectorAll('#wifi-ssid-list option')).map((o) => [o.value, o.label]));
  out.scan = { networks: nets.length, own: nets.filter((n) => n[0] === own).map((n) => n[1]) };
  out.scan_modal = await modalText();
  if (SHOT) {
    await set('wifi-ssid', own);
    await p.locator('#wifi-off-button').scrollIntoViewIfNeeded();
    await p.screenshot({ path: SHOT });
  }

  // 3. a bad country code is refused in the page
  await set('wifi-ssid', 'glkvm-test-no-such-network');
  await set('wifi-passphrase', 'not-a-real-passphrase');
  await set('wifi-country', 'G');
  await press('wifi-connect-button');
  await p.waitForTimeout(500);
  out.bad_country = await modalText();
  await modalButton('OK');

  // 4. a network that does not exist: tried, refused, back on the old one
  await set('wifi-country', out.fields[2] || 'GB');
  await press('wifi-connect-button');
  await p.waitForTimeout(3000);
  out.trying = [await state(), await p.evaluate(() => document.getElementById('wifi-connect-button').disabled)]; // want true
  const t0 = Date.now();
  while (Date.now() - t0 < 90000 && !(await modalText())) { await p.waitForTimeout(1000); }
  out.failed_after_s = Math.round((Date.now() - t0) / 1000) + 3;
  out.failed = await modalText();
  await modalButton('OK');
  const t1 = Date.now();
  while (Date.now() - t1 < 60000 && !/^Connected to /.test(await state())) { await p.waitForTimeout(1000); }
  out.state_after = await state();
  out.buttons_back = await p.evaluate(() => !document.getElementById('wifi-connect-button').disabled && !document.getElementById('wifi-off-button').disabled);
  out.errors = errors;
  await p.request.post(`https://${KVM}/api/auth/logout`).catch(() => {});
  await ctx.close();
  return out;
}
