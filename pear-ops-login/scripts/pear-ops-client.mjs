#!/usr/bin/env node
/**
 * Local-only Pear Ops runtime.
 *
 * This is the only component allowed to read .pear-ops-assitant. Skills must
 * call this file and must never inspect the encrypted files themselves.
 * It is intentionally release-only and uses Node's built-in crypto/fetch APIs.
 */

import crypto from 'node:crypto';
import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import { spawnSync } from 'node:child_process';

const STORE_DIR = path.join(os.homedir(), '.pear-ops-assitant');
const DEFAULT_ENVIRONMENT = 'release';
const API_BASES = {
  release: 'https://release.katana-api.1m.app',
  production: 'https://katana-api.1m.app',
};
const WEB_ORIGINS = {
  release: 'https://release.pear.us',
  production: 'https://pear.us',
};
const CHECK_FRESH_MS = 5 * 60 * 1000;
const KEYCHAIN_SERVICE = 'pear-ops-assitant.release.encryption-key';
const KEYCHAIN_ACCOUNT = os.userInfo().username;
const PUBLIC_KEY_B64 =
  'MIIBIjANBgkqhkiG9w0BAQEFAAOCAQ8AMIIBCgKCAQEAzsI6G8+T++RJ+4sg7L3Vo0V6xED4UfK9QgaqwYJQXCFcmcn/Gpp0EcsTq3VX9JQmxz2fFnSzkfslDIz8BK23CzALIa7TW+n/7BSvpIyCjRc4NnpTz2UIe5AhNxLyE7d7rvzC8t8ttBcgMSMPLPW7xTImWq8XDTabar4KqLh75nmR+LZU9fmUZZq9+x9He8pqUJpfxOQxstmksPPm1+BlH7LTm6mHcvsk57VZ2KheLIRF/bsQb6iancRWt88NDRAnQY9wi67ZYj0aC+W0C8Z2O5frBO8BpIM0gcoGaiFRa7+6uoV6XlG8sTml4KL/6N1NfjI+6l2i3bHewUlP4i6niQIDAQAB';

const FILES = {
  credentials: path.join(STORE_DIR, 'credentials.enc'),
  session: path.join(STORE_DIR, 'session.enc'),
  config: path.join(STORE_DIR, 'config.enc'),
  pending: path.join(STORE_DIR, 'pending-plan.enc'),
  authorization: path.join(STORE_DIR, 'write-authorization.enc'),
  accessCheck: path.join(STORE_DIR, 'access-check.enc'),
};
const APP_FILES = {
  profiles: path.join(STORE_DIR, 'profiles.enc'),
  active: path.join(STORE_DIR, 'active.enc'),
};

const DEFAULT_CONFIG = {
  activityId: 'a48f7d6d-3314-46f9-b215-026f7adf1f68',
  productIds: [
    'bd99429c-3092-41a0-bd2a-0a7995a1ffd9',
    'f301a949-35fe-4d2a-8fa5-a51dcc6e2f2e',
    '906d70db-5845-4764-9039-14151e0e8640',
    '35267b0b-339b-43e8-a188-9f9545d564c1',
    'aaaefc51-bd72-4b54-aa5e-e05139ccc926',
    'a2b954cc-456d-420e-82a9-68d0f602b1b2',
    '3e239c9a-9f1f-4fb1-9216-7de64e9b75c1',
  ],
};

class SafeError extends Error {}

function fail(message) {
  throw new SafeError(message);
}

function ensureStoreDirectory() {
  fs.mkdirSync(STORE_DIR, { recursive: true, mode: 0o700 });
  fs.chmodSync(STORE_DIR, 0o700);
}

function keychainKey() {
  const result = spawnSync(
    '/usr/bin/security',
    ['find-generic-password', '-s', KEYCHAIN_SERVICE, '-a', KEYCHAIN_ACCOUNT, '-w'],
    { encoding: 'utf8', stdio: ['ignore', 'pipe', 'ignore'] },
  );
  if (result.status !== 0 || typeof result.stdout !== 'string') {
    fail(
      'Secure Keychain key unavailable. Create the generic password item in macOS Keychain Access before using Pear Ops.',
    );
  }
  const key = Buffer.from(result.stdout.trim(), 'base64');
  if (key.length !== 32) fail('Secure Keychain key is invalid; Pear Ops setup must be repaired locally.');
  return key;
}

