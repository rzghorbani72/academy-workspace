const { chromium } = require('/home/rayan/Develope/Academy/edusphere/node_modules/@playwright/test');
const [,, outDir, tag, ...names] = process.argv;
const extra = process.env.Q || '';
(async () => {
  const browser = await chromium.launch({ channel: 'chrome' });
  for (const name of names) {
    for (const [label, width, height] of [['desktop', 1440, 900], ['mobile', 390, 844]]) {
      const ctx = await browser.newContext({ viewport: { width, height }, reducedMotion: 'reduce', colorScheme: process.env.SCHEME || 'light' });
      const page = await ctx.newPage();
      await page.goto(`http://localhost:5000/preview/blocks?template=${name}${extra}`, { waitUntil: 'networkidle', timeout: 90000 });
      await page.waitForTimeout(800);
      await page.screenshot({ path: `${outDir}/${name}-${tag}-${label}.png`, fullPage: true });
      await ctx.close();
      console.log('ok', name, label);
    }
  }
  await browser.close();
})().catch(e => { console.error(e); process.exit(1); });
