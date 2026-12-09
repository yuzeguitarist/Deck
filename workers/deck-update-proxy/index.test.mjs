import assert from "node:assert/strict";
import { test } from "node:test";
import worker from "./index.js";

const origin = "https://updates.example.test";
const releasePath = "/repos/yuzeguitarist/Deck/releases";
const env = { UPSTREAM_RETRIES: "0", STRICT_LATEST_REVALIDATE: "true" };

function installBindings(t, upstream) {
  const entries = new Map();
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

test("conditional latest release refresh retains the ETag and sends no body", async (t) => {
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
  assert.equal(first.headers.get("etag"), etag);
  const body = await first.json();
  assert.equal(body.assets[0].browser_download_url,
    origin + "/gh/yuzeguitarist/Deck/releases/download/v4.2.0/Deck.dmg");

  const unchanged = await request(releasePath + "/latest", { "If-None-Match": etag });
  assert.equal(unchanged.status, 304);
  assert.equal(unchanged.headers.get("etag"), etag);
  assert.equal(await unchanged.text(), "");
  const internalHeaders = [...unchanged.headers.keys()].filter((name) => name.startsWith("x-deck-cache-"));
  assert.deepEqual(internalHeaders, []);
  assert.equal(fetch.mock.callCount(), 2);
});
