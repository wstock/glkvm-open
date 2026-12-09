// Run one of the scripts/*.playwright.js page tests with plain Node, for when
// there is no Playwright "run code" tool at hand.
//
//   PW_MODULE=/path/to/node_modules/playwright \
//   node scripts/pw-run.js scripts/video-test.playwright.js KVM /abs/path/token.txt
//
// It sets the script's KVM and TOKEN_FILE constants from the arguments and
// prints what the script returns. PW_CHROME names the browser (default
// /usr/bin/google-chrome: a Chrome build, because WebRTC video needs H.264).
const fs = require('fs');
const { chromium } = require(process.env.PW_MODULE || 'playwright');
(async () => {
  const [script, kvm, tokenFile] = process.argv.slice(2);
  if (!script || !kvm || !tokenFile) throw new Error('usage: pw-run.js SCRIPT KVM TOKENFILE');
  const src = fs.readFileSync(script, 'utf8')
    .replace(/const KVM = '[^']*'/, `const KVM = '${kvm}'`)
    .replace(/const TOKEN_FILE = '[^']*'/, `const TOKEN_FILE = 'file://${tokenFile}'`);
  const fn = eval('(' + src.slice(src.indexOf('async (page)')).replace(/;\s*$/, '') + ')');
  const browser = await chromium.launch({
    executablePath: process.env.PW_CHROME || '/usr/bin/google-chrome', headless: true,
    args: ['--autoplay-policy=no-user-gesture-required'] });
  try {
    console.log(JSON.stringify(await fn(await browser.newPage()), null, 1));
  } finally {
    await browser.close();
  }
})().catch((e) => { console.error('FAILED', String(e.stack || e).slice(0, 600)); process.exit(1); });
