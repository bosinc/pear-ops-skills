import test from 'node:test';
import assert from 'node:assert/strict';
import crypto from 'node:crypto';
import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import { execFileSync, spawnSync } from 'node:child_process';
import { fileURLToPath } from 'node:url';

const repoRoot = path.resolve(path.dirname(fileURLToPath(import.meta.url)), '../..');
const manifestTool = path.join(repoRoot, 'release-tools/manifest.mjs');

function git(cwd, ...args) {
  return execFileSync('git', args, { cwd, encoding: 'utf8' }).trim();
}

function fixtureRepo() {
  const cwd = fs.mkdtempSync(path.join(os.tmpdir(), 'pear-ops-release-'));
  git(cwd, 'init', '-q');
  git(cwd, 'config', 'user.email', 'test@example.invalid');
  git(cwd, 'config', 'user.name', 'Test');
  fs.mkdirSync(path.join(cwd, 'pear-ops-one'), { recursive: true });
  fs.mkdirSync(path.join(cwd, 'pear-ops-login/scripts'), { recursive: true });
  fs.writeFileSync(path.join(cwd, 'pear-ops-one/SKILL.md'), 'one\n');
  fs.writeFileSync(path.join(cwd, 'pear-ops-login/SKILL.md'), 'login\n');
  fs.writeFileSync(path.join(cwd, 'pear-ops-login/scripts/pear-ops-client.mjs'), 'client\n');
  fs.writeFileSync(path.join(cwd, 'skills-version.json'), '{"version":"1.0.0","skills":[]}\n');
  git(cwd, 'add', '.');
  git(cwd, 'commit', '-qm', 'initial');
  return cwd;
}

function run(cwd, args) {
  return spawnSync(process.execPath, [manifestTool, ...args], { cwd, encoding: 'utf8' });
}

const catalog = 'pear-ops-one/SKILL.md,pear-ops-login/SKILL.md,pear-ops-login/scripts/pear-ops-client.mjs';

test('generate writes only the explicitly catalogued source files with lowercase SHA-256 digests', () => {
  const cwd = fixtureRepo();
  const result = run(cwd, ['generate', '--catalog', catalog]);
  assert.equal(result.status, 0, result.stderr);
  const manifest = JSON.parse(fs.readFileSync(path.join(cwd, 'skills-version.json'), 'utf8'));
  assert.deepEqual(manifest, {
    version: '1.0.0',
    skills: [
      { name: 'pear-ops-login', files: [
        { path: 'scripts/pear-ops-client.mjs', sha256: crypto.createHash('sha256').update('client\n').digest('hex') },
        { path: 'SKILL.md', sha256: crypto.createHash('sha256').update('login\n').digest('hex') },
      ] },
      { name: 'pear-ops-one', files: [{ path: 'SKILL.md', sha256: crypto.createHash('sha256').update('one\n').digest('hex') }] },
    ],
  });
});

test('check rejects a stale manifest but ignores untracked files', () => {
  const cwd = fixtureRepo();
  assert.equal(run(cwd, ['generate', '--catalog', catalog]).status, 0);
  fs.writeFileSync(path.join(cwd, 'untracked-generated.js'), 'does not count\n');
  assert.equal(run(cwd, ['check', '--catalog', catalog]).status, 0);
  fs.appendFileSync(path.join(cwd, 'pear-ops-one/SKILL.md'), 'changed\n');
  const stale = run(cwd, ['check', '--catalog', catalog]);
  assert.notEqual(stale.status, 0);
  assert.match(stale.stderr, /stale/i);
});

test('verify-push requires a semver increase when a catalogued committed payload changes', () => {
  const cwd = fixtureRepo();
  assert.equal(run(cwd, ['generate', '--catalog', catalog]).status, 0);
  git(cwd, 'add', 'skills-version.json');
  git(cwd, 'commit', '-qm', 'manifest');
  const base = git(cwd, 'rev-parse', 'HEAD');
  fs.writeFileSync(path.join(cwd, 'pear-ops-one/SKILL.md'), 'changed\n');
  git(cwd, 'add', 'pear-ops-one/SKILL.md');
  git(cwd, 'commit', '-qm', 'payload');
  assert.equal(run(cwd, ['generate', '--catalog', catalog]).status, 0);
  git(cwd, 'add', 'skills-version.json');
  git(cwd, 'commit', '-qm', 'updated manifest');
  const blocked = run(cwd, ['verify-push', '--base', base, '--catalog', catalog]);
  assert.notEqual(blocked.status, 0);
  assert.match(blocked.stderr, /version.*increase/i);
  const manifest = JSON.parse(fs.readFileSync(path.join(cwd, 'skills-version.json'), 'utf8'));
  manifest.version = '1.1.0';
  fs.writeFileSync(path.join(cwd, 'skills-version.json'), `${JSON.stringify(manifest, null, 2)}\n`);
  git(cwd, 'add', 'skills-version.json');
  git(cwd, 'commit', '-qm', 'version');
  const allowed = run(cwd, ['verify-push', '--base', base, '--catalog', catalog]);
  assert.equal(allowed.status, 0, allowed.stderr);
});
