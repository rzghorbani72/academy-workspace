const { chromium } = require('/home/rayan/Develope/Academy/edusphere/node_modules/@playwright/test');
const vars = require(process.argv[2]);
const [,,, outDir, themesArg, ...names] = process.argv;
(async () => {
  const browser = await chromium.launch({ channel: 'chrome' });
  for (const name of names) for (const theme of themesArg.split(',')) {
    for (const [label, width, height] of [['desktop', 1440, 900], ['mobile', 390, 844]]) {
      const ctx = await browser.newContext({ viewport: { width, height }, reducedMotion: 'reduce' });
      const page = await ctx.newPage();
      await page.goto(`http://localhost:5000/preview/blocks?template=${name}${process.env.Q || ""}`, { waitUntil: 'networkidle', timeout: 90000 });
      await page.evaluate((v) => {
        const el = document.querySelector('[data-theme-canvas]');
        for (const [k, val] of Object.entries(v)) el.style.setProperty(k, val);
        el.style.backgroundColor = v['--theme-background'];
        el.style.color = v['--theme-foreground'];
        document.body.style.backgroundColor = v['--theme-background'];
      }, vars[theme]);
      await page.waitForTimeout(500);
      await page.screenshot({ path: `${outDir}/${name}-${theme}-${label}.png`, fullPage: true });
      await ctx.close();
    }
    console.log('ok', name, theme);
  }
  await browser.close();
})().catch(e => { console.error(e); process.exit(1); });