function encrypt(value) {
  const key = keychainKey();
  const iv = crypto.randomBytes(12);
  const cipher = crypto.createCipheriv('aes-256-gcm', key, iv);
  const ciphertext = Buffer.concat([cipher.update(JSON.stringify(value), 'utf8'), cipher.final()]);
  return JSON.stringify({
    version: 1,
    algorithm: 'aes-256-gcm',
    iv: iv.toString('base64'),
    tag: cipher.getAuthTag().toString('base64'),
    ciphertext: ciphertext.toString('base64'),
  });
}

function decrypt(file) {
  if (!fs.existsSync(file)) return null;
  return JSON.parse(fs.readFileSync(file, 'utf8'));
}

function appActiveProfile() {
  const database = decrypt(APP_FILES.profiles);
  const marker = decrypt(APP_FILES.active);
  const credentials = database?.credentials;
  if (!Array.isArray(credentials) || !marker?.credentialID) return null;
  const stored = credentials.find((item) => item?.profile?.id === marker.credentialID);
  const profile = stored?.profile;
  if (!profile) return null;
  return {
    account: profile.email,
    environment: profile.environment,
    provider: profile.provider,
    accessToken: profile.session?.accessToken ?? null,
    refreshToken: profile.session?.refreshToken ?? null,
    accessTokenExpiresAt: profile.session?.expiresAt
      ? new Date(profile.session.expiresAt).getTime()
      : null,
  };
}

function runtimeCredentials() {
  return decrypt(FILES.credentials) ?? appActiveProfile();
}

function runtimeSession() {
  return decrypt(FILES.session) ?? appActiveProfile();
}

function writeEncrypted(file, value) {
  ensureStoreDirectory();
  const temporary = `${file}.${process.pid}.${crypto.randomBytes(8).toString('hex')}.tmp`;
  const content = JSON.stringify(value);
  const fd = fs.openSync(temporary, 'wx', 0o600);
  try {
    fs.writeFileSync(fd, content, 'utf8');
    fs.fsyncSync(fd);
    fs.fchmodSync(fd, 0o600);
  } finally {
    fs.closeSync(fd);
  }
  fs.renameSync(temporary, file);
  fs.chmodSync(file, 0o600);
}

function readStdinJson() {
  const input = fs.readFileSync(0, 'utf8');
  if (!input.trim()) return {};
  try {
    return JSON.parse(input);
  } catch {
    fail('Input must be valid JSON.');
  }
}

function invalidateSessionState() {
  for (const file of [FILES.session, FILES.accessCheck, FILES.authorization, FILES.pending, `${FILES.pending}.lock`]) {
    fs.rmSync(file, { force: true });
  }
}

function normalizeEmail(value) {
  return typeof value === 'string' ? value.trim().toLowerCase() : '';
}

function scopeHash(matches) {
  const scope = matches
    .map((match) => ({ email: match.email, note: match.note, type: match.type, affectedCount: match.affectedCount }))
    .sort((left, right) => left.email.localeCompare(right.email));
  return crypto.createHash('sha256').update(JSON.stringify(scope), 'utf8').digest('hex');
}

function requestedScopeHash(emails, note, replace) {
  return crypto
    .createHash('sha256')
    .update(JSON.stringify({ emails: [...emails].sort(), note, replace }), 'utf8')
    .digest('hex');
}

function sameIdSet(left, right) {
  if (!Array.isArray(left) || !Array.isArray(right)) return false;
  const a = [...left].map(String).sort();
  const b = [...right].map(String).sort();
  return a.length === b.length && a.every((value, index) => value === b[index]);
}

function expiresAt(token) {
  try {
    const [, encoded] = token.split('.');
    const payload = JSON.parse(Buffer.from(encoded.replace(/-/g, '+').replace(/_/g, '/'), 'base64url').toString('utf8'));
    return Number.isFinite(payload.exp) ? Number(payload.exp) * 1000 : 0;
  } catch {
    return 0;
  }
}

