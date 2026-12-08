// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

// Runs a script the AI wrote, in a process of its own that can do nothing but compute. Tools are
// asked for on standard output, one JSON object a line, and answered on standard input.
(function (shell) {
    "use strict";
    const emit = shell.print, next = shell.readline, settle = shell.drainMicrotasks;
    // Removes the globals of the shell. The sandbox denies access to files and the network.
    for (const name of ["print", "printErr", "readline", "read", "readFile", "writeFile", "load", "loadString", "run", "runString",
        "quit", "drainMicrotasks", "createGlobalObject", "checkModuleSyntax", "loadModule", "checkScriptSyntax", "setTimeout",
        "openFile", "callerSourceOrigin", "generateHeapSnapshot", "$vm", "$", "$262", "jscOptions", "dumpAndResetPasDebugSpectrum"]) {
        try { delete shell[name]; shell[name] = undefined; } catch (_) { }
    }
    const { stringify, parse } = JSON;
    const send = message => emit(stringify(message));
    const waiting = new Map();
    let calls = 0;

    class ToolError extends Error {
        constructor(tool, message) { super(message); this.name = "ToolError"; this.tool = tool; }
    }

    const { code, input, names, help } = parse(next());
    const call = tool => (args = {}) => new Promise((resolve, reject) => {
        const message = stringify({ call: ++calls, tool, args });
        waiting.set(calls, { resolve, reject, tool });
        emit(message);
    });
    const tools = new Proxy(Object.freeze(Object.fromEntries(names.map(name => [name, call(name)]))), {
        get(known, name) {
            if (typeof name !== "string" || name in known || name === "then") return known[name];
            throw new ToolError(name, `There is no tools.${name}. There are: ${names.join(", ")}`);
        }
    });

    const shown = value => {
        if (typeof value === "string") return value;
        if (value instanceof Error) return String(value);
        const text = stringify(value, (_, it) => typeof it === "bigint" ? String(it) : it instanceof Map ? Object.fromEntries(it) : it instanceof Set ? [...it] : it);
        return text === undefined ? String(value) : text;
    };
    const written = [];
    const log = (...values) => { written.push(values.map(shown).join(" ")); };
    const console = { log, info: log, warn: log, error: log, debug: log };

    // Maps a line number back to the script; the wrapper function adds two lines.
    const place = error => {
        if (error instanceof ToolError) return "";
        const found = /script\.js:(\d+)/.exec(String(error && error.stack));
        const line = error && error.line && !found ? error.line : found && Number(found[1]);
        return line > 2 ? ` (line ${line - 2})` : "";
    };
    const told = error => (error instanceof Error ? `${error.name}: ${error.message}` : shown(error)) + place(error);
    const finish = ({ value, error }) => {
        const message = {};
        try {
            if (error !== undefined) message.error = told(error);
            else if (value !== undefined && value !== null) message.value = shown(value);
        } catch (problem) {
            message.error = `The script has run, but what it returned cannot be written as text: ${problem.message}`;
        }
        message.log = written.join("\n");
        send(message);
    };

    let outcome;
    try {
        const AsyncFunction = Object.getPrototypeOf(async function () { }).constructor;
        const script = new AsyncFunction("tools", "help", "input", "console", `${code}\n//# sourceURL=script.js`);
        script(tools, name => help[name] ?? `There is no tools.${name}. There are: ${names.join(", ")}`, input, console).then(
            value => { outcome = { value }; },
            error => { outcome = { error: error ?? "unknown" }; });
    } catch (error) {
        outcome = { error };
    }
    settle();
    // Waits for tool calls that the script did not await.
    while (!outcome || waiting.size > 0) {
        if (waiting.size === 0) {
            outcome = { error: "The script waits for something that never comes." };
            break;
        }
        const line = next();
        if (line === undefined || line === null || line === "") return;
        const { call: id, result, error } = parse(line);
        const asked = waiting.get(id);
        waiting.delete(id);
        if (asked && error === undefined) asked.resolve(result);
        else if (asked) {
            if (outcome) written.push(`tools.${asked.tool} failed: ${error}`);
            asked.reject(new ToolError(asked.tool, error));
        }
        settle();
    }
    finish(outcome);
})(globalThis);
