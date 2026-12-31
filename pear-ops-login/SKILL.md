---
name: pear-ops-login
description: Establish or refresh the Pear Ops API session for the selected Release or Production profile through the bundled local runtime. Invoke only as /pear-ops-login or when an explicitly invoked Pear Ops skill delegates login. Never ask for a password or token in chat.
disable-model-invocation: true
---

# Pear Ops Login

Run only when the user explicitly invokes `/pear-ops-login`, or when another explicitly invoked Pear Ops skill delegates login.

The bundled runtime is the only component allowed to access `.pear-ops-assitant`. The agent must never read, print, parse, copy, upload, or inspect that directory or any file inside it. Do not use `cat`, `Read`, `grep`, `find`, `security ... -w`, browser storage, cookies, or environment variables to inspect credentials. Invoke the runtime and consume only its redacted status/result output.

## Credential Manager app

The native macOS app is the preferred way to create and switch profiles:

```text
PearOpsCredentialManager/PearOpsCredentialManager.xcodeproj
```

Open the app, select `+`, choose `Katana Web` or `Katana Admin`, and enter the work email and password only in the app's `SecureField`. The app supports multiple profiles and marks exactly one profile active. Do not ask the operator to send a password, OTP, access token, refresh token, or ciphertext in chat.

The app stores passwords in the macOS Keychain and encrypted profile/session data plus the encrypted active marker under `~/.pear-ops-assitant`. The agent and Skills must not inspect that directory. The app refreshes a Web session with its refresh token when possible and re-authenticates the active profile when a token is expired. Admin sessions are re-authenticated through the Admin login flow when needed.

For attendee-note tasks, use the active profile synchronized by the app, including its provider and environment; do not silently switch accounts or providers. After the operator changes or signs in to a profile, run `/pear-ops-check` again.

## Runtime and storage

Use this exact local runtime:

```text
pear-ops-login/scripts/pear-ops-client.mjs
```

The runtime may use these encrypted compatibility files for the active `Katana Web` profile:

```text
~/.pear-ops-assitant/credentials.enc
~/.pear-ops-assitant/session.enc
~/.pear-ops-assitant/config.enc
~/.pear-ops-assitant/pending-plan.enc
~/.pear-ops-assitant/write-authorization.enc
~/.pear-ops-assitant/access-check.enc
```

The native app's source-of-truth profile database and active marker are also encrypted in that folder. These names are implementation details: never read or print them.

The runtime enforces directory mode `0700`, file mode `0600`, atomic replacement, and AES-256-GCM authenticated encryption. The encryption key is not stored in the repository. It is read from the current macOS Keychain generic-password item:

```text
service: pear-ops-assitant.release.encryption-key
account: current macOS login name
value: 32-byte random key encoded as Base64
```

If this Keychain item does not exist, stop and tell the operator to ask the local administrator to create it in Keychain Access. Never create a key through a shell command containing the key, and never fall back to plaintext storage.

The runtime stores only the mixed-case MD5 wire credential needed by the release password flow, not a plaintext password. It obtains a new password through a macOS hidden-password dialog; the operator must not type a password into chat, a terminal command, a file, or an environment variable.

## Release API contract

The runtime supports the selected profile environment. Release is the default. Production uses the fixed HTTPS origins without the `release.` prefix; it must never reuse Release activity configuration or the Release default activity.

For attendee checks and note maintenance, Production is intentionally fail-closed until a separately validated Production activity configuration is added. Never copy the Release activity or product IDs into Production. Existing Release workflows remain supported.

1. Preprocess the raw password as the existing mixed-case MD5 wire value.
2. Request a bodyless `POST /auth/password-nonce`.
3. Append the returned 32-character lowercase hexadecimal nonce directly to the wire value.
4. Encrypt the UTF-8 result with the bundled release SPKI public key using RSA-2048 OAEP, SHA-256 for OAEP and MGF1, and no label.
5. Send `POST /auth/sign-in` with the email, Base64 ciphertext, and an empty `subdomainVanityUrl`.

Do not invent another password transformation, use a captured token, or paste ciphertext into chat.

## Workflow

### 1. Inspect state without reading secrets

Run:

```bash
node pear-ops-login/scripts/pear-ops-client.mjs status
```

The output contains only safe metadata: whether encrypted credentials/session exist, the active account, environment, expiry state, and whether a refresh token exists. Never show raw output fields that contain more personal data than the operator needs.

### 2. Configure first-time credentials

If the runtime reports that credentials are not configured, ask the operator in simple Chinese for the work-account email only:

```text
还没有配置 Pear Ops 登录信息。
请告诉我本次使用的工作账号邮箱。不要发送密码、验证码或登录 token。
```

After the operator provides the email, pass only that non-secret identifier through process stdin:

```json
{"account":"operator@example.com"}
```

Invoke:

```bash
node pear-ops-login/scripts/pear-ops-client.mjs setup-credentials
```

The runtime opens a local hidden-password dialog. Do not ask the operator to paste the password in chat, and do not put it in the command, shell history, a temporary file, or an environment variable. If a different account is configured, the runtime invalidates the old session, access-check, authorization, and pending-plan state before the new login. If the dialog is cancelled, do not retry repeatedly; tell the operator to invoke `/pear-ops-login` again.

### 3. Refresh or sign in

Run:

```bash
node pear-ops-login/scripts/pear-ops-client.mjs login
```

The runtime does the following internally:

1. Reuses a still-valid encrypted access token without asking for a password.
2. If it is expired, calls `GET /auth/refreshToken` with the encrypted refresh token held only in memory.
3. On refresh success, stores the new access token and its expiry while preserving the existing refresh token. The refresh endpoint returns an access-token string; it does not imply refresh-token rotation.
4. If refresh is unavailable or rejected, performs the password-nonce/RSA login once using the encrypted wire credential.
5. Atomically replaces `session.enc` and emits only a safe success/failure result.

Do not retry a failed password login automatically. Do not manually decode, extend, replace, or print a token.

### 4. Handoff

After a successful runtime result, tell the operator:

```text
登录成功，当前账号是：<账号或邮箱>
请再输入 /pear-ops-check，确认可以开始工作。
```

If the runtime reports `LOGIN_REQUIRED`, missing credentials, a Keychain setup problem, or a failed sign-in, use simple Chinese and do not expose the technical error, token, response body, or authorization header:

```text
登录还没有成功。
请确认工作账号和网站权限；不要把密码、验证码或登录 token 发到聊天中。
完成后请重新输入 /pear-ops-login。
```

This skill never reads contacts and never changes contacts, activities, orders, or notes. After login, the caller must run `/pear-ops-check`.
