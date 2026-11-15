const { chromium } = require('/home/rayan/Develope/Academy/edusphere/node_modules/@playwright/test');
const fs = require('fs');
const vars = require(process.argv[2]); const axe = fs.readFileSync(process.argv[3], 'utf8');
const names = process.argv.slice(4);
(async () => {
  const browser = await chromium.launch({ channel: 'chrome' });
  for (const name of names) for (const theme of ['preset', 'green', 'purple', 'dark']) {
    const page = await browser.newPage({ viewport: { width: 1440, height: 900 }, reducedMotion: 'reduce' });
    await page.goto(`http://localhost:5000/preview/blocks?template=${name}${process.env.Q || ""}`, { waitUntil: 'load', timeout: 180000 });
    if (theme !== 'preset') await page.evaluate((v) => { const el = document.querySelector('[data-theme-canvas]'); for (const [k, val] of Object.entries(v)) el.style.setProperty(k, val); }, vars[theme]);
    await page.waitForTimeout(1500); await page.addScriptTag({ content: axe });
    const res = await page.evaluate(async () => (await window.axe.run(document.querySelector('[data-theme-canvas]'), { runOnly: ['color-contrast'] })).violations);
    const nodes = res.flatMap((v) => v.nodes.map((n) => `${n.target.join(' ')} :: ${(n.any[0]?.data?.contrastRatio)} fg ${(n.any[0]?.data?.fgColor)} bg ${(n.any[0]?.data?.bgColor)} | ${n.html.slice(0, 90)}`));
    console.log(`== ${name} ${theme}: ${nodes.length}`); nodes.slice(0, 12).forEach((n) => console.log('  ', n));
    await page.close();
  }
  await browser.close();
})();
