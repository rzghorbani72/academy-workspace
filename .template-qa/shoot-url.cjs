const { chromium } = require('/home/rayan/Develope/Academy/edusphere/node_modules/@playwright/test');
(async () => {
  const browser = await chromium.launch({ channel: 'chrome' });
  for (const [url, out] of process.argv.slice(2).map((a) => a.split('|'))) {
    const page = await browser.newPage({ viewport: { width: 1440, height: 900 }, reducedMotion: 'reduce' });
    await page.goto(url, { waitUntil: 'load', timeout: 180000 }); await page.waitForTimeout(2000);
    await page.screenshot({ path: out, fullPage: false }); await page.close(); console.log('ok', out);
  }
  await browser.close();
})();
