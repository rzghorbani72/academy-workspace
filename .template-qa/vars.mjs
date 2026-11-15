import { writeFileSync } from 'node:fs';
const { buildThemeCssVariables } = await import('/home/rayan/Develope/Academy/edusphere/lib/theme-apply.ts');
const themes = {
  green: { primary_color: '#0f8a5f', secondary_color: '#10231b', accent_color: '#f4b400', background_color: '#f6f8f5', dark_mode: false, border_radius_style: 'rounded' },
  purple: { primary_color: '#7c3aed', secondary_color: '#1b1033', accent_color: '#f97316', background_color: '#faf8ff', dark_mode: false, border_radius_style: 'soft' },
  dark: { primary_color: '#3b82f6', secondary_color: '#0b1220', accent_color: '#22d3ee', background_color: '#0b1018', dark_mode: true, border_radius_style: 'rounded' },
};
const out = {};
for (const [k, t] of Object.entries(themes)) out[k] = buildThemeCssVariables(t);
writeFileSync(process.argv[2], JSON.stringify(out));
console.log(Object.keys(out.green).length, 'vars', out.dark['--theme-background'], out.dark['--theme-foreground']);