function isUsableToken(token) {
  return typeof token === 'string' && expiresAt(token) > Date.now() + 30_000;
}

function isUsableSession(session) {
  return Boolean(session?.accessToken) && (
    isUsableToken(session.accessToken)
    || (Number.isFinite(session.accessTokenExpiresAt) && session.accessTokenExpiresAt > Date.now() + 30_000)
  );
}

function tokenFingerprint(token) {
  return crypto.createHash('sha256').update(token, 'utf8').digest('hex');
}

function jsonData(payload) {
  return payload && typeof payload === 'object' && 'data' in payload ? payload.data : payload;
}

function runtimeEnvironment() {
  const credentials = runtimeCredentials();
  const environment = credentials?.environment ?? DEFAULT_ENVIRONMENT;
  if (!Object.hasOwn(API_BASES, environment)) fail('Pear Ops environment is invalid.');
  return environment;
}

function runtimeProvider() {
  const credentials = runtimeCredentials();
  return credentials?.provider ?? 'katana-web';
}

function apiRequestBase(environment) {
  return API_BASES[environment];
}

function apiRequest(method, route, token, body) {
  return apiRequestForEnvironment(runtimeEnvironment(), method, route, token, body);
}

async function apiRequestForEnvironment(environment, method, route, token, body) {
  if (!route.startsWith('/') || route.startsWith('//') || route.includes('://')) fail('Only approved release API routes are allowed.');
  const headers = {
    accept: 'application/json',
    'accept-language': 'zh-CN,zh;q=0.9',
    from: 'client',
    origin: WEB_ORIGINS[environment],
    referer: `${WEB_ORIGINS[environment]}/`,
    timezone: 'Asia/Shanghai',
  };
  if (token) headers.authorization = `Bearer ${token}`;
  if (body !== undefined) headers['content-type'] = 'application/json';
  const controller = new AbortController();
  const timeout = setTimeout(() => controller.abort(), 30_000);
  let response;
  try {
      response = await fetch(`${apiRequestBase(environment)}${route}`, {
      method,
      headers,
      body: body === undefined ? undefined : JSON.stringify(body),
      redirect: 'manual',
      signal: controller.signal,
    });
  } catch {
    fail('Pear API network request failed; no operation was replayed.');
  } finally {
    clearTimeout(timeout);
  }
  const text = await response.text();
  let payload;
  try {
    payload = text ? JSON.parse(text) : null;
  } catch {
    payload = null;
  }
  return { status: response.status, payload };
}

function assertSuccess(result, context) {
  if (result.status === 401) {
    invalidateSessionState();
    fail('LOGIN_REQUIRED');
  }
  if (result.status === 403) fail('PERMISSION_DENIED');
  if (result.status < 200 || result.status >= 300) fail(`${context} failed; no operation was replayed.`);
  return result.payload;
}

function mixedCaseMd5(rawPassword) {
  const lower = crypto.createHash('md5').update(rawPassword, 'utf8').digest('hex');
  let result = '';
  for (let index = 0; index < lower.length; index += 1) {
    result += index % 2 === 0 ? lower[index] : lower[index].toUpperCase();
  }
  return result;
}

function encryptWirePassword(wirePassword, nonce) {
  const publicKey = crypto.createPublicKey({ key: Buffer.from(PUBLIC_KEY_B64, 'base64'), format: 'der', type: 'spki' });
  return crypto
    .publicEncrypt(
      { key: publicKey, padding: crypto.constants.RSA_PKCS1_OAEP_PADDING, oaepHash: 'sha256' },
      Buffer.from(`${wirePassword}${nonce}`, 'utf8'),
    )
    .toString('base64');
}

