import assert from "node:assert/strict";
import { test } from "node:test";
import worker from "./index.ts";

function report() {
  return {
    reportId: crypto.randomUUID(), clientId: crypto.randomUUID(), day: "2026-12-01",
    environment: {
      appVersion: "1.5.0", appBuild: "7", osVersion: "15.1.0", architecture: "arm64",
      access: { accessibility: "missing", inputMonitoring: false, historyEncryption: false },
    },
    resources: {
      sessions: 1, interruptedRuns: 0, samples: 2, peakFootprintMiB: 43, cpuMilliseconds: 106,
      awakeMilliseconds: 10000, diskReadKiB: 8, diskWriteKiB: 4, wakeups: 51, pressureWarnings: 0, pressureCritical: 0,
    },
    metrics: [
      { operation: "historyWrite", outcome: "success", bins: [0, 3, 5] },
      { operation: "historyWrite", outcome: "databaseFailed", bins: [0, 1] },
      { operation: "historyWrite", outcome: "cancelled", bins: [1] },
    ],
    issues: [{ level: "ERROR", source: "Storage+Write.swift", line: 42, code: -3, count: 8 }],
  };
}

function post(value, REPORTS, token = "upload", headers = {}) {
  return worker.fetch(new Request("https://diagnostics.example.test/report", {
    method: "POST", headers: { Authorization: "Bearer " + token, "Content-Type": "application/json", ...headers },
    body: JSON.stringify(value),
  }), { REPORTS, UPLOAD_TOKEN: "upload" }, {});
}

test("daily reports are authenticated, write-once and idempotent on a lost response", async () => {
  const values = new Map();
  const REPORTS = {
    async put(key, value, options) {
      assert.equal(options.onlyIf.get("If-None-Match"), "*");
      if (values.has(key)) return null;
      values.set(key, await new Response(value).json());
      return { key };
    },
  };
  const input = report();
  assert.equal((await post(input, REPORTS, "wrong")).status, 401);
  assert.equal((await post(input, REPORTS)).status, 201);
  const length = String(Buffer.byteLength(JSON.stringify(input)));
  assert.equal((await post(input, REPORTS, "upload", { "Content-Length": length })).status, 200);
  assert.equal(values.size, 1);
  assert.deepEqual(values.get(input.day + "/" + input.reportId + ".json"), input);
});

test("rejects free text, unrecognized dimensions and malformed distributions before writing", async () => {
  const writes = [];
  for (const change of [
    r => { r.logs = ["sensitive"]; },
    r => { r.environment.machineName = "someone"; },
    r => { r.environment.osVersion = "not a version"; },
    r => { r.day = "2026-02-31"; },
    r => { r.clientId = "my name"; },
    r => { r.issues[0].source = "/Users/example/Secret.swift"; },
    r => { r.issues[0].message = "file:///Users/example/secret"; },
    r => { r.resources.samples = -1; },
    r => { r.metrics[0].operation = "clipboard contents"; },
    r => { r.metrics[0].bins = [0]; },
    r => { r.metrics[0].bins = [1.5]; },
    r => { r.metrics[0].bins = [Number.MAX_SAFE_INTEGER + 1]; },
    r => { r.metrics.push(r.metrics[0]); },
  ]) {
    const input = report();
    change(input);
    assert.equal((await post(input, { put: key => writes.push(key) })).status, 400, String(change));
  }
  assert.equal(writes.length, 0);
});

test("merges observations across installations, never averages percentiles or counts a retry twice", async () => {
  const { summarize } = await import("./summary.mjs");
  const a = report();
  const b = report();
  b.metrics = [
    { operation: "historyWrite", outcome: "success", bins: [1000] },
    { operation: "searchExact", outcome: "empty", bins: [0, 0, 0, 1] },
    { operation: "aiReply", outcome: "cancelled", bins: [1] },
  ];
  const newer = report();
  newer.environment.appBuild = "8";
  const groups = await summarize([a, b, structuredClone(a), newer]);
  assert.equal(groups.length, 2);
  const group = groups.find(g => g.appBuild === "7");
  assert.equal(group.installations, 2);
  assert.equal(group.reports, 2);
  assert.equal(group.resources.wakeupsPerSecond, 5.1);
  assert.equal(group.issues[0].installations, 2);
  assert.equal(group.issues[0].count, 16);
  const write = group.operations.find(row => row.operation === "historyWrite");
  assert.equal(write.attempts, 1010);
  assert.equal(write.failed, 1);
  assert.equal(write.failureRate, 1 / 1009);
  assert.equal(write.failedInstallations, 1);
  assert.equal(write.p95UpperMs, 1);
  assert.equal(write.outcomes.databaseFailed, 1);
  const empty = group.operations.find(row => row.operation === "searchExact");
  assert.equal(empty.p50UpperMs, 8);
  assert.equal(empty.failureRate, 0);
  const cancelled = group.operations.find(row => row.operation === "aiReply");
  assert.equal(cancelled.failureRate, null);
  assert.equal(cancelled.p95UpperMs, null);
  assert.ok(!JSON.stringify(groups).includes(a.clientId));
  assert.ok(!JSON.stringify(groups).includes(b.reportId));
});

