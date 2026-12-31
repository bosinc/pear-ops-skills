#!/usr/bin/env node
import crypto from 'node:crypto';
import fs from 'node:fs';
import path from 'node:path';
import { execFileSync } from 'node:child_process';

const ROOT = process.cwd();
const MANIFEST = 'skills-version.json';
const DEFAULT_CATALOG = [
  'pear-ops-check/SKILL.md',
  'pear-ops-help/SKILL.md',
  'pear-ops-login/SKILL.md',
  'pear-ops-login/scripts/pear-ops-client.mjs',
  'pear-ops-maintain-atetendees-note/SKILL.md',
];

function fail(message) {
  console.error(`release-tools: ${message}`);
  process.exitCode = 1;
}

function git(...args) {
  return execFileSync('git', args, { cwd: ROOT, encoding: 'utf8', stdio: ['ignore', 'pipe', 'ignore'] }).trim();
}

function parseArgs(argv) {
  const [command, ...rest] = argv;
  const options = {};
  for (let i = 0; i < rest.length; i += 1) {
    const arg = rest[i];
    if (arg === '--catalog' || arg === '--output' || arg === '--base') options[arg.slice(2)] = rest[++i];
    else if (arg === '--help' || arg === '-h') options.help = true;
    else throw new Error(`unknown option ${arg}`);
  }
  return { command, options };
}

function catalogFrom(options) {
  return (options.catalog ? options.catalog.split(',') : DEFAULT_CATALOG)
    .map((value) => value.trim())
    .filter(Boolean);
}

function semver(value) {
  const match = /^(0|[1-9]\d*)\.(0|[1-9]\d*)\.(0|[1-9]\d*)$/.exec(value);
  return match ? match.slice(1).map(Number) : null;
}

function compareVersions(left, right) {
  const a = semver(left);
  const b = semver(right);
  if (!a || !b) throw new Error(`invalid semver (${left} or ${right})`);
  return a[0] - b[0] || a[1] - b[1] || a[2] - b[2];
}

function readManifest(file = path.join(ROOT, MANIFEST)) {
  const manifest = JSON.parse(fs.readFileSync(file, 'utf8'));
  if (!semver(manifest.version) || !Array.isArray(manifest.skills)) throw new Error(`${MANIFEST} has invalid shape`);
  return manifest;
}

function digest(content) {
  return crypto.createHash('sha256').update(content).digest('hex');
}

function entriesFor(catalog, read) {
  const grouped = new Map();
  for (const sourcePath of catalog) {
    const pieces = sourcePath.split('/');
    if (pieces.length < 2 || !pieces[0].startsWith('pear-ops-')) throw new Error(`catalog path must belong to a pear-ops-* skill: ${sourcePath}`);
    const name = pieces.shift();
    const relativePath = pieces.join('/');
    const content = read(sourcePath);
    if (content === null) throw new Error(`catalogued file is unavailable: ${sourcePath}`);
    if (!grouped.has(name)) grouped.set(name, []);
    grouped.get(name).push({ path: relativePath, sha256: digest(content) });
  }
  return [...grouped].sort(([a], [b]) => a.localeCompare(b)).map(([name, files]) => ({
    name,
    files: files.sort((a, b) => a.path.localeCompare(b.path)),
  }));
}

function generatedManifest(catalog, version, read) {
  return { version, skills: entriesFor(catalog, read) };
}

function workingTreeReader(sourcePath) {
  const absolute = path.join(ROOT, sourcePath);
  return fs.existsSync(absolute) ? fs.readFileSync(absolute) : null;
}

function committedReader(ref) {
  return (sourcePath) => {
    try {
      return Buffer.from(execFileSync('git', ['show', `${ref}:${sourcePath}`], { cwd: ROOT }));
    } catch {
      return null;
    }
  };
}

function sameJson(left, right) {
  return JSON.stringify(left) === JSON.stringify(right);
}

function outputPath(value) {
  return path.resolve(ROOT, value || MANIFEST);
}

function writeManifest(file, manifest) {
  fs.writeFileSync(file, `${JSON.stringify(manifest, null, 2)}\n`);
}

function showHelp() {
  console.log(`Usage: node release-tools/manifest.mjs <generate|check|verify-push> [options]\n\nOptions:\n  --catalog a,b,c  Override the explicit source catalog (tests/tooling only)\n  --output path    Output manifest for generate\n  --base ref       Base commit for verify-push\n`);
}

function resolveBase(requested) {
  if (requested && !/^0+$/.test(requested)) return requested;
  for (const candidate of ['origin/main', 'main', 'HEAD~1']) {
    try { git('rev-parse', '--verify', candidate); return candidate; } catch { /* try next */ }
  }
  return null;
}

function changedCatalogFiles(base, catalog) {
  if (!base) return catalog;
  const changed = git('diff', '--name-only', `${base}..HEAD`).split('\n').filter(Boolean);
  return catalog.filter((file) => changed.includes(file));
}

function verifyPush(options, catalog) {
  const base = resolveBase(options.base);
  const headManifest = generatedManifest(catalog, readManifest().version, committedReader('HEAD'));
  const committedManifest = readManifest();
  if (!sameJson(headManifest, committedManifest)) throw new Error(`${MANIFEST} is stale for committed source blobs at HEAD`);
  const changed = changedCatalogFiles(base, catalog);
  if (!changed.length) return;
  if (!base) throw new Error('cannot verify semver increment: no base commit is available');
  let baseManifest;
  try { baseManifest = JSON.parse(git('show', `${base}:${MANIFEST}`)); } catch { return; }
  if (compareVersions(committedManifest.version, baseManifest.version) <= 0) {
    throw new Error(`${MANIFEST} version must increase when catalogued payload changes (${baseManifest.version} -> ${committedManifest.version})`);
  }
}

try {
  const { command, options } = parseArgs(process.argv.slice(2));
  if (options.help || !command) { showHelp(); process.exit(0); }
  const catalog = catalogFrom(options);
  if (command === 'generate') {
    const existing = fs.existsSync(outputPath(options.output)) ? readManifest(outputPath(options.output)) : { version: '0.0.0' };
    writeManifest(outputPath(options.output), generatedManifest(catalog, existing.version, workingTreeReader));
  } else if (command === 'check') {
    const actual = readManifest();
    const expected = generatedManifest(catalog, actual.version, workingTreeReader);
    if (!sameJson(actual, expected)) throw new Error(`${MANIFEST} is stale`);
  } else if (command === 'verify-push') {
    verifyPush(options, catalog);
  } else {
    throw new Error(`unknown command ${command}`);
  }
} catch (error) {
  fail(error instanceof Error ? error.message : String(error));
}
