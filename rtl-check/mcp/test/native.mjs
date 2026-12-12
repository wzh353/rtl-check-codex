import { spawn } from "node:child_process";
import { createHash } from "node:crypto";
import { once } from "node:events";
import { accessSync, constants, statSync } from "node:fs";
import { mkdir, mkdtemp, open, readFile, writeFile } from "node:fs/promises";
import { tmpdir } from "node:os";
import { delimiter, join, resolve } from "node:path";
import { fileURLToPath } from "node:url";
import { parseArgs } from "node:util";
import { groupEnv, groupOrder, inventoryEnv, mergeNativeGroups } from "./native-plan.mjs";

const tools = {
  yosys: { env: "RTL_TEST_YOSYS", commands: ["yosys", "yowasp-yosys"] },
  "quartus-map": { env: "RTL_TEST_QUARTUS", commands: ["quartus_map"] },
  "pds-shell": { env: "RTL_TEST_PANGO", commands: ["pds_shell"] },
  "gowin-shell": { env: "RTL_TEST_GOWIN", commands: ["gw_sh"] },
  "modelsim-bin": { env: "RTL_TEST_MODELSIM_BIN", commands: ["vsim", "vlog", "vlib"], directory: true }
};
const countsToRead = ["tests", "pass", "fail", "cancelled", "skipped", "todo"];
const suffix = process.platform === "win32" ? ".exe" : "";
const searchPath = (process.env.PATH ?? "").split(delimiter)
  .map(entry => entry.replace(/^"(.*)"$/, "$1")).filter(Boolean);

function isExecutable(file) {
  try {
    if (!statSync(file, { throwIfNoEntry: false })?.isFile()) return false;
    accessSync(file, constants.X_OK);
    return true;
  } catch {
    return false;
  }
}

function findExecutable(commands) {
  for (const command of commands) {
    for (const folder of searchPath) {
      const file = resolve(folder, command + suffix);
      if (isExecutable(file)) return file;
    }
  }
  return null;
}

function hasSimulatorTools(directory) {
  return tools["modelsim-bin"].commands.every(binary => isExecutable(join(directory, binary + suffix)));
}

function countResults(output) {
  const counts = {};
  for (const name of countsToRead) {
    const matches = [...output.matchAll(new RegExp("^# " + name + " ([0-9]+)\\r?$", "gm"))];
    if (matches.length !== 1) return null;
    counts[name] = Number(matches[0][1]);
  }
  const accounted = counts.pass + counts.fail + counts.cancelled + counts.skipped + counts.todo;
  return counts.tests > 0 && counts.tests === accounted ? counts : null;
}

async function runTests(command, logPath, environment) {
  const log = await open(logPath, "wx");
  try {
    const child = spawn(command[0], command.slice(1), {
      stdio: ["ignore", log.fd, log.fd],
      env: environment,
      windowsHide: true
    });
    const [exitCode, signal] = await once(child, "close");
    return { exitCode, signal };
  } finally {
    await log.close();
  }
}

