// Copyright © 2024–2027 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import { createHash } from "node:crypto";
import { readFile } from "node:fs/promises";
import { parseArgs } from "node:util";
import { validIdentifier, validReport } from "./report.ts";

// Make a diff between two summaries independent of upload order and JSON encoder key order.
const compare = new Intl.Collator("en", { numeric: true }).compare;

// A live preview keeps the same id as its counters grow. Compare content without retaining every report.
function fingerprint(report) {
  const json = JSON.stringify(report, (_, value) => {
    if (!value || typeof value !== "object" || Array.isArray(value)) return value;
    return Object.fromEntries(Object.keys(value).sort().map(key => [key, value[key]]));
  });
  return createHash("sha256").update(json).digest("base64");
}

function orderedCounts(counts) {
  return Object.fromEntries(Object.entries(counts).sort(([a], [b]) => compare(a, b)));
}

function percentile(bins, fraction) {
  let rank = Math.ceil(bins.reduce((sum, n) => sum + n, 0) * fraction);
  for (const [index, count] of bins.entries()) {
    rank -= count;
    if (rank <= 0) return 2 ** index;
  }
  return null;
}

function addReport(group, { clientId, metrics, issues, resources }) {
  group.reports++;
  group.clients.add(clientId);
  for (const [key, count] of Object.entries(resources)) {
    if (key === "peakFootprintMiB") {
      if (resources.samples) group.peaks.push(count);
    } else {
      group.resources[key] = (group.resources[key] ?? 0) + count;
    }
  }
  for (const { operation, outcome, bins } of metrics) {
    if (!group.operations.has(operation)) {
      group.operations.set(operation, {
        operation, clients: new Set(), failedClients: new Set(), attempts: 0, failed: 0, outcomes: {}, bins: [],
      });
    }
    const row = group.operations.get(operation);
    row.clients.add(clientId);
    const count = bins.reduce((sum, n) => sum + n, 0);
    row.attempts += count;
    row.outcomes[outcome] = (row.outcomes[outcome] ?? 0) + count;
    if (outcome === "success" || outcome === "empty" || outcome === "marksUpdated") {
      bins.forEach((value, i) => { row.bins[i] = (row.bins[i] ?? 0) + value; });
    } else if (outcome !== "cancelled") {
      row.failed += count;
      row.failedClients.add(clientId);
    }
  }
  for (const { level, source, line, code, count } of issues) {
    const key = JSON.stringify([level, source, line, code]);
    if (!group.issues.has(key)) group.issues.set(key, { level, source, line, code, count: 0, clients: new Set() });
    const issue = group.issues.get(key);
    issue.clients.add(clientId);
    issue.count += count;
  }
}

function finish(group) {
  const { resources, peaks } = group;
  const seconds = resources.awakeMilliseconds / 1000;
  peaks.sort((a, b) => a - b);
  return {
    ...group.dimensions,
    reports: group.reports,
    installations: group.clients.size,
    resources: {
      ...orderedCounts(resources),
      p95SampledPeakMiB: peaks[Math.ceil(peaks.length * 0.95) - 1] ?? null,
      wakeupsPerSecond: seconds ? resources.wakeups / seconds : null,
      cpuPercent: seconds ? 100 * resources.cpuMilliseconds / resources.awakeMilliseconds : null,
    },
    operations: Array.from(group.operations.values(), ({ clients, failedClients, bins, outcomes, ...row }) => {
      const completed = row.attempts - (outcomes.cancelled ?? 0);
      return {
        ...row, outcomes: orderedCounts(outcomes), installations: clients.size, failedInstallations: failedClients.size,
        failureRate: completed ? row.failed / completed : null,
        p50UpperMs: percentile(bins, 0.5), p95UpperMs: percentile(bins, 0.95), p99UpperMs: percentile(bins, 0.99),
      };
    }).sort((a, b) => b.failedInstallations - a.failedInstallations || b.attempts - a.attempts
      || compare(a.operation, b.operation)),
    issues: Array.from(group.issues.values(), ({ clients, ...issue }) => ({ ...issue, installations: clients.size }))
      .sort((a, b) => b.installations - a.installations || b.count - a.count
        || compare(JSON.stringify(a), JSON.stringify(b))),
  };
}