function readHiddenPassword() {
  // The dialog keeps a non-technical operator's password out of chat, shell history,
  // command arguments, and terminal output. The value is captured only in this process.
  const dialog = spawnSync(
    '/usr/bin/osascript',
    [
      '-e',
      'display dialog "Pear Ops password" default answer "" with hidden answer buttons {"Cancel", "OK"} default button "OK"',
      '-e',
      'text returned of result',
    ],
    { encoding: 'utf8', stdio: ['ignore', 'pipe', 'ignore'] },
  );
  if (dialog.status === 0 && typeof dialog.stdout === 'string') {
    return dialog.stdout.endsWith('\n') ? dialog.stdout.slice(0, -1) : dialog.stdout;
  }
  if (!process.stdin.isTTY) fail('Secure password input was cancelled or is unavailable; never paste a password into chat.');
  fail('Secure password input was cancelled.');
}

async function login() {
  const credentials = runtimeCredentials();
  const environment = credentials?.environment ?? DEFAULT_ENVIRONMENT;
  if (!Object.hasOwn(API_BASES, environment)) fail('Pear Ops environment is invalid.');
  const existing = runtimeSession();
  const sameAccount = Boolean(
    credentials?.account && existing?.account && normalizeEmail(credentials.account) === normalizeEmail(existing.account),
  );
  if (existing && (!sameAccount || existing.environment !== environment)) invalidateSessionState();
  if (sameAccount && existing.environment === environment && isUsableToken(existing.accessToken)) {
    print({ ok: true, account: existing.account, action: 'already-logged-in' });
    return;
  }
  if (sameAccount && existing.environment === environment && existing.refreshToken) {
    const refreshed = await refresh(existing);
    if (refreshed) {
      print({ ok: true, account: refreshed.account, action: 'refreshed' });
      return;
    }
  }
  if (!credentials?.account || !credentials?.wirePassword) fail('No encrypted Pear Ops credentials are configured.');
  const challenge = assertSuccess(await apiRequest('POST', '/auth/password-nonce'), 'Password challenge');
  const nonce = jsonData(challenge)?.nonce;
  if (typeof nonce !== 'string' || !/^[0-9a-f]{32}$/.test(nonce)) fail('Password challenge response was invalid.');
  const encryptedPassword = encryptWirePassword(credentials.wirePassword, nonce);
  const result = assertSuccess(
    await apiRequest('POST', '/auth/sign-in', undefined, {
      email: normalizeEmail(credentials.account),
      password: encryptedPassword,
      subdomainVanityUrl: '',
    }),
    'Sign-in',
  );
  const data = jsonData(result);
  if (!data || typeof data.token !== 'string' || !isUsableToken(data.token)) fail('Sign-in did not return a usable session.');
  writeEncrypted(FILES.session, {
    environment,
    account: normalizeEmail(credentials.account),
    accessToken: data.token,
    refreshToken: typeof data.refreshToken === 'string' ? data.refreshToken : null,
    accessTokenExpiresAt: expiresAt(data.token),
  });
  print({ ok: true, account: normalizeEmail(credentials.account), action: 'logged-in' });
}

async function refresh(session) {
  if (!session?.refreshToken) return null;
  const result = await apiRequest('GET', '/auth/refreshToken', session.refreshToken);
  if (result.status === 401) invalidateSessionState();
  if (result.status < 200 || result.status >= 300) return null;
  const token = typeof jsonData(result) === 'string' ? jsonData(result) : jsonData(result)?.token;
  if (!isUsableToken(token)) return null;
  const updated = { ...session, accessToken: token, accessTokenExpiresAt: expiresAt(token) };
  writeEncrypted(FILES.session, updated);
  return updated;
}

async function sessionForRead() {
  let session = runtimeSession();
  const credentials = runtimeCredentials();
  if (
    !session ||
    session.environment !== runtimeEnvironment() ||
    !session.account ||
    !credentials?.account ||
    credentials.environment !== runtimeEnvironment() ||
    normalizeEmail(credentials.account) !== normalizeEmail(session.account)
  ) {
    invalidateSessionState();
    fail('LOGIN_REQUIRED');
  }
  if (!isUsableToken(session.accessToken)) session = await refresh(session);
  if (!session || !isUsableToken(session.accessToken)) fail('LOGIN_REQUIRED');
  return session;
}

