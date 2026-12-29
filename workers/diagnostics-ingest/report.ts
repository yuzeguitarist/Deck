// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

// The same closed schema is used at ingestion and before merging downloaded reports.
const operations = new Set([
  "startup", "renewal", "panelOpen", "capture", "historyWrite", "pasteboardWrite", "pasteTarget", "pasteShortcut",
  "queuePaste", "searchExact", "searchFuzzy", "searchMixed", "searchRegex", "searchSemantic",
  "textRecognition", "plugin", "aiReply", "syncOpen", "syncHistory", "updateCheck",
  "inputTap", "historyKeyAccess", "historyKeyMetadata", "historyKeyOriginal", "historyKeyLocal",
  "historyKeyCreate", "historyKeySave", "historySchema", "historyEncrypt", "historyDecrypt", "historyExportRead",
  "historyRecovery",
]);
const outcomes = new Set([
  "success", "empty", "cancelled", "marksUpdated", "failed", "keyUnavailable", "prepareFailed", "databaseFailed", "missingContent",
  "writeFailed", "permissionDenied", "targetChanged", "clipboardChanged", "workerFailed", "timeout",
  "networkFailed", "invalidResponse",
  "keychainInvalid", "keychainMissing", "keychainUnavailable", "itemDecodeFailed", "authenticationFailed",
  "interactionNotAllowed", "interactionRequired", "missingEntitlement", "duplicateItem", "unsupported",
  "retrySuppressed", "unreadable",
]);
const counters = [
  "sessions", "interruptedRuns", "samples", "peakFootprintMiB", "cpuMilliseconds", "awakeMilliseconds",
  "diskReadKiB", "diskWriteKiB", "wakeups", "pressureWarnings", "pressureCritical",
];
const uuid = /^[0-9a-f]{8}-(?:[0-9a-f]{4}-){3}[0-9a-f]{12}$/i;
const version = /^\d+(?:\.\d+){0,2}$/;

export function validIdentifier(value: unknown): value is string {
  return typeof value === "string" && uuid.test(value);
}

function fields(value: unknown, names: string[]): value is Record<string, unknown> {
  return typeof value === "object" && value !== null && !Array.isArray(value)
    && Object.keys(value).length === names.length && names.every(name => Object.hasOwn(value, name));
}

function integer(value: unknown): value is number {
  return typeof value === "number" && Number.isSafeInteger(value) && value >= 0;
}

function validDay(day: unknown): day is string {
  if (typeof day !== "string" || !/^\d{4}-\d{2}-\d{2}$/.test(day)) return false;
  const date = new Date(day);
  return Number.isFinite(date.getTime()) && date.toISOString().slice(0, 10) === day;
}

function validMetrics(rows: unknown): boolean {
  if (!Array.isArray(rows) || rows.length > operations.size * outcomes.size) return false;
  const seen = new Set<string>();
  for (const row of rows) {
    if (!fields(row, ["operation", "outcome", "bins"])) return false;
    const { operation, outcome, bins } = row;
    if (typeof operation !== "string" || !operations.has(operation)
      || typeof outcome !== "string" || !outcomes.has(outcome)
      || !Array.isArray(bins) || !bins.length || bins.length > 64 || !bins.every(integer)
      || bins[bins.length - 1] === 0 || !Number.isSafeInteger(bins.reduce((a, b) => a + b, 0))) return false;
    const key = operation + "/" + outcome;
    if (seen.has(key)) return false;
    seen.add(key);
  }
  return true;
}

function validIssue(row: unknown): boolean {
  const keys = ["level", "source", "line", "count"];
  if (!fields(row, keys) && !fields(row, [...keys, "code"])) return false;
  return (row.level === "ERROR" || row.level === "WARNING")
    && typeof row.source === "string" && /^[A-Za-z][A-Za-z0-9_+-]*\.swift$/.test(row.source)
    && integer(row.line) && integer(row.count) && row.count > 0
    && (row.code === undefined || Number.isSafeInteger(row.code));
}

export function validReport(value: unknown): value is { reportId: string; clientId: string; day: string } {
  if (!fields(value, ["schemaVersion", "reportId", "clientId", "day", "environment", "metrics", "issues", "resources"])) return false;
  const { schemaVersion, reportId, clientId, day, environment, metrics, issues, resources } = value;
  return schemaVersion === 2 && validIdentifier(reportId) && validIdentifier(clientId) && validDay(day)
    && fields(environment, ["appVersion", "appBuild", "osVersion", "architecture", "access"])
    && fields(environment.access, ["accessibility", "inputMonitoring", "historyEncryption"])
    && (environment.access.accessibility === "missing" || environment.access.accessibility === "limited"
      || environment.access.accessibility === "granted")
    && typeof environment.access.inputMonitoring === "boolean" && typeof environment.access.historyEncryption === "boolean"
    && ["appVersion", "appBuild", "osVersion"].every(key => {
      const field = environment[key];
      return typeof field === "string" && version.test(field);
    })
    && (environment.architecture === "arm64" || environment.architecture === "x86_64")
    && fields(resources, counters) && counters.every(key => integer(resources[key]))
    && validMetrics(metrics) && Array.isArray(issues) && issues.every(validIssue);
}
