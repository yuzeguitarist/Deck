import assert from "node:assert/strict";
import { test } from "node:test";
import worker from "./index.js";

const origin = "https://updates.example.test";
const releasePath = "/repos/yuzeguitarist/Deck/releases";
const env = { UPSTREAM_RETRIES: "0", STRICT_LATEST_REVALIDATE: "true" };

function installBindings(t, upstream, cached = []) {
  const entries = new Map(cached);
  globalThis.caches = {
    default: {
      async match(request) {
        return entries.get(request.url)?.clone();
      },
      async put(request, response) {
        entries.set(request.url, response.clone());
      },
    },
  };
  t.after(() => { delete globalThis.caches; });
  return t.mock.method(globalThis, "fetch", upstream);
}

function request(path, headers = {}) {
  return worker.fetch(new Request(origin + path, { headers }), env, {});
}

test("only reading requests are answered", async (t) => {
  const fetch = installBindings(t, async () => assert.fail("asked GitHub"));
  for (const [method, status] of [["GET", 200], ["HEAD", 200], ["POST", 405], ["DELETE", 405]]) {
    const response = await worker.fetch(new Request(origin + "/healthz", { method }), env, {});
    assert.equal(response.status, status, method);
  }
  assert.equal(fetch.mock.callCount(), 0);
});

test("release hash selects the configured asset and preserves its release identity", async (t) => {
  const sha = "0123456789abcdef".repeat(4);
  const fetch = installBindings(t, async (url) => {
    assert.equal(url, "https://api.github.com/repos/yuzeguitarist/Deck/releases/latest");
    return Response.json({
      tag_name: "v4.2.0",
      assets: [
        { name: "Deck-beta.dmg", digest: "sha256:" + "f".repeat(64), size: 12 },
        { name: "Deck.dmg", digest: "sha256:" + sha.toUpperCase(), size: 300 },
      ],
    });
  });

  const response = await request(releasePath + "/latest/sha256");
  assert.equal(response.status, 200);
  assert.deepEqual(await response.json(), {
    version: "4.2.0",
    assetName: "Deck.dmg",
    sha256: sha,
    size: 300,
  });
  assert.equal(fetch.mock.callCount(), 1);
});

test("latest revalidates the upstream ETag and weakly compares a separate client ETag", async (t) => {
  const assetUrl = "https://github.com/yuzeguitarist/Deck/releases/download/v4.2.0/Deck.dmg";
  const etag = '"release-4.2.0"';
  const fetch = installBindings(t, async (url, options) => {
    assert.equal(url, "https://api.github.com" + releasePath + "/latest");
    const conditional = new Headers(options.headers).get("If-None-Match");
    if (conditional === etag) {
      return new Response(null, { status: 304, headers: { etag } });
    }
    assert.equal(conditional, null);
    return Response.json({
      tag_name: "v4.2.0",
      assets: [{ name: "Deck.dmg", browser_download_url: assetUrl }],
    }, { headers: { etag } });
  });

  const first = await request(releasePath + "/latest");
  assert.equal(first.status, 200);
  const clientEtag = first.headers.get("etag");
  assert.match(clientEtag, /^W\/"[\da-f]{64}"$/);
  assert.notEqual(clientEtag, etag);
  assert.equal(first.headers.get("x-deck-release-etag"), null);
  const body = await first.json();
  assert.equal(body.assets[0].browser_download_url,
    origin + "/gh/yuzeguitarist/Deck/releases/download/v4.2.0/Deck.dmg");

  const unchanged = await request(releasePath + "/latest", {
    "If-None-Match": `"unrelated,tag", ${clientEtag.slice(2)}`,
  });
  assert.equal(unchanged.status, 304);
  assert.equal(unchanged.headers.get("etag"), clientEtag);
  assert.equal(unchanged.headers.get("x-deck-release-etag"), null);
  assert.equal(await unchanged.text(), "");
  const internalHeaders = [...unchanged.headers.keys()].filter((name) => name.startsWith("x-deck-cache-"));
  assert.deepEqual(internalHeaders, []);
  assert.equal(fetch.mock.callCount(), 2);
});

function limiterStorage(initial = {}) {
  const entries = new Map(Object.entries(initial));
  let alarm = null;
  const storage = {
    async get(key) { return entries.get(key); },
    async put(key, value, options) {
      assert.equal(options, undefined);
      entries.set(key, value);
    },
    async transaction(run) { return run(storage); },
    async list({ prefix }) { return new Map([...entries].filter(([key]) => key.startsWith(prefix))); },
    async delete(keys) {
      assert.ok(keys.length <= 128);
      for (const key of keys) entries.delete(key);
    },
    async getAlarm() { return alarm; },
    async setAlarm(time) { alarm = time; },
  };
  return { storage, entries, alarm: () => alarm };
}