function activityConfig() {
  const environment = runtimeEnvironment();
  if (environment === 'production') fail('PRODUCTION_ACTIVITY_UNSUPPORTED');
  const existing = decrypt(FILES.config);
  if (
    existing?.activityId &&
    Array.isArray(existing.productIds) &&
    existing.productIds.length &&
    (existing.environment ?? 'release') === environment
  ) return existing;
  writeEncrypted(FILES.config, { ...DEFAULT_CONFIG, environment });
  return { ...DEFAULT_CONFIG, environment };
}

function responseItems(payload) {
  const data = jsonData(payload);
  const totalCount = data?.totalCount;
  if (!Array.isArray(data?.items) || !Number.isSafeInteger(totalCount) || totalCount < 0) return null;
  return { items: data.items, totalCount };
}

async function listAll(session, config, audience, email) {
  const items = [];
  const pageSize = 100;
  let pageNumber = 1;
  let totalCount = 0;
  do {
    const body = {
      pageNumber,
      pageSize,
      q: email,
      productIds: audience === 'GUESTS' ? [] : config.productIds,
      eventId: config.activityId,
      audience,
      aggregateByEmail: audience === 'CUSTOMERS',
    };
    const payload = assertSuccess(await apiRequest('POST', '/product-event/attendees/list', session.accessToken, body), 'Attendee read');
    const page = responseItems(payload);
    if (!page) fail('CONTACT_SCOPE_INCOMPLETE');
    if (totalCount !== 0 && totalCount !== page.totalCount) fail('CONTACT_SCOPE_INCOMPLETE');
    totalCount = page.totalCount;
    items.push(...page.items);
    if (items.length > totalCount) fail('CONTACT_SCOPE_INCOMPLETE');
    pageNumber += 1;
    if (items.length === totalCount) break;
    if (page.items.length === 0) fail('CONTACT_SCOPE_INCOMPLETE');
  } while (true);
  if (items.length !== totalCount) fail('CONTACT_SCOPE_INCOMPLETE');
  return items;
}

function displayName(row) {
  return [row.firstName, row.lastName].filter(Boolean).join(' ').trim() || '未命名联系人';
}

async function check() {
  const session = await sessionForRead();
  const config = activityConfig();
  const result = await apiRequest('POST', '/product-event/attendees/list', session.accessToken, {
    pageNumber: 1,
    pageSize: 1,
    q: '',
    productIds: config.productIds,
    eventId: config.activityId,
    audience: 'ALL',
    aggregateByEmail: true,
  });
  assertSuccess(result, 'Attendee access check');
  const checkId = crypto.randomUUID();
  writeEncrypted(FILES.accessCheck, {
    checkId,
    checkedAt: Date.now(),
    environment: runtimeEnvironment(),
    account: session.account,
    activityId: config.activityId,
    tokenFingerprint: tokenFingerprint(session.accessToken),
  });
  print({ ok: true, state: 'READY_TO_READ', account: session.account });
}

async function setupCredentials(input) {
  const account = normalizeEmail(input.account);
  if (!account || !account.includes('@')) fail('A work account email is required.');
  const environment = typeof input.environment === 'string' ? input.environment : DEFAULT_ENVIRONMENT;
  if (!Object.hasOwn(API_BASES, environment)) fail('Pear Ops environment is invalid.');
  keychainKey();
  const rawPassword = readHiddenPassword();
  if (!rawPassword) fail('Password cannot be empty.');
  writeEncrypted(FILES.credentials, { environment, account, wirePassword: mixedCaseMd5(rawPassword) });
  invalidateSessionState();
  print({ ok: true, account, action: 'credentials-saved' });
}

async function configureActivity(input) {
  if (runtimeEnvironment() === 'production') fail('PRODUCTION_ACTIVITY_UNSUPPORTED');
  const activityId = typeof input.activityId === 'string' ? input.activityId.trim() : '';
  const productIds = Array.isArray(input.productIds) ? input.productIds : [];
  if (!/^[0-9a-f-]{36}$/i.test(activityId) || productIds.length === 0 || productIds.some((id) => !/^[0-9a-f-]{36}$/i.test(id))) {
    fail('Activity configuration is invalid.');
  }
  writeEncrypted(FILES.config, { environment: runtimeEnvironment(), activityId, productIds });
  invalidateSessionState();
  print({ ok: true, action: 'activity-saved' });
}

