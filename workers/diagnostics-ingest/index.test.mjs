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