// 16:00 UTC is midnight in Beijing, where the proxy's day ends.
const midnight = Date.UTC(2026, 0, 1, 16);
const count = (limiter, ip, more = {}) => limiter.fetch(new Request("https://rate-limiter/check", {
  method: "POST",
  body: JSON.stringify({ ip, bucket: "dmg", max: 5, ...more }),
}));

test("the counts of past days are deleted when a day ends", async (t) => {
  const { RateLimiter } = await import("./index.js");
  t.mock.timers.enable({ apis: ["Date"], now: midnight - 1000 });
  const stale = Object.fromEntries(Array.from({ length: 300 }, (_, i) => [`d:2020-01-01:dmg:198.51.100.${i}`, 1]));
  const { storage, entries, alarm } = limiterStorage(stale);
  const limiter = new RateLimiter({ storage }, {});

  const response = await count(limiter, "203.0.113.7");
  assert.deepEqual(await response.json(), { allowed: true, remaining: 4, limit: 5, reset: midnight / 1000 });
  assert.equal(alarm(), midnight);

  await limiter.alarm();
  assert.deepEqual([...entries.keys()], ["d:2026-01-01:dmg:203.0.113.7"]);
  assert.equal(alarm(), midnight);

  t.mock.timers.setTime(midnight);
  await storage.setAlarm(null);
  await limiter.alarm();
  assert.equal(entries.size, 0);
  assert.equal(alarm(), null);
});

test("a download sent before midnight and counted after the clean-up leaves no count of the past day", async (t) => {
  const { RateLimiter } = await import("./index.js");
  t.mock.timers.enable({ apis: ["Date"], now: midnight - 1000 });
  const { storage, entries, alarm } = limiterStorage();
  const limiter = new RateLimiter({ storage }, {});

  await count(limiter, "203.0.113.7");
  t.mock.timers.setTime(midnight + 1000);
  await count(limiter, "203.0.113.8");
  await limiter.alarm();
  assert.deepEqual([...entries.keys()], ["d:2026-01-02:dmg:203.0.113.8"]);
  assert.equal(alarm(), midnight + 24 * 3600 * 1000);

  // what the Worker of an older deployment sent along: the day and its end as it saw them
  const late = await count(limiter, "203.0.113.9", { day: "2026-01-01", expiresAt: midnight / 1000 });
  assert.equal((await late.json()).reset, midnight / 1000 + 24 * 3600);
  assert.deepEqual([...entries.keys()].sort(), ["d:2026-01-02:dmg:203.0.113.8", "d:2026-01-02:dmg:203.0.113.9"]);
});

test("concurrent latest requests share revalidation and apply each caller's validator", async (t) => {
  const assetUrl = "https://github.com/yuzeguitarist/Deck/releases/download/v4.2.0/Deck.dmg";
  const etag = '"release-4.2.0"';
  let releaseUpstream;
  const gate = new Promise((resolve) => { releaseUpstream = resolve; });
  let calls = 0;

  installBindings(t, async (_url, options) => {
    calls += 1;
    if (calls === 1) {
      return Response.json({
        tag_name: "v4.2.0",
        assets: [{ name: "Deck.dmg", browser_download_url: assetUrl }],
      }, { headers: { etag } });
    }
    assert.equal(new Headers(options.headers).get("If-None-Match"), etag);
    await gate;
    return new Response(null, { status: 304, headers: { etag } });
  });

  // Prime the edge cache so the next concurrent revalidation hits the 304 refresh path.
  const prime = await request(releasePath + "/latest");
  assert.equal(prime.status, 200);

  const clientEtag = prime.headers.get("etag");
  const conditionalPromise = request(releasePath + "/latest", { "If-None-Match": clientEtag });
  const unconditionalPromise = request(releasePath + "/latest");
  // The requests overlap while the GitHub response is held.
  await new Promise((resolve) => setImmediate(resolve));
  const callsWhileWaiting = calls;
  releaseUpstream();

  const [conditionalResp, unconditionalResp] = await Promise.all([conditionalPromise, unconditionalPromise]);
  assert.equal(callsWhileWaiting, 2);
  assert.equal(conditionalResp.status, 304);
  assert.equal(await conditionalResp.text(), "");
  assert.equal(unconditionalResp.status, 200);
  const body = await unconditionalResp.json();
  assert.equal(body.tag_name, "v4.2.0");
  assert.equal(body.assets[0].browser_download_url,
    origin + "/gh/yuzeguitarist/Deck/releases/download/v4.2.0/Deck.dmg");
});