async function authorizeWrite(input) {
  if (input.confirmation !== '已安全保存') {
    fail('ACCOUNT_CONFIRMATION_REQUIRED');
  }
  const session = await sessionForRead();
  const config = activityConfig();
  const accessCheck = decrypt(FILES.accessCheck);
  if (
    !accessCheck ||
    accessCheck.environment !== runtimeEnvironment() ||
    accessCheck.account !== session.account ||
    accessCheck.activityId !== config.activityId ||
    accessCheck.tokenFingerprint !== tokenFingerprint(session.accessToken) ||
    Date.now() - accessCheck.checkedAt > CHECK_FRESH_MS
  ) {
    fail('FRESH_ACCESS_CHECK_REQUIRED');
  }
  const emails = Array.isArray(input.emails) ? [...new Set(input.emails.map(normalizeEmail).filter(Boolean))] : [];
  const note = typeof input.note === 'string' ? input.note.trim() : null;
  const replace = input.replace === true;
  if (!emails.length || note === null || note.length > 1000) fail('WRITE_SCOPE_REQUIRED');
  const authorizationId = crypto.randomUUID();
  writeEncrypted(FILES.authorization, {
    authorizationId,
    createdAt: Date.now(),
    environment: runtimeEnvironment(),
    account: session.account,
    activityId: config.activityId,
    checkId: accessCheck.checkId,
    requestedScopeHash: requestedScopeHash(emails, note, replace),
    confirmation: input.confirmation,
  });
  print({ ok: true, account: session.account, action: 'write-authorized' });
}

async function planNote(input) {
  const session = await sessionForRead();
  const config = activityConfig();
  const emails = Array.isArray(input.emails) ? [...new Set(input.emails.map(normalizeEmail).filter(Boolean))] : [];
  const note = typeof input.note === 'string' ? input.note.trim() : null;
  const replace = input.replace === true;
  if (!emails.length || note === null || note.length > 1000) fail('Target emails and a note of at most 1000 characters are required.');
  const authorization = decrypt(FILES.authorization);
  if (
    !authorization ||
    authorization.environment !== runtimeEnvironment() ||
    authorization.account !== session.account ||
    authorization.activityId !== config.activityId ||
    authorization.requestedScopeHash !== requestedScopeHash(emails, note, replace) ||
    Date.now() - authorization.createdAt > 5 * 60 * 1000
  ) {
    fail('WRITE_AUTHORIZATION_REQUIRED');
  }
  const matches = [];
  for (const email of emails) {
    const [customers, guests] = await Promise.all([
      listAll(session, config, 'CUSTOMERS', email),
      listAll(session, config, 'GUESTS', email),
    ]);
    const exactCustomers = customers.filter((row) => normalizeEmail(row.email) === email);
    const exactGuests = guests.filter((row) => normalizeEmail(row.email) === email);
    if (exactCustomers.length + exactGuests.length === 0) fail(`NOT_FOUND:${email}`);
    if (exactCustomers.length && exactGuests.length) fail(`AMBIGUOUS:${email}`);
    if (exactCustomers.length !== 1 || exactGuests.length > 1) fail(`AMBIGUOUS:${email}`);
    const row = exactCustomers[0] ?? exactGuests[0];
    if (row.type === 'CUSTOMER' && (!Array.isArray(row.orderIds) || row.orderIds.length === 0)) fail(`INCOMPLETE_TARGET:${email}`);
    if (row.type === 'GUEST' && typeof row.id !== 'string') fail(`INCOMPLETE_TARGET:${email}`);
    const oldNote = row.note ?? null;
    if (oldNote !== note && oldNote !== null && !replace) fail(`REPLACE_REQUIRED:${email}`);
    matches.push({
      email,
      type: row.type,
      name: displayName(row),
      oldNote,
      note,
      affectedCount: row.type === 'CUSTOMER' ? row.orderIds?.length ?? 0 : 1,
      orderIds: row.type === 'CUSTOMER' ? row.orderIds : undefined,
      guestId: row.type === 'GUEST' ? row.id : undefined,
    });
  }
  const planId = crypto.randomUUID();
  writeEncrypted(FILES.pending, {
    planId,
    createdAt: Date.now(),
    environment: runtimeEnvironment(),
    account: session.account,
    activityId: config.activityId,
    authorizationId: authorization.authorizationId,
    checkId: authorization.checkId,
    scopeHash: scopeHash(matches),
    matches,
  });
  print({
    ok: true,
    account: session.account,
    matches: matches.map(({ email, name, oldNote, note: newNote, affectedCount, type }) => ({
      email,
      name,
      oldNote,
      newNote,
      affectedCount,
      type,
      operation: oldNote === newNote ? 'skip' : newNote === '' ? 'clear' : oldNote ? 'replace' : 'add',
    })),
  });
}

