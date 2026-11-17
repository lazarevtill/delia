// The follow-up email as a mail draft (docs/specs/summary.md R21).
import { test } from "node:test";
import assert from "node:assert/strict";
import { mailDraft } from "../src/lib/mailto.ts";
import fixture from "../../../../shared/fixtures/summary/mailto.json" with { type: "json" };

// spec: summary R21
test("the email's subject, body and the people's addresses make one mail link, the body left out when too long", () => {
  for (const c of fixture.cases) {
    assert.deepEqual(mailDraft(c.text, c.people, c.maxChars, fixture.subjectLabels), c.expected, c.name);
  }
});
