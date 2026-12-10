import assert from "node:assert/strict";
import { test } from "node:test";
import worker from "./index.ts";

const origin = "https://diagnostics.example.test";

test("accepted reports preserve exact bytes and gzip metadata", async () => {
  const bytes = Uint8Array.of(0x1f, 0x8b, 0x00, 0xff);
  for (const knownLength of [true, false]) {
    const records = [];
    const REPORTS = {
      async put(key, input, metadata) {
        const body = await new Response(input).arrayBuffer();
        records.push({ key, bytes: new Uint8Array(body), ...metadata });
      },
    };
    const headers = {
      Authorization: "Bearer fixture-upload",
      "Content-Type": "application/octet-stream",
      "Content-Encoding": "gzip",
      "X-Client-Id": "test/client",
      "X-App-Version": "6.2",
    };
    if (knownLength) headers["Content-Length"] = String(bytes.length);

    const response = await worker.fetch(new Request(origin + "/v1/report", {
      method: "POST",
      headers,
      body: bytes,
    }), { REPORTS, UPLOAD_TOKEN: "fixture-upload" }, {});

    assert.equal(response.status, 201);
    assert.equal(records.length, 1);
    const [report] = records;
    assert.deepEqual(await response.json(), { ok: true, key: report.key });
    assert.match(report.key, /^test_client\/\d{4}-\d{2}-\d{2}\/.+-[a-f0-9]{12}\.bin$/);
    assert.deepEqual(report.bytes, bytes);
    assert.deepEqual(report.httpMetadata, {
      contentType: "application/octet-stream",
      contentEncoding: "gzip",
    });
    assert.equal(report.customMetadata.appVersion, "6.2");
  }
});

test("listing forwards the input cursor, clamps page size and returns the storage cursor", async () => {
  const uploaded = new Date("2026-01-02T03:04:05.000Z");
  const REPORTS = {
    async list(options) {
      assert.deepEqual(options, { prefix: "client/", limit: 200, cursor: "previous" });
      return { cursor: "next", truncated: true, objects: [{ key: "client/report.bin", size: 4, uploaded }] };
    },
  };
  const response = await worker.fetch(new Request(origin + "/v1/list?prefix=client%2F&limit=250&cursor=previous", {
    headers: { Authorization: "Bearer fixture-read" },
  }), { REPORTS, READ_TOKEN: "fixture-read" }, {});

  assert.equal(response.status, 200);
  assert.deepEqual(await response.json(), {
    ok: true,
    prefix: "client/",
    cursor: "next",
    truncated: true,
    objects: [{ key: "client/report.bin", size: 4, uploaded: uploaded.toISOString() }],
  });
});

test("rejects malformed Content-Length and forged or oversized streamed bodies", async () => {
  let putCalled = false;
  const REPORTS = {
    async put() { putCalled = true; },
  };
  const env = { REPORTS, UPLOAD_TOKEN: "fixture-upload" };

  // Malformed Content-Length (e.g. "10foo") must return 400.
  const malformed = await worker.fetch(new Request(origin + "/v1/report", {
    method: "POST",
    headers: {
      Authorization: "Bearer fixture-upload",
      "Content-Type": "application/json",
      "Content-Length": "10foo",
    },
    body: "{}",
  }), env, {});
  assert.equal(malformed.status, 400);

  // Oversized stream without Content-Length stops once it exceeds 5 MB.
  let chunksPulled = 0;
  const oversizedStream = new ReadableStream({
    pull(controller) {
      chunksPulled += 1;
      controller.enqueue(new Uint8Array(1024 * 1024));
    },
  });
  const unannounced = await worker.fetch(new Request(origin + "/v1/report", {
    method: "POST",
    headers: {
      Authorization: "Bearer fixture-upload",
      "Content-Type": "application/octet-stream",
    },
    body: oversizedStream,
    duplex: "half",
  }), env, {});
  assert.equal(unannounced.status, 413);
  // Stop promptly at the 5 MB boundary (allowing at most 1 pre-buffered chunk in ReadableStream's default HWM).
  assert.ok(chunksPulled >= 6 && chunksPulled <= 7, `expected 6-7 chunks pulled, got ${chunksPulled}`);

  // Spoofed small Content-Length with an oversized stream must also return 413.
  const spoofedStream = new ReadableStream({
    pull(controller) {
      controller.enqueue(new Uint8Array(2 * 1024 * 1024));
    },
  });
  const spoofed = await worker.fetch(new Request(origin + "/v1/report", {
    method: "POST",
    headers: {
      Authorization: "Bearer fixture-upload",
      "Content-Type": "application/octet-stream",
      "Content-Length": "4",
    },
    body: spoofedStream,
    duplex: "half",
  }), env, {});
  assert.equal(spoofed.status, 413);

  // Mismatched small Content-Length returns 400.
  const mismatched = await worker.fetch(new Request(origin + "/v1/report", {
    method: "POST",
    headers: {
      Authorization: "Bearer fixture-upload",
      "Content-Type": "application/json",
      "Content-Length": "100",
    },
    body: "{}",
  }), env, {});
  assert.equal(mismatched.status, 400);
  assert.equal(putCalled, false);
});

test("rejects disallowed media types, wrong bearer tokens, and hardens download headers", async () => {
  const REPORTS = {
    async put() { assert.fail("should not store"); },
    async get(key) {
      assert.equal(key, "client/2026-01-02/report.bin");
      return {
        body: new Uint8Array([0x7b, 0x7d]),
        httpEtag: '"etag-1"',
        writeHttpMetadata(headers) {
          headers.set("content-type", "text/html");
        },
      };
    },
  };
  const env = { REPORTS, UPLOAD_TOKEN: "fixture-upload", READ_TOKEN: "fixture-read" };

  const wrongAuth = await worker.fetch(new Request(origin + "/v1/report", {
    method: "POST",
    headers: {
      Authorization: "Bearer wrong-token",
      "Content-Type": "application/json",
    },
    body: "{}",
  }), env, {});
  assert.equal(wrongAuth.status, 401);

  const htmlUpload = await worker.fetch(new Request(origin + "/v1/report", {
    method: "POST",
    headers: {
      Authorization: "Bearer fixture-upload",
      "Content-Type": "text/html",
    },
    body: "<script>alert(1)</script>",
  }), env, {});
  assert.equal(htmlUpload.status, 415);

  const badEncoding = await worker.fetch(new Request(origin + "/v1/report", {
    method: "POST",
    headers: {
      Authorization: "Bearer fixture-upload",
      "Content-Type": "application/json",
      "Content-Encoding": "br",
    },
    body: "{}",
  }), env, {});
  assert.equal(badEncoding.status, 400);

  const traversalDownload = await worker.fetch(new Request(origin + "/v1/report/..%2Fsecret", {
    headers: { Authorization: "Bearer fixture-read" },
  }), env, {});
  assert.equal(traversalDownload.status, 400);

  const download = await worker.fetch(new Request(origin + "/v1/report/client%2F2026-01-02%2Freport.bin", {
    headers: { Authorization: "Bearer fixture-read" },
  }), env, {});
  assert.equal(download.status, 200);
  assert.equal(download.headers.get("content-type"), "application/octet-stream");
  assert.equal(download.headers.get("content-disposition"), "attachment");
  assert.equal(download.headers.get("x-content-type-options"), "nosniff");
  assert.equal(download.headers.get("content-security-policy"), "default-src 'none'; sandbox");
});
