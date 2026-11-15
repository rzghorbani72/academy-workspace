#!/usr/bin/env node
import { spawnSync } from 'node:child_process';
import { existsSync, readFileSync, writeFileSync } from 'node:fs';
import { dirname, join } from 'node:path';
import { fileURLToPath } from 'node:url';

const ROOT = join(dirname(fileURLToPath(import.meta.url)), '..');
const APPS = ['Backend', 'AdminPanel', 'edusphere'];
const REGISTRY = process.env.AUDIT_REGISTRY ?? 'https://registry.npmjs.org';
const BLOCKING = new Set(['high', 'critical']);
const START = '# audit-overrides:start';
const END = '# audit-overrides:end';

const args = process.argv.slice(2);
const fix = args.includes('--fix');
const apps = args.filter((a) => !a.startsWith('--'));
const targets = apps.length ? apps : APPS;

const pnpm = (cwd, cmdArgs) =>
  spawnSync('pnpm', [...cmdArgs, '--registry', REGISTRY], {
    cwd,
    encoding: 'utf8',
    maxBuffer: 64 * 1024 * 1024,
  });

const readAdvisories = (cwd) => {
  const { stdout } = pnpm(cwd, ['audit', '--prod', '--json']);
  try {
    return Object.values(JSON.parse(stdout).advisories ?? {}).filter((a) =>
      BLOCKING.has(a.severity),
    );
  } catch {
    throw new Error(`Audit failed in ${cwd}. Is ${REGISTRY} reachable?`);
  }
};

const patchedFloor = (range) => /^>=(\d+\.\d+\.\d+)$/.exec(range)?.[1] ?? null;
const compare = (a, b) => {
  const [x, y] = [a, b].map((v) => v.split('.').map(Number));
  const i = x.findIndex((n, idx) => n !== y[idx]);
  return i === -1 ? 0 : x[i] - y[i];
};

const versionCache = new Map();
const publishedVersions = (name) => {
  if (!versionCache.has(name)) {
    const { stdout } = spawnSync('npm', ['view', name, 'versions', '--json', '--registry', REGISTRY], {
      encoding: 'utf8',
      maxBuffer: 64 * 1024 * 1024,
    });
    try {
      versionCache.set(name, [JSON.parse(stdout)].flat());
    } catch {
      versionCache.set(name, []);
    }
  }
  return versionCache.get(name);
};

const isPublished = (name, floor) =>
  publishedVersions(name).some(
    (v) => /^\d+\.\d+\.\d+$/.test(v) && v.split('.')[0] === floor.split('.')[0] && compare(v, floor) >= 0,
  );

const buildOverrides = (advisories) => {
  const floors = new Map();
  for (const { module_name: name, patched_versions: patched } of advisories) {
    const floor = patchedFloor(patched);
    if (!floor || !isPublished(name, floor)) continue;
    const key = `${name}@>=${floor.split('.')[0]}.0.0 <`;
    const current = floors.get(key);
    if (!current || compare(floor, current) > 0) floors.set(key, floor);
  }
  return [...floors].map(([key, floor]) => [`${key}${floor}`, `^${floor}`]);
};

const writeOverrides = (cwd, entries) => {
  const file = join(cwd, 'pnpm-workspace.yaml');
  const current = existsSync(file) ? readFileSync(file, 'utf8') : '';
  const kept = current.replace(new RegExp(`\\n?${START}[\\s\\S]*?${END}\\n?`), '\n').trimEnd();
  const block = entries.length
    ? `\n${START}\noverrides:\n${entries.map(([k, v]) => `  '${k}': '${v}'`).join('\n')}\n${END}\n`
    : '\n';
  writeFileSync(file, `${kept}${block}`);
};

const report = (app, advisories) => {
  const rows = new Map(advisories.map((a) => [`${a.module_name} ${a.vulnerable_versions}`, a]));
  console.log(`\n${app}: ${rows.size} high/critical`);
  for (const a of rows.values()) {
    console.log(`  ${a.severity.padEnd(8)} ${a.module_name} ${a.vulnerable_versions} -> ${a.patched_versions}`);
  }
};

let blocking = 0;
for (const app of targets) {
  const cwd = join(ROOT, app);
  let advisories = readAdvisories(cwd);
  if (fix && advisories.length) {
    writeOverrides(cwd, buildOverrides(advisories));
    pnpm(cwd, ['dedupe']);
    advisories = readAdvisories(cwd);
  }
  report(app, advisories);
  blocking += advisories.length;
}

console.log(blocking ? `\n${blocking} blocking advisories left.` : '\nNo high/critical advisories.');
process.exit(blocking ? 1 : 0);
