import assert from "node:assert/strict";
import { readFileSync } from "node:fs";
import test from "node:test";

// Run the inline github-script step against an in-memory PR with a change under legal/.
const workflow = readFileSync(new URL("../.github/workflows/legal-documents.yml", import.meta.url), "utf8");
const script = workflow.split("          script: |\n")[1];
const AsyncFunction = (async () => {}).constructor;
const evaluate = new AsyncFunction("github", "context", script);
const owner = { id: 1, login: "owner" };
const head = "a".repeat(40);
const sentence = `I APPROVE THE LEGAL DOCUMENT CHANGES IN owner/Deck#42 AT ${head}.`;

async function check(comments) {
  const statuses = [];
  const pr = {
    number: 42, state: "open", base: { ref: "main", repo: { owner } }, head: { sha: head },
    title: "Test", labels: [{ name: "legal document changes" }],
  };
  const rest = {
    pulls: { get: () => ({ data: pr }), update: () => {}, list: () => [pr] },
    git: {
      getRef: () => ({ data: { object: { sha: "base" } } }),
      getTree: ({ tree_sha }) => ({ data: { tree: [{ path: "legal", sha: tree_sha }] } }),
    },
    repos: {
      compareCommitsWithBasehead: () => ({ data: { merge_base_commit: { sha: "base" } } }),
      listCommitStatusesForRef: () => ({ data: statuses }),
      createCommitStatus: status => statuses.unshift({ ...status, creator: { login: "github-actions[bot]" } }),
    },
    issues: {
      listComments: () => comments.slice(),
      createComment: ({ body }) => {
        const data = { id: 1, user: { login: "github-actions[bot]" }, body, created_at: 1, html_url: "prompt" };
        comments.push(data);
        return { data };
      },
    },
  };
  await evaluate({ rest, paginate: list => list() }, {
    repo: { owner: owner.login, repo: "Deck" }, payload: { issue: { number: pr.number } },
  });
  return statuses[0];
}

test("the prompt offers the exact approval as one plain-text line", async () => {
  const comments = [];
  assert.equal((await check(comments)).state, "pending");
  assert.equal(comments[0].body.match(/^```text\n(.+)\n```$/m)?.[1], sentence);
});

test("expanded links explain the pending status until a new exact comment arrives", async () => {
  const comments = [];
  await check(comments);
  const linked = sentence.replace("owner/Deck#42", "https://github.com/owner/Deck/pull/42")
    .replace(head, `https://github.com/owner/Deck/commit/${head}`);
  comments.push({ user: owner, body: linked, created_at: 2, updated_at: 2 });
  const pending = await check(comments);
  assert.equal(pending.state, "pending");
  assert.match(pending.description, /url|link/i);
  assert.equal(pending.target_url, "prompt");
  comments.push({ user: owner, body: sentence, created_at: 3, updated_at: 3, html_url: "approval" });
  const approved = await check(comments);
  assert.equal(approved.state, "success");
  assert.equal(approved.target_url, "approval");
  assert.equal(comments.length, 3);
});

for (const [name, change, reason] of [
  ["edited comment", { updated_at: 3 }, /edited/i],
  ["missing period", { body: sentence.slice(0, -1) }, /period/i],
  ["trailing newline", { body: sentence + "\n" }, /line breaks/i],
  ["different revision", { body: sentence.replace(head, "b".repeat(40)) }, /match/i],
  ["GitHub App", { performed_via_github_app: { id: 9 } }, /GitHub App/i],
  ["another user", { user: { id: 2 } }, /waiting/i],
  ["before the prompt", { created_at: 0, updated_at: 0 }, /waiting/i],
  ["ordinary discussion", { body: "I reviewed the changes." }, /waiting/i],
]) {
  test(`${name} stays pending with the appropriate message`, async () => {
    const comments = [];
    await check(comments);
    comments.push({ user: owner, body: sentence, created_at: 2, updated_at: 2, ...change });
    const status = await check(comments);
    assert.equal(status.state, "pending");
    assert.match(status.description, reason);
    assert.equal(status.target_url, "prompt");
  });
}
