// Does video reach a browser? Opens the KVM page and watches the <video>
// element for 30 s: its size, the frames decoded, and the page's own stream
// line. For a Playwright "run code" tool, or `node scripts/pw-run.js` (which
// needs a Chrome with H.264: the bundled Chromium has none).
//
// It types nothing and clicks nothing. Before running: log in with curl and
// put the auth_token cookie value in TOKEN_FILE; delete it afterwards (the
// script logs the session out at the end).
//   curl -sk -c jar --data-urlencode user=admin --data-urlencode passwd=... https://KVM/api/auth/login
// Expect: mode "WebRTC H.264", the input's size, and about 60 new frames a
// second after the first few seconds.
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
  await p.goto(`https://${KVM}/kvm/`, { waitUntil: 'domcontentloaded' });
  const samples = [];
  for (let i = 0; i < 6; i++) {
    await p.waitForTimeout(5000);
    samples.push(await p.evaluate(() => {
      const v = document.querySelector('video#stream-video') || document.querySelector('video');
      const q = v && v.getVideoPlaybackQuality ? v.getVideoPlaybackQuality() : null;
      return {
        size: v ? `${v.videoWidth}x${v.videoHeight}` : null,
        frames: q ? q.totalVideoFrames : null,
        dropped: q ? q.droppedVideoFrames : null,
        line: ((document.querySelector('#stream-info') || {}).innerText || '').trim(),
      };
    }));
  }
  const first = samples[1], last = samples[samples.length - 1];
  const fps = first.frames != null ? (last.frames - first.frames) / ((samples.length - 2) * 5) : null;
  await ctx.request.post(`https://${KVM}/api/auth/logout`).catch(() => {});
  await ctx.close();
  return { size: last.size, frames: last.frames, dropped: last.dropped, fps_measured: fps && +fps.toFixed(1), line: last.line,
           ok: !!fps && fps > 20 && /H\.264/.test(last.line) };
}
