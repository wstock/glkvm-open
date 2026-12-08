// Test of the Shortcuts-menu rescue macros (kvmd patch 0006) against a running KVM,
// for a Playwright "run code" tool (e.g. the Playwright MCP server's
// browser_run_code_unsafe with filename=).
//
// SAFE BY CONSTRUCTION: it wraps WebSocket.send in the page so every key event
// is recorded and DROPPED. Nothing is typed on the server. It stops before the
// SysRq part if the wrapper recorded nothing. Never click "Safe reboot" in a
// normal browser to test it: that reboots the server.
//
// Before running: log in with curl and put the auth_token cookie value (64 hex
// characters) in TOKEN_FILE, readable by the browser; delete it afterwards
// (the script logs the session out at the end).
//   curl -sk -c jar --data-urlencode user=admin --data-urlencode passwd=... https://KVM/api/auth/login
// Expect: three buttons, ~170 F7 events over 30 s, a refusal while one macro
// runs, nothing after Cancel, then R E I S U B at about 0, 1.6, 7.2, 10.8,
// 14.5 and 18.1 s.
async (page) => {
  // Set these two: the KVM's address, and the token file as a file:// URL.
  const KVM = '192.168.1.50';
  const TOKEN_FILE = 'file:///path/to/token.txt';
  await page.goto(TOKEN_FILE);
  const token = (await page.innerText('body')).trim();
  await page.goto('about:blank');
  const ctx = await page.context().browser().newContext({ ignoreHTTPSErrors: true, viewport: { width: 1400, height: 900 } });
  await ctx.addCookies([{ name: 'auth_token', value: token, domain: KVM, path: '/', secure: true }]);
  const p = await ctx.newPage();
  // Record every key event the UI wants to send and DROP it: nothing reaches the server.
  await p.addInitScript(() => {
    window.__keys = [];
    const real = WebSocket.prototype.send;
    WebSocket.prototype.send = function (data) {
      if (data instanceof Uint8Array && data[0] === 1) {
        window.__keys.push([Math.round(performance.now()), data[1] & 1, new TextDecoder().decode(data.slice(2))]);
        return;
      }
      return real.call(this, data);
    };
  });
  const out = {};
  await p.goto(`https://${KVM}/kvm/`, { waitUntil: 'load' });
  await p.waitForTimeout(6000);
  out.title = await p.title();
  out.buttons = await p.$$eval('[data-rescue-macro]', (els) => els.map((e) => e.textContent.trim()));
  const click = (sel) => p.evaluate((s) => document.querySelector(s).click(), sel);
  const modalText = () => p.evaluate(() => Array.from(document.querySelectorAll('.modal-window, .modal')).filter((m) => m.offsetParent !== null).map((m) => m.innerText).join(' | '));
  const modalButton = (name) => p.evaluate((n) => {
    const b = Array.from(document.querySelectorAll('.modal-window button, .modal button')).filter((x) => x.offsetParent !== null && x.innerText.trim() === n);
    if (b.length) { b[b.length - 1].click(); return true; }
    return false;
  }, name);

  // 1. boot menu: taps F7
  await click('[data-rescue-macro="tap F7"]');
  await p.waitForTimeout(3000);
  out.f7_after_3s = await p.evaluate(() => window.__keys.length);
  if (!out.f7_after_3s) { out.abort = 'hook recorded nothing: not going on to the SysRq test'; await ctx.close(); return out; }
  // a second macro while one runs is refused
  await click('[data-rescue-macro="reisub"]');
  await p.waitForTimeout(500);
  out.busy_dialog = await modalText();
  out.busy_ok_clicked = await modalButton('OK');
  await p.waitForTimeout(29000);
  const f7 = await p.evaluate(() => window.__keys.splice(0));
  out.f7_events = f7.length;
  out.f7_only = f7.every((k) => k[2] === 'F7');
  out.f7_span_s = (f7[f7.length - 1][0] - f7[0][0]) / 1000;
  await p.waitForTimeout(1500);
  out.f7_after_end = await p.evaluate(() => window.__keys.length);

  // 2. REISUB: asks, Cancel sends nothing
  await click('[data-rescue-macro="reisub"]');
  await p.waitForTimeout(700);
  out.confirm_dialog = await modalText();
  out.cancel_clicked = await modalButton('Cancel');
  await p.waitForTimeout(3000);
  out.keys_after_cancel = await p.evaluate(() => window.__keys.length);

  // 3. REISUB confirmed (keys are dropped by the hook above)
  await click('[data-rescue-macro="reisub"]');
  await p.waitForTimeout(700);
  out.ok_clicked = await modalButton('OK');
  await p.waitForTimeout(19000);
  const r = await p.evaluate(() => window.__keys.splice(0));
  const t0 = r.length ? r[0][0] : 0;
  out.reisub = r.map((k) => `${((k[0] - t0) / 1000).toFixed(1)}s ${k[1] ? 'down' : 'up'} ${k[2]}`);
  await p.evaluate(() => fetch('/api/auth/logout', { method: 'POST' }));
  await ctx.close();
  return out;
}