test("a live preview and a later snapshot cannot silently replace each other", async () => {
  const { summarize } = await import("./summary.mjs");
  const first = report();
  const copy = structuredClone(first);
  copy.environment = Object.fromEntries(Object.entries(copy.environment).reverse());
  assert.deepEqual(await summarize([first, copy]), await summarize([first]));
  const later = structuredClone(first);
  later.metrics.push({ operation: "historyKeyAccess", outcome: "keyUnavailable", bins: [1] });
  for (const pair of [[first, later], [later, first]]) {
    await assert.rejects(summarize(pair), /conflicting snapshots/i);
  }
});

test("can isolate a date and macOS version without splitting the default build totals", async () => {
  const { summarize } = await import("./summary.mjs");
  const a = report();
  const b = report();
  b.day = "2026-12-02";
  const c = report();
  c.environment.osVersion = "26.0.0";
  const inputs = [a, b, c];
  assert.equal((await summarize(inputs)).length, 1);
  assert.equal((await summarize(inputs, { byDay: true })).length, 2);
  assert.equal((await summarize(inputs, { bySystem: true })).length, 2);
  assert.equal((await summarize(inputs, { byDay: true, bySystem: true })).length, 3);
});

test("remote summaries read every page with the read credential and merge repeated installations", async t => {
  const { remoteReports, summarize } = await import("./summary.mjs");
  const a = report();
  const b = report();
  b.clientId = a.clientId.toUpperCase();
  b.day = "2026-12-02";
  const objects = new Map([a, b].map(r => [r.day + "/" + r.reportId + ".json", r]));
  const [first, second] = objects.keys();
  const cursors = [];
  const REPORTS = {
    async list({ prefix, cursor }) {
      assert.equal(prefix, "");
      cursors.push(cursor);
      return cursor
        ? { objects: [{ key: second }], truncated: false }
        : { objects: [{ key: first }], truncated: true, cursor: "next+/=" };
    },
    async get(key) {
      assert.ok(objects.has(key));
      return {
        body: JSON.stringify(objects.get(key)),
        writeHttpMetadata(headers) { headers.set("Content-Type", "application/json"); },
      };
    },
  };
  t.mock.method(globalThis, "fetch", async (url, init) => {
    assert.equal(new URL(url).origin, "https://deck-diagnostics-ingest.deckclip.app");
    assert.equal(init.redirect, "error");
    const result = await worker.fetch(new Request(url, init), { REPORTS, READ_TOKEN: "read", UPLOAD_TOKEN: "upload" }, {});
    if (result.ok) assert.equal(result.headers.get("cache-control"), "no-store");
    return result;
  });
  await assert.rejects(summarize(remoteReports("upload")), /401/);
  const [group] = await summarize(remoteReports("read"));
  assert.deepEqual(cursors, [undefined, "next+/="]);
  assert.equal(group.installations, 1);
  assert.equal(group.reports, 2);
  assert.equal(group.issues[0].installations, 1);
  assert.equal(group.operations[0].failedInstallations, 1);
  assert.equal(group.operations[0].attempts, 20);
});

test("the CLI accepts the Mac preview together with individual report files", async t => {
  const { execFileSync } = await import("node:child_process");
  const { mkdtemp, rm, writeFile } = await import("node:fs/promises");
  const { tmpdir } = await import("node:os");
  const { join } = await import("node:path");
  const dir = await mkdtemp(join(tmpdir(), "deck-analytics-"));
  t.after(() => rm(dir, { recursive: true, force: true }));
  const preview = join(dir, "preview.json");
  const single = join(dir, "report.json");
  const first = report();
  const second = report();
  await writeFile(preview, JSON.stringify([first, second]));
  await writeFile(single, JSON.stringify(first));
  const result = execFileSync(process.execPath, [join(import.meta.dirname, "summary.mjs"), preview, single], {
    encoding: "utf8", stdio: "pipe",
  });
  const [group] = JSON.parse(result);
  assert.equal(group.reports, 2);
  assert.equal(group.installations, 2);
  assert.ok(!result.includes(first.clientId));
});

