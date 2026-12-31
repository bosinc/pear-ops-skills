---
name: pear-ops-check
description: Check Pear Ops login and selected-environment access. Release attendee activity remains supported; Production activity is explicitly fail-closed until separately configured. Invoke only as /pear-ops-check or when an explicitly invoked Pear Ops skill delegates the check. Never read encrypted files directly.
disable-model-invocation: true
---

# Pear Ops Check

Run only when explicitly invoked as `/pear-ops-check`, or when an already-invoked Pear Ops skill delegates the check.

This skill is read-only. It must not add, replace, clear, or otherwise change a note. It must not read `.pear-ops-assitant` directly. The agent must invoke the bundled runtime and consume only its redacted output:

```bash
node pear-ops-login/scripts/pear-ops-client.mjs status
node pear-ops-login/scripts/pear-ops-client.mjs check
```

Never use `Read`, `cat`, `grep`, `find`, `security ... -w`, shell expansion, browser storage, or cookies to inspect `.pear-ops-assitant`. The runtime alone decrypts `session.enc` and `config.enc`, refreshes an expired token when possible, and sends the read-only attendee request.

## Internal states

Map runtime results to these internal states:

- successful `check` → `READY_TO_READ`;
- runtime `LOGIN_REQUIRED` → `LOGIN_REQUIRED`;
- runtime `PERMISSION_DENIED` → `PERMISSION_DENIED`;
- missing/invalid encrypted store or Keychain key → `LOGIN_REQUIRED` or `LOCAL_SECURITY_SETUP_REQUIRED`;
- successful account/session but no operator confirmation for the intended write → `ACCOUNT_UNCONFIRMED`.

A successful check proves only that the current account can read the configured activity in the selected environment. Production has no supported attendee activity configuration yet and must return a safe failure without an API activity request. It does not itself authorize a write.

## Workflow

1. Invoke `status` to obtain safe metadata including the current account, provider, environment, and whether a session exists. Treat that synchronized app profile as authoritative; do not ask the operator to select the environment again when it is present.
2. Invoke `check`. The runtime checks the access-token expiry without printing it. If expired, it attempts the API refresh flow and atomically stores the new session internally. A successful result also creates a short-lived internal access-check record; the agent never sees or copies its identifier.
3. If the runtime returns `LOGIN_REQUIRED`, delegate to `/pear-ops-login`. After the operator completes login, stop and tell them to run `/pear-ops-check` again. Do not continue from an old preview or old API response.
4. If the runtime returns `PERMISSION_DENIED`, stop. Do not try another account to bypass permission.
5. If the runtime reports incomplete local security setup, tell the operator to contact the local administrator. Never fall back to plaintext credentials.
6. If the read succeeds, ask for the explicit account-use confirmation only when a caller is about to create a save preview:

```text
当前使用的工作账号是：<账号或邮箱>
请确认这个账号可以用于修改活动联系人备注：
密码已安全保存在本机的 Pear Ops 加密配置中。
请只回复“已安全保存”，不要发送密码或登录 token。
```

The runtime's normal flow uses encrypted local credentials. Do not invent a manual token flow; if the operator cannot confirm encrypted credential storage, require `/pear-ops-login` to establish it first.

Only a fresh successful check plus the exact account-use confirmation gives the caller `READY_TO_WRITE`. After the operator replies exactly `已安全保存`, invoke the runtime's write-authorization operation through process stdin. Include the current requested scope; the runtime binds it to the most recent successful access check internally so no internal handle is exposed:

```json
{
  "confirmation":"已安全保存",
  "emails":["person@example.com"],
  "note":"Exact note text",
  "replace":false
}
```

```bash
node pear-ops-login/scripts/pear-ops-client.mjs authorize-write
```

Keep no internal handle from the runtime. The runtime stores the authorization internally and requires the same requested scope in `plan-note`; never show internal state to the operator. Bind that state to the current account, configured activity, and requested contact scope. It expires when the account, activity, target, note, or replacement choice changes, or when the conversation is no longer immediately before the write.

## Operator-facing output

Use simple Chinese only:

```text
登录检查结果
- 结果：可以查看联系人 / 可以进入保存前预览 / 需要登录 / 需要确认工作账号
- 当前账号：<账号或邮箱>
- 活动联系人：可以查看 | 无法查看（简单原因）
- 下一步：<输入命令或联系活动管理员>
```

If login is absent or expired:

```text
需要登录。
请输入 /pear-ops-login，通过 API 重新登录。
完成后再输入 /pear-ops-check。
不要把密码、验证码或登录 token 发到聊天中。
```

If permission is missing:

```text
当前账号没有查看这个活动联系人的权限。
请联系活动管理员，不要尝试使用其他账号绕过权限。
```

Never show API routes, HTTP status codes, activity IDs, product IDs, request bodies, token values, response bodies, or encryption details. `/pear-ops-check` never asks the operator to use a browser and never performs a write.
