---
name: pear-ops-help
description: Explain the Pear Ops API workflow for checking login, signing in securely, and maintaining activity attendee notes in the selected environment. Release activity remains supported; Production activity is fail-closed until separately configured. Invoke only when the user explicitly types /pear-ops-help. This skill is informational only; it must not call the API, read encrypted files, sign in, read contacts, create a plan, or write notes. Agent instructions are in English; operator-facing messages must be simple Chinese.
disable-model-invocation: true
---

# Pear Ops Help

Run only when the user explicitly invokes `/pear-ops-help`. This skill is informational only. It must not call the API, read encrypted files, sign in, read contacts, create a plan, or write notes.

## Audience and language

These instructions are for the agent. All operator-facing messages must be simple Chinese for a non-technical Ops user. Do not require the operator to understand API paths, tokens, cookies, HTTP status codes, internal IDs, request bodies, or encryption.

The agent must never read `.pear-ops-assitant` directly. The login runtime is the only component allowed to access it:

```text
pear-ops-login/scripts/pear-ops-client.mjs
```

## Credential Manager app

Before using `/pear-ops-login`, the operator should open the native **Pear Ops Credential Manager** app from `PearOpsCredentialManager/PearOpsCredentialManager.xcodeproj` (or the signed `.app` build).

The native app supports separate Release and Production profiles. Release is the default. Production uses fixed HTTPS origins without the `release.` prefix, but attendee activity operations must fail closed until a separately validated Production activity is configured.
1. Click `+` and choose `Katana Web` or `Katana Admin`.
2. Enter the work email and password only in the app's secure password field. Never send a password, OTP, token, or ciphertext in chat.
3. Finish sign-in. The app saves multiple profiles and makes the selected profile active.
4. Click another profile to switch accounts. Switching does not delete the other profiles.

Passwords are kept in the macOS Keychain. Profile metadata, encrypted sessions, and the encrypted active-profile marker are stored under `~/.pear-ops-assitant`. The Skills and the operator never need to open that folder. If the app reports an expired token, it obtains a fresh session for the active profile; if reauthentication is needed, use the app's sign-in form again.

For attendee-note work, select a `Katana Web` profile. `Katana Admin` is a separate provider and must not be substituted for a Web account when the target API requires Web permissions.

## Quick workflow

Show this workflow:

```text
1. 输入 /pear-ops-check，检查是否可以开始
2. 如果需要登录，输入 /pear-ops-login
3. 登录完成后，再输入 /pear-ops-check
4. 只有当助手说“可以进入保存前预览”时，才输入 /pear-ops-maintain-atetendees-note
5. 检查保存前预览
6. 确认无误后回复“确认写入”
7. 等待助手检查保存结果
```

Explain that each command must be typed explicitly. `/pear-ops-help` itself does not call another skill or perform an operation.

## Available skills

### `/pear-ops-check`

Read-only API access check for the selected environment. It invokes the local runtime, which reads encrypted session and environment-specific activity configuration internally. Production activity is fail-closed when unsupported.

Tell the operator only:

```text
登录检查结果
- 结果：可以查看联系人 / 可以进入保存前预览 / 需要登录 / 需要确认工作账号
- 当前账号：<账号或邮箱>
- 活动联系人：可以查看 | 无法查看（简单原因）
- 下一步：<简单下一步操作>
```

Never show the runtime's internal IDs, token values, endpoint responses, HTTP status codes, or encrypted-file contents.

### `/pear-ops-login`

API-based login and token refresh. It uses the bundled runtime and encrypted files under `.pear-ops-assitant`; it does not use browser cookies, browser local storage, or the release web page.

For first-time setup, the runtime opens a local hidden-password dialog. The operator provides the work-account email in chat, but never provides a password, one-time code, access token, refresh token, or authorization header in chat. If the local Keychain encryption key is missing, stop and ask the local administrator to configure it; never fall back to plaintext.

After login, the operator must run `/pear-ops-check` again. If the saved access token is expired, the runtime attempts `GET /auth/refreshToken` first and stores the returned access token internally. If refresh fails, it performs the approved password-nonce/RSA login once.

### `/pear-ops-maintain-atetendees-note`

API-based attendee-note maintenance. Preserve the command spelling exactly, including `atetendees`.

Example input:

```text
联系人：someone@example.com
备注：已确认参加，等待付款
```

Email-source example:

```text
请从 jane@example.com 发来的“活动确认”邮件中找到备注，写给 someone@example.com。
```

The agent reads only the requested email scope through an approved email API. It never scans an entire mailbox and never sends or forwards email.

## Save confirmation

Explain:

- Reading contacts and current notes does not need confirmation.
- Adding, replacing, clearing, or batch-changing a note always needs a preview.
- The runtime creates a short-lived encrypted pending plan, but a plan is not save permission.
- The agent saves only after the operator replies exactly `确认写入` for the unchanged preview.
- `好的`, `继续`, or `可以` is not sufficient.

Use this preview style:

```text
准备保存联系人备注（尚未保存）

活动：<活动名称或链接>
当前账号：<账号或邮箱>
联系人：<邮箱和姓名>
原备注：<原备注或“暂无备注”>
新备注：<新备注或“清空备注”>
实际会影响：<数量>

确认保存请回复“确认写入”。
```

## Expired session

If a check or maintenance operation reports an expired/invalid session, tell the operator:

```text
登录已过期，请输入 /pear-ops-login 重新登录。
登录完成后，请输入 /pear-ops-check。
只有当我再次告诉你“可以进入保存前预览”时，才开始维护备注。
```

Never ask the operator to copy, decode, edit, extend, or replace a token. If a write result is uncertain, reread the current note through the runtime before any possible new plan; never replay a write automatically.

## Completion messages

Use only simple Chinese results:

- `已保存并检查成功`;
- `没有找到这个邮箱`;
- `发现已有备注，需要确认是否覆盖`;
- `保存结果还无法确认`;
- `没有权限`.

Never report success unless the runtime's post-save API read-back check succeeded.
