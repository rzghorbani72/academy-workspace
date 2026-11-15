# Template QA scripts (not committed; workspace root is not a git repo)

Needs: edusphere dev on :5000, Backend on :3000. Pass vars.json as an absolute path (scripts `require` it).

- `node shoot.cjs <outDir> <tag> <template...>` - desktop 1440 + mobile 390 full-page shots, reduced motion.
- `node vars.mjs vars.json` - real theme vars (lib/theme-apply.ts) for green / purple / dark test palettes.
- `node shoot-theme.cjs vars.json <outDir> green,purple,dark <template...>` - shots with those palettes injected.
- `node axe.cjs vars.json <axe.min.js> <template...>` - axe color-contrast on preset + 3 palettes.
  axe path: edusphere/node_modules/.pnpm/axe-core@4.11.0/node_modules/axe-core/axe.min.js
- `node shoot-url.cjs "<url>|<out.png>" ...` - first-viewport shot of any URL (real academies: /demo-showcase, /h-mujo3wis-0).
- `shots/before/` - BEFORE screenshots of all 21 templates (hero-only five are blank: need ?heroStyle=).