test("an expired revalidation cannot overwrite its replacement's cached release", async (t) => {
  const path = releasePath + "/latest";
  t.mock.timers.enable({ apis: ["Date"], now: midnight });
  let releaseOlder;
  const older = new Promise((resolve) => { releaseOlder = resolve; });
  let calls = 0;
  installBindings(t, async (_url, options) => {
    calls += 1;
    if (calls === 1) {
      await older;
      return Response.json({ tag_name: "v4.2.0" }, { headers: { etag: '"older-release"' } });
    }
    if (calls === 2) {
      return Response.json({ tag_name: "v4.3.0" }, { headers: { etag: '"newer-release"' } });
    }
    assert.equal(new Headers(options.headers).get("If-None-Match"), '"newer-release"');
    return new Response(null, { status: 304, headers: { etag: '"newer-release"' } });
  });

  const superseded = request(path);
  await new Promise((resolve) => setImmediate(resolve));
  assert.equal(calls, 1);
  t.mock.timers.setTime(midnight + 60_000);
  assert.equal((await (await request(path)).json()).tag_name, "v4.3.0");
  releaseOlder();
  assert.equal((await (await superseded).json()).tag_name, "v4.2.0");
  assert.equal((await (await request(path)).json()).tag_name, "v4.3.0");
  assert.equal(calls, 3);
});

test("an oversized latest release is not cached and a healthy retry succeeds", async (t) => {
  let calls = 0;
  installBindings(t, async (_url, options) => {
    assert.equal(new Headers(options.headers).get("If-None-Match"), null);
    calls += 1;
    return Response.json({
      tag_name: "v4.2.0",
      body: calls === 1 ? "x".repeat(4 * 1024 * 1024) : "Release notes",
    }, { headers: { etag: '"release"' } });
  });

  const path = releasePath + "/latest";
  assert.equal((await request(path)).status, 502);
  assert.equal((await (await request(path)).json()).body, "Release notes");
  assert.equal(calls, 2);
});

test("a legacy cache entry and validator cannot refresh the old releases representation", async (t) => {
  const legacyEtag = '"same-upstream-releases"';
  const releases = [
    { tag_name: "v4.3.0-draft", draft: true, assets: [] },
    {
      tag_name: "v4.2.0",
      draft: false,
      assets: [{
        name: "Deck.dmg",
        browser_download_url: "https://github.com/yuzeguitarist/Deck/releases/download/v4.2.0/Deck.dmg",
      }],
    },
  ];
  installBindings(t, async (_url, options) => {
    assert.equal(new Headers(options.headers).get("If-None-Match"), null);
    return Response.json(releases, { headers: { etag: legacyEtag } });
  }, [[origin + releasePath, Response.json(releases, { headers: { etag: legacyEtag } })]]);

  const response = await request(releasePath, { "If-None-Match": legacyEtag });
  assert.equal(response.status, 200);
  assert.notEqual(response.headers.get("etag"), legacyEtag);
  const items = await response.json();
  assert.equal(items.length, 1);
  assert.equal(items[0].tag_name, "v4.2.0");

  const unchanged = await request(releasePath, { "If-None-Match": response.headers.get("etag") });
  assert.equal(unchanged.status, 304);
  assert.equal(await unchanged.text(), "");
});

test("download redirect does not double-count against the dmg rate-limit bucket", async (t) => {
  const seenBuckets = [];
  const RATE_LIMITER = {
    idFromName() { return "global"; },
    get() {
      return {
        async fetch(_url, init) {
          const payload = JSON.parse(init.body);
          seenBuckets.push(payload.bucket);
          return Response.json({ allowed: true });
        },
      };
    },
  };

  installBindings(t, async (url) => {
    if (String(url).startsWith("https://api.github.com/")) {
      return Response.json({
        tag_name: "v4.2.0",
        assets: [{
          name: "Deck.dmg",
          browser_download_url: "https://github.com/yuzeguitarist/Deck/releases/download/v4.2.0/Deck.dmg",
        }],
      });
    }
    return new Response("dmg-bytes", { status: 200 });
  });

  const testEnv = { ...env, RATE_LIMITER };
  const redirectResp = await worker.fetch(
    new Request(origin + "/download/deck.dmg", { headers: { "CF-Connecting-IP": "203.0.113.5" } }),
    testEnv,
    {}
  );
  assert.equal(redirectResp.status, 302);
  const location = redirectResp.headers.get("location");
  assert.ok(location?.endsWith("/gh/yuzeguitarist/Deck/releases/download/v4.2.0/Deck.dmg"));

  const downloadResp = await worker.fetch(
    new Request(location, { headers: { "CF-Connecting-IP": "203.0.113.5" } }),
    testEnv,
    {}
  );
  assert.equal(downloadResp.status, 200);
  assert.deepEqual(seenBuckets, ["dmg_redirect", "dmg"]);
});
