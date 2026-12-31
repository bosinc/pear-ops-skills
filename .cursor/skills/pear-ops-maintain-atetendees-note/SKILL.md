---
name: pear-ops-maintain-atetendees-note
description: Maintain release activity attendee notes through the bundled Pear Ops API runtime. Match exact emails, build a read-only preview, require the exact Chinese confirmation before saving, and verify every save. Invoke only as /pear-ops-maintain-atetendees-note; never read encrypted files directly.
disable-model-invocation: true
---

# Pear Ops Attendee Note Maintenance

Run only when the user explicitly invokes `/pear-ops-maintain-atetendees-note`. Do not trigger it because the user merely mentions a contact or a note.

This skill is for non-technical Ops users. The instructions are for the agent and are in English; every operator-facing message must be simple Chinese.

## Hard boundary: use the runtime, never the store

The agent must never read, print, parse, copy, upload, attach, or inspect `.pear-ops-assitant` or any file inside it. Do not use `Read`, `cat`, `grep`, `find`, `security ... -w`, shell expansion, browser cookies, browser local storage, or the release web UI for credentials.

All API authentication, encrypted-file access, activity configuration, contact lookup, internal-ID selection, writing, and post-write verification are performed by this runtime only:

```text
.cursor/skills/pear-ops-login/scripts/pear-ops-client.mjs
```

Use `node` from the repository root. The runtime emits redacted JSON only. Never show its internal activity ID, order IDs, guest IDs, request bodies, token values, response bodies, or API errors to the operator.

## Mandatory safety rules

- Start by delegating to `/pear-ops-check`.
- If `/pear-ops-check` returns `LOGIN_REQUIRED`, delegate to `/pear-ops-login`; after the operator finishes, tell them to run `/pear-ops-check` again. Never continue from an old session or old preview.
- `READY_TO_READ` permits contact discovery only.
- Before planning any save, obtain a fresh successful check and the explicit account-use confirmation. This is the `READY_TO_WRITE` gate for the current account and activity.
- Reading contacts, reading current notes, and reading a specifically requested email source do not require save confirmation.
- Adding, replacing, clearing, or batch-changing a note always requires a fixed preview and the exact response `确认写入` immediately before the write runtime command.
- `好的`, `继续`, `可以`, or a general earlier approval is not sufficient.
- Never automatically replay a write after a timeout, 401, network error, or uncertain result. Re-authenticate, reread, rebuild the preview, and request a new confirmation.
- Match only normalized exact email addresses. Never guess by name, company, domain, partial email, or similar spelling.
- Do not send, forward, or reply to email. Do not edit contact profiles, orders, activities, or event settings.

## Default activity

The runtime initializes encrypted activity configuration for the configured release attendee activity when needed. The current setup is the release activity supplied for this Ops workflow. Do not hardcode or expose internal activity or product IDs in an operator message. If the operator wants another activity, do not guess its products. A local administrator must run the runtime's `configure-activity` operation with the validated activity UUID and complete product-ID set, then the agent must rerun `/pear-ops-check`.

## Step 1: Access check

Delegate to `/pear-ops-check`. If it succeeds, continue with `READY_TO_READ`. If it does not, stop at the appropriate login, permission, or local-security message.

Before building a save plan, show the account-use confirmation from `/pear-ops-check` after collecting the target emails, note text, and replacement choice. After the operator replies exactly `已安全保存`, invoke the runtime's `authorize-write` operation with the requested scope as described by `/pear-ops-check`. The runtime keeps its authorization handle internally. Do not ask the operator to provide a password or token. If the operator refuses or the account is not confirmed, do not plan or write.

## Step 2: Collect the requested operation

Collect all of the following in plain language:

1. One or more exact target email addresses.
2. The complete note text, including whether the note should be cleared by supplying an empty note.
3. Whether an existing different note may be replaced. Default is no replacement.
4. If the text comes from email: the sender, subject, or unique search term. Read only the requested scope through an approved email API; if there are multiple candidates, ask the operator to choose or paste the exact text.

A copied note is sent using the API's effective value: the server trims leading/trailing whitespace and stores an empty value as no note. Show that trimmed value in the preview. Do not silently summarize, translate, or truncate the substantive text. Enforce the API maximum of 1000 characters.

## Step 3: Create the read-only plan

Use the runtime's `plan-note` operation. Supply JSON through process stdin, not as a command-line password/token or a file containing secrets. The input shape is:

```json
{
  "emails": ["person@example.com"],
  "note": "Exact note text supplied by the operator",
  "replace": false
}
```

Invoke:

```bash
node .cursor/skills/pear-ops-login/scripts/pear-ops-client.mjs plan-note
```

