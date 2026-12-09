// Test of the Tailscale window (kvmd patch 0014) against a running KVM that is
// ALREADY on a tailnet, for a Playwright "run code" tool (see
// macro-test.playwright.js for how the token file is made).
//
// It switches Tailscale off and on again once. It never logs the KVM out of
// the tailnet (that would need a new sign-in) and it sends no key events.
// Run it from the KVM's own network, not through the tailnet: the switch-off
// would cut the test's own connection.
// Expect: state Connected with name and address; the question on Switch off,
// nothing changed after Cancel; Off after OK, with the auth-key field shown;
// Connected again after Switch on.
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
  const errors = [];
  p.on('pageerror', (e) => errors.push(`${e}`));
  const out = {};
  await p.goto(`https://${KVM}/kvm/`, { waitUntil: 'load' });
  await p.waitForTimeout(6000);
  const click = (sel) => p.evaluate((s) => document.querySelector(s).click(), sel);
  const modalText = () => p.evaluate(() => Array.from(document.querySelectorAll('.modal-window, .modal')).filter((m) => m.offsetParent !== null).map((m) => m.innerText).join(' | '));
  const modalButton = (name) => p.evaluate((n) => {
    const b = Array.from(document.querySelectorAll('.modal-window button, .modal button')).filter((x) => x.offsetParent !== null && x.innerText.trim() === n);
    if (b.length) { b[b.length - 1].click(); return true; }
    return false;
  }, name);
  const look = () => p.evaluate(() => {
    const shown = (id) => document.getElementById(id).offsetParent !== null;
    const text = (id) => (shown(id) ? document.getElementById(id).innerText.trim() : null);
    return {
      window: document.getElementById('tailscale-window').getClientRects().length > 0,
      state: text('tailscale-state'), name: text('tailscale-name'), addr: text('tailscale-addr'),
      tailnet: text('tailscale-tailnet') ? '(set)' : null, version: text('tailscale-version'),
      key_field: shown('tailscale-key-input'), login_link: text('tailscale-login-link'), note: text('tailscale-note'),
      buttons: ['on', 'off', 'logout'].map((b) => { const el = document.getElementById(`tailscale-${b}-button`); return `${el.innerText.trim()}${el.disabled ? ' (disabled)' : ''}`; }),
    };
  });
  const waitState = async (want, seconds) => {
    for (let i = 0; i < seconds; i++) {
      if ((await look()).state === want) return true;
      await p.waitForTimeout(1000);
    }
    return false;
  };

  await click('button[data-show-window="tailscale-window"]');
  await p.waitForTimeout(4000);
  out.start = await look();
  if (out.start.state !== 'Connected') { out.abort = 'not connected to a tailnet at the start: nothing changed'; await ctx.close(); return out; }

  // 1. Switch off asks; Cancel changes nothing
  await click('#tailscale-off-button');
  await p.waitForTimeout(700);
  out.question = await modalText();
  out.cancel_clicked = await modalButton('Cancel');
  await p.waitForTimeout(4000);
  out.after_cancel = (await look()).state;

  // 2. Switch off, confirmed
  await click('#tailscale-off-button');
  await p.waitForTimeout(700);
  out.ok_clicked = await modalButton('OK');
  out.went_off = await waitState('Off', 20);
  out.off = await look();

  // 3. Switch on again: registered already, so no sign-in
  await click('#tailscale-on-button');
  out.came_back = await waitState('Connected', 60);
  out.end = await look();
  out.error_dialog = await modalText();
  out.page_errors = errors;
  await p.evaluate(() => fetch('/api/auth/logout', { method: 'POST' }));
  await ctx.close();
  return out;
}