async function loadExactMatch(session, config, match) {
  const [customers, guests] = await Promise.all([
    listAll(session, config, 'CUSTOMERS', match.email),
    listAll(session, config, 'GUESTS', match.email),
  ]);
  const exact = [...customers, ...guests].filter((row) => normalizeEmail(row.email) === match.email);
  if (exact.length !== 1 || exact[0].type !== match.type) fail('PREVIEW_STALE');
  return exact[0];
}

async function rereadPlannedMatch(session, config, match) {
  const current = await loadExactMatch(session, config, match);
  if ((current.note ?? null) !== match.oldNote) fail('PREVIEW_STALE');
  if (match.type === 'CUSTOMER' && !sameIdSet(current.orderIds, match.orderIds)) fail('PREVIEW_STALE');
  if (match.type === 'GUEST' && current.id !== match.guestId) fail('PREVIEW_STALE');
}

async function writeNoteLocked(input) {
  if (input.confirmation !== '确认写入') fail('CONFIRMATION_REQUIRED');
  const pending = decrypt(FILES.pending);
  if (!pending || Date.now() - pending.createdAt > 10 * 60 * 1000) fail('PLAN_EXPIRED');
  const session = await sessionForRead();
  if (session.account !== pending.account) fail('ACCOUNT_CHANGED');
  if (pending.writeStartedAt) fail('PLAN_ALREADY_USED');
  const authorization = decrypt(FILES.authorization);
  const accessCheck = decrypt(FILES.accessCheck);
  if (
    !authorization ||
    authorization.authorizationId !== pending.authorizationId ||
    authorization.checkId !== pending.checkId ||
    authorization.environment !== runtimeEnvironment() ||
    authorization.account !== session.account ||
    authorization.activityId !== pending.activityId ||
    !accessCheck ||
    accessCheck.checkId !== pending.checkId ||
    accessCheck.environment !== runtimeEnvironment() ||
    accessCheck.account !== session.account ||
    accessCheck.activityId !== pending.activityId ||
    accessCheck.tokenFingerprint !== tokenFingerprint(session.accessToken) ||
    Date.now() - authorization.createdAt > CHECK_FRESH_MS ||
    Date.now() - accessCheck.checkedAt > CHECK_FRESH_MS ||
    pending.scopeHash !== scopeHash(pending.matches)
  ) {
    fail('WRITE_AUTHORIZATION_REQUIRED');
  }
  writeEncrypted(FILES.pending, { ...pending, writeStartedAt: Date.now() });
  const config = activityConfig();
  if (config.activityId !== pending.activityId) fail('ACTIVITY_CHANGED');

  // Re-read every target after the confirmation and before the first mutation.
  // A concurrent operator update invalidates the whole plan rather than being overwritten.
  for (const match of pending.matches) await rereadPlannedMatch(session, config, match);

  const results = [];
  for (const match of pending.matches) {
    await rereadPlannedMatch(session, config, match);
    if (match.oldNote === match.note) {
      results.push({ email: match.email, result: 'skipped-same-note' });
      continue;
    }
    const body = match.type === 'CUSTOMER'
      ? { orderIds: match.orderIds, note: match.note }
      : { guestId: match.guestId, note: match.note };
    const response = await apiRequest('PUT', `/product-event/${config.activityId}/attendees/note`, session.accessToken, body);
    if (response.status === 401) {
      invalidateSessionState();
      fail('LOGIN_REQUIRED_AFTER_WRITE_ATTEMPT');
    }
    if (response.status < 200 || response.status >= 300) fail('WRITE_RESULT_UNCERTAIN');
    results.push({ email: match.email, result: 'write-accepted' });
  }
  for (const match of pending.matches) {
    const current = await loadExactMatch(session, config, match);
    if (match.type === 'CUSTOMER' && !sameIdSet(current.orderIds, match.orderIds)) fail('VERIFICATION_FAILED');
    if (match.type === 'GUEST' && current.id !== match.guestId) fail('VERIFICATION_FAILED');
    if ((current.note ?? null) !== match.note) fail('VERIFICATION_FAILED');
  }
  fs.rmSync(FILES.pending, { force: true });
  fs.rmSync(FILES.authorization, { force: true });
  print({ ok: true, results, verified: true });
}