The runtime internally:

- refreshes the session if needed, without exposing the token;
- reads all customer pages and guest pages needed for each exact email;
- keeps customer `orderIds` and guest IDs inside encrypted plan storage, not in agent-created files;
- distinguishes customers from guests;
- refuses incomplete pagination;
- refuses missing, duplicate, or cross-type ambiguous matches;
- checks the current note before planning;
- refuses replacement unless `replace` is explicitly true;
- creates a short-lived encrypted pending plan and returns only a safe preview.

Interpret safe runtime errors as follows:

- `NOT_FOUND:<email>` → `没有找到这个邮箱，请检查拼写`;
- `AMBIGUOUS:<email>` → explain that more than one exact match exists and ask the operator to choose; do not guess;
- `REPLACE_REQUIRED:<email>` → show that an existing note is present and ask whether it may be replaced;
- `INCOMPLETE_TARGET:<email>` → stop because the contact's complete update scope could not be confirmed;
- `CONTACT_SCOPE_INCOMPLETE` → stop and say the contact range could not be confirmed;
- `WRITE_AUTHORIZATION_REQUIRED` or `ACCOUNT_CONFIRMATION_REQUIRED` or `FRESH_ACCESS_CHECK_REQUIRED` → stop before planning and rerun `/pear-ops-check`, then repeat the account-use confirmation;
- `PREVIEW_STALE` → say the contact changed after the preview, reread it, and create a new preview;
- `LOGIN_REQUIRED` → delegate to `/pear-ops-login`, rerun `/pear-ops-check`, reread contacts, and rebuild the plan;
- any other failure → do not write and show only a simple Chinese explanation.

## Step 4: Show the fixed preview

Translate the runtime's safe preview into this format. Hide every internal ID from the operator:

```text
准备保存联系人备注（尚未保存）

活动：<活动名称或管理页面链接>
当前账号：<账号或邮箱>
联系人：<邮箱> / <姓名（如果可见）>
原备注：<原备注或“暂无备注”>
新备注：<完整新备注；如果要清空，写“清空备注”>
实际会影响：<X 条联系人/报名记录>
备注来源：用户提供的文字 | 指定邮件（发件人和主题）
操作：新增 | 覆盖 | 清空 | 已经相同，跳过
```

For multiple targets, list every target and the total affected count. State clearly that nothing has been saved yet.

The preview is invalid if any of these changes: account, activity, target email, name, current note, new note, source text, replacement choice, or affected count. Build a new plan instead of reusing the old encrypted plan.

## Step 5: Confirm immediately before writing

Ask exactly:

```text
以上内容准备保存到活动联系人备注中。
请检查联系人和文字是否正确。
确认保存请回复：“确认写入”。
没有收到这句话，我不会保存。
```

Proceed only if the operator replies exactly `确认写入` for the unchanged preview. Do not write merely because a plan exists.

## Step 6: Execute and verify through the runtime

After exact confirmation, pass both values through process stdin:

```json
{"confirmation":"确认写入"}
```

Invoke:

```bash
node .cursor/skills/pear-ops-login/scripts/pear-ops-client.mjs write-note
```

The runtime sends the appropriate customer payload (`orderIds` plus `note`) or guest payload (`guestId` plus `note`) internally. It enforces the exact `确认写入` value, the account authorization, a short plan lifetime, and a single-use lock. It rereads every target after confirmation and before the first mutation; if the current note, target type, exact customer order-ID group, or guest ID changed since the preview, it consumes the plan and returns a stale-preview result instead of overwriting newer data. It performs no automatic retry and clears the pending plan only after every target verifies successfully.

If the runtime returns `LOGIN_REQUIRED_AFTER_WRITE_ATTEMPT`, `WRITE_RESULT_UNCERTAIN`, or any network failure, report `保存结果还无法确认`. A batch may be partially completed before an uncertain target, so do not claim any target succeeded unless the runtime reports successful post-write verification. Do not rerun `write-note` with the same plan. Re-authenticate and rebuild a new preview only after determining what the read-back shows.

If verification returns a mismatch, report `保存后检查发现内容不一致`; never report success.

## Operator-facing completion

Use simple Chinese:

```text
联系人备注处理结果

活动：<活动名称或链接>
已保存并检查成功：<联系人列表>
已跳过（原备注已经相同）：<联系人列表>
未保存或需要处理：<联系人列表及简单原因>
结果：全部完成 | 部分完成 | 保存结果还无法确认
```

Never report success unless the runtime's post-write verification succeeded. Never expose internal IDs, endpoint URLs, request IDs, tokens, cookies, authorization data, or encrypted-store contents.