test("build comparisons are stable across upload order and JSON key order", async () => {
  const { summarize } = await import("./summary.mjs");
  const a = report();
  const b = report();
  b.resources = Object.fromEntries(Object.entries(b.resources).reverse());
  b.metrics.reverse();
  for (const [r, operation] of [[a, "panelOpen"], [b, "capture"]]) {
    r.metrics.push({ operation, outcome: "success", bins: [1] });
    r.issues[0].line = r === a ? 100 : 12;
  }
  const newer = report();
  newer.environment.appBuild = "10";
  const first = await summarize([a, b, newer]);
  const second = await summarize([newer, b, a]);
  assert.equal(first[0].appBuild, "7");
  assert.equal(JSON.stringify(first), JSON.stringify(second));
});

test("access cohorts separate permission changes and key failures without counting missing optional items as corruption", async () => {
  const { summarize } = await import("./summary.mjs");
  const a = report();
  a.environment.access = { accessibility: "limited", inputMonitoring: false, historyEncryption: true };
  a.metrics = [
    { operation: "historyKeyOriginal", outcome: "keychainInvalid", bins: [1] },
    { operation: "historyKeyLocal", outcome: "empty", bins: [3] },
    { operation: "historyKeyOriginal", outcome: "authenticationFailed", bins: [1] },
    { operation: "historyKeyOriginal", outcome: "cancelled", bins: [1] },
  ];
  const b = report();
  b.clientId = a.clientId;
  b.environment.access = { accessibility: "granted", inputMonitoring: true, historyEncryption: false };
  b.metrics = [{ operation: "inputTap", outcome: "success", bins: [1] }];
  const [whole] = await summarize([a, b]);
  assert.equal(whole.installations, 1);
  const groups = await summarize([a, b], { byAccess: true });
  assert.equal(groups.length, 2);
  const protectedGroup = groups.find(g => g.access.historyEncryption);
  assert.deepEqual(protectedGroup.access, a.environment.access);
  const original = protectedGroup.operations.find(x => x.operation === "historyKeyOriginal");
  assert.equal(original.failed, 2);
  assert.equal(original.failedInstallations, 1);
  assert.equal(original.outcomes.keychainInvalid, 1);
  assert.equal(protectedGroup.operations.find(x => x.operation === "historyKeyLocal").failed, 0);
  assert.equal(groups.find(g => !g.access.historyEncryption).operations[0].operation, "inputTap");
  assert.ok(!JSON.stringify(groups).includes(a.clientId));
});

test("permissions and Keychain reports have no room for an app name, item, account or error text", async () => {
  for (const change of [
    r => { r.environment.access.account = "private"; },
    r => { r.environment.access.accessibility = "com.example.app"; },
    r => { r.environment.access.inputMonitoring = "yes"; },
    r => { r.environment.access.historyEncryption = 1; },
    r => { r.metrics[0].keychainItem = "private"; },
    r => { r.metrics[0].outcome = "secret error text"; },
  ]) {
    const input = report();
    input.environment.access = { accessibility: "granted", inputMonitoring: true, historyEncryption: true };
    change(input);
    assert.equal((await post(input, {})).status, 400);
  }
});

test("an installation supplied for support restricts the analysis without printing identifiers", async () => {
  const { summarize } = await import("./summary.mjs");
  const a = report();
  const b = report();
  b.metrics = [{ operation: "historyKeyOriginal", outcome: "itemDecodeFailed", bins: [1] }];
  const reports = [a, b];
  const result = await summarize(reports, { clientId: b.clientId.toUpperCase(), byAccess: true });
  assert.equal(result[0].reports, 1);
  assert.equal(result[0].operations[0].outcomes.itemDecodeFailed, 1);
  assert.ok(!JSON.stringify(result).includes(b.clientId));
  assert.deepEqual(await summarize(reports, { clientId: crypto.randomUUID() }), []);
  await assert.rejects(summarize(reports, { clientId: "" }), /identifier/);
});

test("bringing history marks in line with encryption is a completed schema operation", async () => {
  const { summarize } = await import("./summary.mjs");
  const a = report();
  a.environment.access.historyEncryption = true;
  a.metrics = [
    { operation: "historySchema", outcome: "success", bins: [2] },
    { operation: "historySchema", outcome: "marksUpdated", bins: [0, 0, 1] },
  ];
  const [group] = await summarize([a], { byAccess: true });
  assert.equal(group.operations[0].failed, 0);
  assert.equal(group.operations[0].outcomes.marksUpdated, 1);
  assert.equal(group.operations[0].p95UpperMs, 4);
});