export async function summarize(reports, { byDay = false, bySystem = false, byAccess = false, clientId } = {}) {
  if (clientId !== undefined && !validIdentifier(clientId)) {
    throw new Error("Set DECK_DIAGNOSTICS_CLIENT_ID to the installation identifier provided for support");
  }
  const selected = clientId?.toLowerCase();
  const seen = new Map();
  const groups = new Map();
  for await (const report of reports) {
    if (!validReport(report)) throw new Error("Invalid v2 report");
    const installation = report.clientId.toLowerCase();
    if (selected && installation !== selected) continue;
    const id = report.reportId.toLowerCase();
    const digest = fingerprint(report);
    if (seen.has(id)) {
      if (seen.get(id) !== digest) throw new Error("Conflicting snapshots of one report. Supply only the latest copy.");
      continue;
    }
    seen.set(id, digest);
    const { appVersion, appBuild, architecture, osVersion } = report.environment;
    const dimensions = { appVersion, appBuild };
    if (byDay) dimensions.day = report.day;
    if (bySystem) Object.assign(dimensions, { architecture, osVersion });
    if (byAccess) {
      const { accessibility, inputMonitoring, historyEncryption } = report.environment.access;
      dimensions.access = { accessibility, inputMonitoring, historyEncryption };
    }
    const key = JSON.stringify(dimensions);
    if (!groups.has(key)) {
      groups.set(key, {
        dimensions, reports: 0, clients: new Set(), operations: new Map(), issues: new Map(), resources: {}, peaks: [],
      });
    }
    addReport(groups.get(key), { ...report, clientId: installation });
  }
  return Array.from(groups).sort(([a], [b]) => compare(a, b)).map(([, group]) => finish(group));
}

export async function* remoteReports(token) {
  if (!token) throw new Error("Set DECK_DIAGNOSTICS_READ_TOKEN for --remote");
  async function get(path) {
    const response = await fetch("https://deck-diagnostics-ingest.deckclip.app" + path, {
      headers: { Authorization: "Bearer " + token }, redirect: "error",
    });
    if (!response.ok) throw new Error("Reading diagnostics failed (HTTP " + response.status + ")");
    return response.json();
  }
  const query = new URLSearchParams({ prefix: "v2/" });
  while (true) {
    const page = await get("/v1/list?" + query);
    for (const { key } of page.objects) {
      if (key.endsWith(".json")) yield await get("/v1/report/" + encodeURIComponent(key));
    }
    if (!page.truncated) break;
    if (!page.cursor || query.get("cursor") === page.cursor) throw new Error("Missing next page");
    query.set("cursor", page.cursor);
  }
}

async function* localReports(files) {
  for (const path of files) {
    const data = JSON.parse(await readFile(path, "utf8"));
    if (Array.isArray(data)) yield* data;
    else yield data;
  }
}

if (import.meta.main) {
  const { values, positionals } = parseArgs({
    options: {
      remote: { type: "boolean" }, "by-day": { type: "boolean" }, "by-system": { type: "boolean" },
      "by-access": { type: "boolean" }, client: { type: "boolean" },
    },
    allowPositionals: true,
  });
  if (Boolean(values.remote) === Boolean(positionals.length)) {
    throw new Error("Usage: node summary.mjs [--by-day] [--by-system] [--by-access] [--client] (--remote | report.json ...)");
  }
  const reports = values.remote ? remoteReports(process.env.DECK_DIAGNOSTICS_READ_TOKEN) : localReports(positionals);
  const groups = await summarize(reports, {
    byDay: values["by-day"], bySystem: values["by-system"], byAccess: values["by-access"],
    clientId: values.client ? process.env.DECK_DIAGNOSTICS_CLIENT_ID?.trim() ?? "" : undefined,
  });
  console.log(JSON.stringify(groups, null, 2));
}
