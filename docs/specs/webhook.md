# Webhook

A call sent, on a click, to an address the user set, such as a Zapier, Make or Slack webhook: the address and the body in `apps/windows/crates/delia-net/src/webhook.rs`, the sending through `send` of `apps/windows/crates/delia-net/src/summary.rs`, the commands in `apps/windows/shell/src/webhook.rs`, Settings' section in `apps/windows/ui/src/components/WebhookSettings.svelte`, the note page's Send in `apps/windows/ui/src/components/WebhookSend.svelte`, the Mac's address and body in `apps/mac/Packages/DeliaCore/Sources/DeliaCore/Webhook.swift` and its POST in `apps/mac/Packages/DeliaKit/Sources/DeliaNet/Webhook.swift`, the limits in `shared/config/webhook.json` and the fixtures in `shared/fixtures/webhook/`.

## What the user sees

- On Windows, Settings has Webhook: the address, which is never shown back once saved, only its host; the format, JSON for Zapier, Make or one's own service, or a Slack message; Save, Test and Remove.
- With an address saved, a ready note has Send to webhook, which names what goes and to which host before the click, and says Sent or why not.

## Rules

- **R1** An address is taken trimmed, its scheme in lower case and its path and query as typed. It is refused when it is not a URL with a host (`invalid`), when its scheme is neither `https` nor `http` (`scheme`), when it holds a user name or password (`userinfo`) or a fragment (`query`), and when it is `http` to a host other than this computer or the user's own network, as [Summary and follow-ups](summary.md) R7 says (`insecure`). Its host, in lower case, is what the pages name. A Slack, Zapier or Make address holds its key in its path, so the address is a secret: it is kept only in Windows' Credential Manager, as a generic credential named `webhook.<identifier>`, with its host as the user name, and the window learns only the host. Save with no address keeps the saved one and saves the format; when the format cannot be saved, the address saved before is put back and Save says why. Remove removes it, and removing one that is not there is no error. The format is a setting, `webhookFormat` in `settings.json`, `json` or `slack`, JSON when the file has none, saved before it is taken ([Recording and transcription](recording.md) R28).
- **R2** A call goes as JSON, `{"title", "start", "startMs", "minutes", "people", "agenda", "myNotes", "summary", "transcript": [{"speaker", "start", "startMs", "text"}]}`: its title, local start, start in ms, length in minutes as the export counts them ([Note file](note.md) R4), its people and agenda ([People and the meeting](people.md) R1), My notes, its summary or null, and each transcript line with its speaker's name and its start as the export writes it; or as a Slack message, `{"text"}`: `*<title>*`, a line break, `<start> · <minutes> <export.minutes>`, then, after a blank line, the summary trimmed when there is one, with `&`, `<` and `>` of the title, start and summary written as `&amp;`, `&lt;` and `&gt;` so the call's words never become a Slack mention or link, the whole cut to `slackChars` characters with `…` at the end when longer.
- **R3** Test sends one fixed line with no call content, `webhook.test-line` in the language of Windows' display: `{"test": true, "text"}` as JSON, `{"text"}` as a Slack message.
- **R4** Send to webhook sends a ready note, as its note file, summary file and meeting file hold it once the My notes typed and the people changes still saving are saved, to the address and in the format the page showed before the click, and only on a click; nothing is sent without one. A Save or Remove after the page read the webhook sends nothing (`webhook.error.changed`), and the page reads it again; a summary or meeting file that is there but cannot be read, is not valid or was written by a newer version sends nothing either (`webhook.error.read`). What goes is the note clicked, even when another is opened while its saves finish. The request is a POST of the body with `content-type: application/json` to the saved address, taken again by R1, and only when its host is still the one it was saved for (`host`); as a summary request is sent ([Summary and follow-ups](summary.md) R8): no redirect followed, a host on this computer or the user's own network reached directly and any other only over `https` through the model downloads' proxy, the whole request bounded by `requestSeconds` and the answer by `maxAnswerBytes`. A 2xx answer is sent; another status says it (`webhook.error.status`), and no answer says why (`webhook.error.send`, with `timeout`, `tooLarge` or `network`).

## Settings and defaults

`shared/config/webhook.json`:

| Key | Default | Meaning |
|---|---|---|
| `slackChars` | 3000 | The longest Slack message (R2). |
| `requestSeconds` | 30 | The longest a request may take (R4). |
| `maxAnswerBytes` | 65536 | The largest answer read (R4). |

## Fixtures

`shared/fixtures/webhook/webhook.json`, replayed by the Windows tests and the Mac's DeliaCore tests: `{"rules", "minutesLabel", "urls": [{"text", "expected": {"url", "host"} | {"error"}}], "payloads": [{"name", "call", "format", "slackChars", "expected"}]}`.

## Code

- Windows: R1's address and R2's body in `webhook_url`, `webhook_host` and `payload` of `apps/windows/crates/delia-net/src/webhook.rs`, tested against the fixture in `apps/windows/crates/delia-net/tests/webhook_fixtures.rs`; the commands `webhook_get`, `webhook_set`, `webhook_clear`, `webhook_test` and `notes_webhook` in `apps/windows/shell/src/webhook.rs`, with the address in Credential Manager through `apps/windows/shell/src/credentials.rs`, behind `Keys`, which the tests keep in memory so they never write the user's Credential Manager; the setting in `apps/windows/crates/delia-store/src/settings.rs`.
- Mac: R1's address in `webhookURL`, `webhookHost` and `isLocalHost`, R2's and R3's bodies in `webhookBody` and `webhookTestBody` of `apps/mac/Packages/DeliaCore/Sources/DeliaCore/Webhook.swift`, tested against the fixture in `apps/mac/Packages/DeliaCore/Tests/DeliaCoreTests/WebhookTests.swift`, with the length in minutes from `callMinutes` in `Markdown.swift`, as the export counts it; R4's POST in `postWebhook` of `apps/mac/Packages/DeliaKit/Sources/DeliaNet/Webhook.swift`, through an ephemeral URLSession that follows no redirect, sends no cookie, credential or language, goes around a proxy for this computer or the user's own network and bounds the whole request by `requestSeconds` and the answer by `maxAnswerBytes`, tested against `loopback.py` on 127.0.0.1 in `apps/mac/Packages/DeliaKit/Tests/DeliaNetTests/WebhookPostTests.swift`.