async function collectResult(command, logPath, environment) {
  const started = performance.now();
  const result = await runTests(command, logPath, environment);
  const raw = await readFile(logPath);
  const output = raw.toString("utf8");
  return {
    ...result,
    counts: countResults(output),
    skippedCases: [...output.matchAll(/^[ \t]*ok [\d.]+ - (.*?) # SKIP(?: ([^\r\n]*))?\r?$/gm)]
      .map(([, name, reason]) => ({ name, reason: reason ?? null })),
    logPath,
    logSha256: createHash("sha256").update(raw).digest("hex"),
    elapsedMs: Math.round(performance.now() - started)
  };
}

async function runGroup(group, baseCommand, directory, environment) {
  const logPath = join(directory, group + ".tap");
  const eventsPath = join(directory, group + ".jsonl");
  const inventoryPath = join(directory, group + "-inventory.json");
  const command = [
    ...baseCommand.slice(0, -1),
    "--test-reporter=" + new URL("native-events.mjs", import.meta.url).href,
    "--test-reporter-destination=stdout", "--test-reporter-destination=" + eventsPath,
    baseCommand.at(-1)
  ];
  const run = { group, command, logPath, eventsPath, inventoryPath };
  try {
    const env = { ...environment, [groupEnv]: group, [inventoryEnv]: inventoryPath };
    Object.assign(run, await collectResult(command, logPath, env));
    const [events, inventory] = await Promise.all([readFile(eventsPath, "utf8"), readFile(inventoryPath, "utf8")]);
    run.cases = events.trim().split(/\r?\n/).filter(Boolean).map(line => JSON.parse(line));
    run.inventory = JSON.parse(inventory);
    run.eventsSha256 = createHash("sha256").update(events).digest("hex");
    run.inventorySha256 = createHash("sha256").update(inventory).digest("hex");
  } catch (error) {
    run.error = error.message;
  }
  return run;
}

async function runParallel(baseCommand, outDir, environment, jobs) {
  const started = performance.now();
  const directory = join(outDir, "groups");
  await mkdir(directory);
  const runs = new Array(groupOrder.length);
  let nextGroup = 0;
  await Promise.all(Array.from({ length: jobs }, async () => {
    while (nextGroup < groupOrder.length) {
      const index = nextGroup++;
      runs[index] = await runGroup(groupOrder[index], baseCommand, directory, environment);
    }
  }));
  const groups = runs.map(({ cases, inventory, ...group }) => group);
  let evidence;
  let coverageError = null;
  try {
    evidence = mergeNativeGroups(runs);
  } catch (error) {
    coverageError = error.message;
  }
  const elapsedMs = Math.round(performance.now() - started);
  const index = {
    schemaVersion: 1, jobs, elapsedMs, groups, coverageError,
    inventory: evidence?.inventory ?? null, cases: evidence?.cases ?? null, counts: evidence?.counts ?? null
  };
  const indexText = JSON.stringify(index, null, 2) + "\n";
  const indexPath = join(outDir, "native-groups.json");
  await writeFile(indexPath, indexText, { flag: "wx" });
  return {
    exitCode: runs.some(run => run.exitCode !== 0) ? 1 : 0,
    signal: null, elapsedMs, jobs, groups, coverageError, counts: index.counts,
    skippedCases: runs.flatMap(run => (run.skippedCases ?? []).map(test => ({ ...test, group: run.group }))),
    logFormat: "group-index", logPath: indexPath,
    logSha256: createHash("sha256").update(indexText).digest("hex")
  };
}

const { values } = parseArgs({
  options: {
    "out-dir": { type: "string" },
    "require-all": { type: "boolean" },
    jobs: { type: "string" },
    ...Object.fromEntries(Object.keys(tools).map(name => [name, { type: "string" }]))
  }
});
const requireAll = values["require-all"] ?? false;
const requestedJobs = values.jobs === undefined ? 1 : Number(values.jobs);
const validJobs = Number.isSafeInteger(requestedJobs) && requestedJobs > 0 && /^\d+$/.test(values.jobs ?? "1");
const jobs = validJobs ? Math.min(requestedJobs, groupOrder.length) : null;
const outRoot = resolve(values["out-dir"] ?? tmpdir());
await mkdir(outRoot, { recursive: true });
const outDir = await mkdtemp(join(outRoot, "rtl-mcp-native-"));
const reportPath = join(outDir, "summary.json");
const logPath = join(outDir, "native.tap");
const suitePath = fileURLToPath(new URL("server.test.mjs", import.meta.url));
const command = [process.execPath, "--test", "--test-reporter=tap", suitePath];
const environment = { ...process.env };
delete environment[groupEnv];
delete environment[inventoryEnv];
const executables = Object.fromEntries(
  ["pwsh", "iverilog", "vvp"].map(name => [name, findExecutable([name])])
);
const missingCore = Object.keys(executables).filter(name => !executables[name]);
const invalidOverrides = {};
for (const [name, tool] of Object.entries(tools)) {
  const override = values[name] ?? (process.env[tool.env] || undefined);
  let selection;
  if (override !== undefined) selection = resolve(override);
  else if (tool.directory) selection = searchPath.map(folder => resolve(folder)).find(hasSimulatorTools);
  else selection = findExecutable(tool.commands);
  const usable = selection && (tool.directory ? hasSimulatorTools(selection) : isExecutable(selection));
  executables[name] = usable ? selection : null;
  if (usable) environment[tool.env] = selection;
  else {
    delete environment[tool.env];
    if (override !== undefined) invalidOverrides[name] = selection;
  }
}
const missingNative = Object.keys(tools).filter(name => !executables[name]);
const report = {
  status: "setup_error",
  reportPath,
  requireAll,
  nodeVersion: process.version,
  command: jobs > 1 ? null : command,
  jobs,
  suiteSha256: createHash("sha256").update(await readFile(suitePath)).digest("hex"),
  executables,
  missingCore,
  missingNative,
  invalidOverrides,
  test: null
};
if (!validJobs) report.error = "--jobs must be a positive integer.";
let statusCode = 2;
if (validJobs && !missingCore.length && !Object.keys(invalidOverrides).length && (!requireAll || !missingNative.length)) {
  try {
    const result = jobs > 1
      ? await runParallel(command, outDir, environment, jobs)
      : await collectResult(command, logPath, environment);
    report.test = result;
    const { counts } = result;
    if (!counts) report.status = "unverified";
    else if (result.exitCode !== 0 || counts.fail || counts.cancelled) {
      report.status = "failed";
      statusCode = 1;
    } else if (counts.skipped || counts.todo) {
      report.status = requireAll ? "incomplete" : "partial";
      statusCode = requireAll ? 1 : 0;
    } else {
      report.status = "passed";
      statusCode = 0;
    }
  } catch (error) {
    report.status = "unverified";
    report.error = error.message;
  }
}
const json = JSON.stringify(report, null, 2);
await writeFile(reportPath, json + "\n", { flag: "wx" });
console.log(json);
process.exitCode = statusCode;