function acquirePendingLock(lockFile) {
  const contents = JSON.stringify({ pid: process.pid, createdAt: Date.now() });
  for (let attempt = 0; attempt < 2; attempt += 1) {
    try {
      const fd = fs.openSync(lockFile, 'wx', 0o600);
      try {
        fs.writeFileSync(fd, contents, 'utf8');
      } finally {
        fs.closeSync(fd);
      }
      return true;
    } catch (error) {
      if (error?.code !== 'EEXIST') {
        fs.rmSync(lockFile, { force: true });
        throw error;
      }
      let stale = false;
      try {
        const metadata = JSON.parse(fs.readFileSync(lockFile, 'utf8'));
        stale = Date.now() - Number(metadata.createdAt) > 15 * 60 * 1000;
        if (stale) {
          try {
            process.kill(Number(metadata.pid), 0);
            stale = false;
          } catch {
            stale = true;
          }
        }
      } catch {
        stale = false;
      }
      if (!stale) fail('PLAN_BUSY');
      fs.rmSync(lockFile, { force: true });
    }
  }
  fail('PLAN_BUSY');
}

async function writeNote(input) {
  const lockFile = `${FILES.pending}.lock`;
  let lockHeld = false;
  try {
    acquirePendingLock(lockFile);
    lockHeld = true;
    await writeNoteLocked(input);
  } finally {
    if (lockHeld) fs.rmSync(lockFile, { force: true });
  }
}

function print(value) {
  process.stdout.write(`${JSON.stringify(value)}\n`);
}

async function main() {
  const [command] = process.argv.slice(2);
  const input = command === 'setup-credentials' || command === 'configure-activity' || command === 'authorize-write' || command === 'plan-note' || command === 'write-note'
    ? readStdinJson()
    : {};
  switch (command) {
    case 'setup-credentials':
      await setupCredentials(input);
      break;
    case 'login':
      await login();
      break;
    case 'status': {
      const credentials = runtimeCredentials();
      const session = runtimeSession();
      print({
        configured: Boolean(credentials),
        sessionPresent: Boolean(session),
        account: session?.account ?? null,
        environment: session?.environment ?? null,
        provider: session?.provider ?? credentials?.provider ?? 'katana-web',
        accessTokenExpired: !isUsableSession(session),
        hasRefreshToken: Boolean(session?.refreshToken),
      });
      break;
    }
    case 'check':
      await check();
      break;
    case 'configure-activity':
      await configureActivity(input);
      break;
    case 'authorize-write':
      await authorizeWrite(input);
      break;
    case 'plan-note':
      await planNote(input);
      break;
    case 'write-note':
      await writeNote(input);
      break;
    default:
      fail('Unknown Pear Ops client command.');
  }
}

main().catch((error) => {
  const message = error instanceof SafeError ? error.message : 'Pear Ops client failed; inspect local setup without exposing credentials.';
  process.stderr.write(`${message}\n`);
  process.exitCode = 1;
});
