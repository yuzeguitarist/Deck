import assert from "node:assert/strict";
import { readFileSync } from "node:fs";
import test from "node:test";

// Run the inline github-script step against an in-memory PR.
const workflow = readFileSync(new URL("../.github/workflows/cla.yml", import.meta.url), "utf8");
const script = workflow.split("          script: |\n")[1];
const sentence = process.env.CLA_SIGNATURE = workflow.match(/CLA_SIGNATURE: (.+)/)[1];
const AsyncFunction = (async () => {}).constructor;
const evaluate = new AsyncFunction("github", "context", script);

const user = (id, login, type = "User") => ({ id, login, type });
const owner = user(1, "owner"), ann = user(2, "ann"), ben = user(3, "ben");
const claude = user(81847, "claude"), cursor = user(199161495, "cursoragent");
const bot = user(9, "renovate[bot]", "Bot");
const pinned = `/blob/${"a".repeat(40)}/legal/CLA.md`;

/** A PR that `opener` opened. Each entry of `commits` lists the authors of one commit; null has no account. */
function pull(opener, commits, { fork = true, missing = 0 } = {}) {
  const comments = [], statuses = [];
  let clock = 0;
  const say = (author, body, change) => {
    const time = ++clock;
    comments.push({ id: time, user: author, body, created_at: time, updated_at: time, html_url: `comment-${time}`, ...change });
    return comments.at(-1);
  };
  const repo = { id: 7, owner, html_url: "https://example.invalid/owner/Deck" };
  const pr = {
    number: 42, state: "open", user: opener, html_url: "pull",
    base: { ref: "main", repo }, head: { sha: "head", repo: { id: fork ? 8 : 7 } },
  };
  const nodes = commits.map((authors, index) => ({ commit: {
    abbreviatedOid: `c${index}`,
    authors: { totalCount: authors.length, nodes: authors.map(a => ({ user: a && { databaseId: a.id, login: a.login } })) },
  } }));
  const github = {
    rest: {
      pulls: { get: () => ({ data: pr }) },
      repos: {
        getBranch: () => ({ data: { commit: { sha: "a".repeat(40) } } }),
        createCommitStatus: status => { statuses.push(status); },
      },
      issues: {
        listComments: () => comments.slice(),
        createComment: ({ body }) => ({ data: say(user(5, "github-actions[bot]", "Bot"), body) }),
        deleteComment: ({ comment_id }) => { comments.splice(comments.findIndex(c => c.id === comment_id), 1); },
      },
    },
    paginate: list => list(),
    // Two commits to a page.
    graphql: (query, { after }) => {
      const start = Number(after ?? 0);
      return { repository: { pullRequest: { commits: {
        totalCount: nodes.length + missing, nodes: nodes.slice(start, start + 2),
        pageInfo: { hasNextPage: start + 2 < nodes.length, endCursor: String(start + 2) },
      } } } };
    },
  };
  const check = async () => {
    await evaluate(github, { repo: { owner: "owner", repo: "Deck" }, payload: { issue: { number: 42 } } });
    return statuses.at(-1);
  };
  return { check, say, comments, statuses };
}

test("the owner, coding tools and bots do not sign", async () => {
  for (const [opener, commits, options] of [
    [owner, [[owner], [owner, claude], [cursor, owner], [bot]]],
    [bot, [[bot]], { fork: false }],
  ]) {
    const { check, comments } = pull(opener, commits, options);
    assert.equal((await check()).state, "success");
    assert.equal(comments.length, 0);
  }
});

test("a contributor signs after the instructions", async () => {
  const { check, say, comments } = pull(ann, [[ann]]);
  const waiting = await check();
  assert.equal(waiting.state, "pending");
  assert.match(waiting.description, /ann/);
  assert.equal(waiting.target_url, comments[0].html_url);
  assert.ok(comments[0].body.includes(pinned) && comments[0].body.includes(`> ${sentence}`));
  const signature = say(ann, sentence);
  const signed = await check();
  assert.equal(signed.state, "success");
  assert.equal(signed.target_url, signature.html_url);
  assert.equal(comments.length, 2);
});

test("every commit author signs, co-authors included", async () => {
  const { check, say } = pull(ann, [[ann], [ann], [ann, ben, claude]]);
  await check();
  say(ann, sentence);
  const waiting = await check();
  assert.equal(waiting.state, "pending");
  assert.match(waiting.description, /ben/);
  assert.doesNotMatch(waiting.description, /ann|claude/);
  say(ben, sentence);
  assert.equal((await check()).state, "success");
});

test("whoever opens a pull request signs, also without a commit of their own", async () => {
  const { check, say } = pull(ann, [[ben]]);
  await check();
  say(ben, sentence);
  assert.match((await check()).description, /ann/);
  say(ann, sentence);
  assert.equal((await check()).state, "success");
});

test("the owner cannot bring in the commits of someone else unsigned", async () => {
  const { check, say } = pull(owner, [[owner], [ben]], { fork: false });
  assert.equal((await check()).state, "pending");
  say(owner, sentence);
  assert.equal((await check()).state, "pending");
  say(ben, sentence);
  assert.equal((await check()).state, "success");
});

test("withdrawing a signature takes the status back", async () => {
  const { check, say, comments } = pull(ann, [[ann]]);
  await check();
  say(ann, sentence);
  assert.equal((await check()).state, "success");
  comments.pop();
  assert.equal((await check()).state, "pending");
});

for (const [name, author, body, change] of [
  ["an edited comment", ann, sentence, { updated_at: 99 }],
  ["other wording", ann, `${sentence} Thanks!`],
  ["a comment before the instructions", ann, sentence, { created_at: 0, updated_at: 0 }],
  ["another account", ben, sentence],
]) {
  test(`${name} is no signature`, async () => {
    const { check, say } = pull(ann, [[ann]]);
    await check();
    say(author, body, change);
    assert.equal((await check()).state, "pending");
  });
}

test("a commit author without an account blocks and is named by commit", async () => {
  const { check, say } = pull(ann, [[ann], [null]]);
  await check();
  say(ann, sentence);
  const status = await check();
  assert.equal(status.state, "pending");
  assert.match(status.description, /c1/);
});

test("an incomplete commit list never passes", async () => {
  const { check, statuses } = pull(owner, [[owner]], { missing: 1 });
  await assert.rejects(check, /1 of 2 commits/);
  assert.equal(statuses.length, 0);
});

test("a bot from another repository needs the maintainer", async () => {
  const status = await pull(bot, [[bot]]).check();
  assert.equal(status.state, "pending");
  assert.match(status.description, /Maintainer/);
});
