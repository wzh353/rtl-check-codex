import assert from "node:assert/strict";
import { spawnSync } from "node:child_process";
import { createHash } from "node:crypto";
import { existsSync } from "node:fs";
import { cp, mkdir, mkdtemp, readFile, readdir, realpath, rm, stat, symlink, writeFile } from "node:fs/promises";
import { tmpdir } from "node:os";
import { basename, delimiter, dirname, join } from "node:path";
import { fileURLToPath } from "node:url";
import { test } from "node:test";
import { setTimeout as pause } from "node:timers/promises";
import { Client } from "@modelcontextprotocol/sdk/client/index.js";
import { StdioClientTransport } from "@modelcontextprotocol/sdk/client/stdio.js";
import { LATEST_PROTOCOL_VERSION } from "@modelcontextprotocol/sdk/types.js";
import { groupEnv, groupOrder, inventoryEnv, sharedSuite } from "./native-plan.mjs";

const server = fileURLToPath(new URL("../server.mjs", import.meta.url));
const fixture = fileURLToPath(new URL("../../examples/counter", import.meta.url));
const selectedGroup = process.env[groupEnv];
const inventoryPath = process.env[inventoryEnv];
const inventory = [];
if (selectedGroup && !groupOrder.includes(selectedGroup)) throw new Error("Unknown native test group " + selectedGroup);

function runRegisteredCase(group, path, run) {
  if (!groupOrder.includes(group)) throw new Error("Unknown native test group " + group);
  if (inventoryPath) inventory.push({ group, path });
  if (!selectedGroup || selectedGroup === group) return run();
}

function testCore(name, body) {
  return runRegisteredCase("core", [name], () => test(name, body));
}

testCore("reports native Icarus time precision over stdio", async (t) => {
  const temp = await realpath(tmpdir());
  const workspace = await mkdtemp(join(temp, "rtl-mcp-timebase-"));
  const client = new Client({ name: "rtl-mcp-timebase", version: "1.0.0" });
  t.after(async () => {
    await client.close();
    const resolved = await realpath(workspace);
    assert.equal(dirname(resolved), temp);
    assert.match(basename(resolved), /^rtl-mcp-timebase-[a-zA-Z0-9]+$/);
    await rm(resolved, { recursive: true, maxRetries: 10, retryDelay: 150 });
  });
  const cases = [
    { name: "coarse", coarseFiles: ["counter.sv", "counter_tb.sv"], tick: 3600, scale: "10ps" },
    { name: "mixed", coarseFiles: ["counter_tb.sv"], tick: 36000, scale: "1ps", unit: "ps" },
  ];
  for (const entry of cases) {
    const project = join(workspace, entry.name);
    await cp(fixture, project, { recursive: true });
    for (const filename of entry.coarseFiles) {
      const path = join(project, filename);
      const text = await readFile(path, "utf8");
      const coarse = text.replace("`timescale 1ns/1ps", "`timescale 1ns/10ps");
      assert.notEqual(coarse, text);
      await writeFile(path, coarse);
    }
  }
  const huge = join(workspace, "large");
  await cp(fixture, huge, { recursive: true });
  await writeFile(join(huge, "counter_tb.sv"), [
    "`timescale 1ps/1ps", "module counter_tb;",
    "  initial #(64'd9007199254740993) $fatal(1, \"large exact tick\");", "endmodule",
  ].join("\n"));
  await client.connect(new StdioClientTransport({
    // Use the SDK's default environment. In particular it omits OS and PATHEXT on Windows.
    command: process.execPath, args: [server, "--workspace", workspace], stderr: "pipe",
    env: process.env.RTL_CHECK_TOOL_HOME ? { RTL_CHECK_TOOL_HOME: process.env.RTL_CHECK_TOOL_HOME } : {},
  }));
  for (const entry of cases) {
    const reply = await client.callTool({ name: "check", arguments: { configPath: `${entry.name}/rtlcheck.json` } });
    const data = reply.structuredContent;
    assert.equal(Boolean(reply.isError), false);
    assert.equal(data.status, "failed");
    const error = data.initial.firstError;
    assert.equal(error.simulationTime, entry.tick);
    assert.equal(error.simulationTimescale, entry.scale);
    assert.equal(error.simulationTimeUnit, entry.unit);
    assert.equal(error.inputFile, "counter_tb.sv");
    const native = JSON.parse(await readFile(data.reportPath, "utf8"));
    assert.equal(native.initial.firstError.simulationTime, error.simulationTime);
    assert.equal(native.initial.firstError.simulationTimescale, error.simulationTimescale);
  }
  const hugeReply = await client.callTool({ name: "check", arguments: { configPath: "large/rtlcheck.json" } });
  const hugeResult = hugeReply.structuredContent;
  assert.equal(hugeResult.status, "failed");
  assert.equal(hugeResult.initial.firstError.simulationTimescale, "1ps");
  assert.equal("simulationTime" in hugeResult.initial.firstError, false);
  assert.match(await readFile(hugeResult.reportPath, "utf8"), /"simulationTime":\s*9007199254740993\b/);
});

testCore("returns repair round replay evidence over stdio", async (t) => {
  const temp = await realpath(tmpdir());
  const workspace = await mkdtemp(join(temp, "rtl-mcp-evidence-"));
  const client = new Client({ name: "rtl-mcp-evidence", version: "1.0.0" });
  t.after(async () => {
    await client.close();
    const resolved = await realpath(workspace);
    assert.equal(dirname(resolved), temp);
    assert.match(basename(resolved), /^rtl-mcp-evidence-[a-zA-Z0-9]+$/);
    await rm(resolved, { recursive: true, maxRetries: 10, retryDelay: 150 });
  });
  const isolatedMcp = join(workspace, "mcp");
  const isolatedServer = join(isolatedMcp, "server.mjs");
  await mkdir(isolatedMcp);
  await cp(server, isolatedServer);
  await cp(join(dirname(server), "powershell.mjs"), join(isolatedMcp, "powershell.mjs"));
  await symlink(await realpath(join(dirname(server), "node_modules")), join(isolatedMcp, "node_modules"),
    process.platform === "win32" ? "junction" : "dir");
  // The fixture supplies the native report at the CLI boundary. Vendor simulation is covered separately.
  await writeFile(join(workspace, "rtl-check.ps1"), [
    "param([string]$Mode, [string]$Config, [string]$OutDir, [switch]$Json)",
    "$ErrorActionPreference = 'Stop'",
    "$report = Get-Content -LiteralPath $Config -Raw | ConvertFrom-Json -AsHashtable",
    "$report.mode = $Mode",
    "$report.configPath = $Config",
    "$report.runDirectory = $OutDir",
    "$null = [IO.Directory]::CreateDirectory($OutDir)",
    "$result = ConvertTo-Json -InputObject $report -Depth 20",
    "[IO.File]::WriteAllText((Join-Path $OutDir 'summary.json'), $result)",
    "$result",
    "if ($report.status -eq 'error') { exit 2 }",
  ].join("\n"));
  const testInputSha256 = "b".repeat(64);
  const rtlSha256 = "c".repeat(64);
  const assertion = {
    inputFile: "edges_timed_tb.sv", scope: "edges_timed_tb", line: 46,
    simulationTime: 136, simulationTimeUnit: "ns", message: "Falling half frame=2 expected=10 actual=11",
  };
  const original = { case: "valid-gating", instance: "edges_timed_tb.dut", rtlSha256, assertion };
  const regression = {
    case: "phase-probe", corner: null, selection: "maximum", instance: "edges_phase_tb.dut",
    reason: "netlist_simulation_failed", testInputSha256,
  };
  const report = {
    schemaVersion: 1, status: "repaired", applied: false, validation: { status: "passed", secret: "private acceptance details" },
    attempts: [
      { number: 1, baseRound: 0, status: "regressed", codexInvoked: true, regressedReplay: regression },
      { number: 2, baseRound: 0, status: "failed", codexInvoked: true },
      { number: 3, baseRound: 2, status: "passed", codexInvoked: true, initialNetlistFailure: {
        ...original, waveform: { failureTick: 136000000, values: { "edges_timed_tb.tx": "11" } },
      } },
    ],
  };
  const configPath = "native-report.json";
  await writeFile(join(workspace, configPath), JSON.stringify(report));
  await client.connect(new StdioClientTransport({
    command: process.execPath, args: [isolatedServer, "--workspace", workspace], env: process.env, stderr: "pipe",
  }));
  const { tools } = await client.listTools();
  const { properties, required } = tools.find((tool) => tool.name === "repair").outputSchema.properties.attempts.items;
  const result = await client.callTool({ name: "repair", arguments: { configPath } });
  assert.equal(Boolean(result.isError), false);
  const data = result.structuredContent;
  assert.deepEqual(JSON.parse(result.content[0].text), data);
  assert.equal(data.validationStatus, "passed");
  assert.equal(data.modelCalls, 3);
  assert.equal(data.applied, false);
  assert.deepEqual(data.attempts.map((attempt) => attempt.baseRound), [0, 0, 2]);
  assert.deepEqual(data.attempts[0].regressedReplay, regression);
  assert.deepEqual(data.attempts[2].initialNetlistFailure, original);
  assert.equal("initialNetlistFailure" in data.attempts[0], false);
  assert.equal("regressedReplay" in data.attempts[1], false);
  for (const field of ["baseRound", "regressedReplay", "initialNetlistFailure", "codexInfo"]) {
    assert.ok(properties[field]);
    assert.ok(!required.includes(field));
  }
  assert.doesNotMatch(JSON.stringify(data), /failureTick|private acceptance details/);
  const saved = JSON.parse(await readFile(data.reportPath, "utf8"));
  assert.equal(saved.attempts[2].initialNetlistFailure.waveform.values["edges_timed_tb.tx"], "11");

  const codexInfo = {
    requestedModel: "test-model", reportedModel: "test-model", cliVersion: "0.1.0", failureReason: "model_unsupported",
  };
  const echoed = "Codex failed. Private RTL prompt and testbench contents";
  for (const info of [codexInfo, undefined]) {
    const failed = {
      schemaVersion: 1, status: "error", error: echoed,
      attempts: [{ number: 1, status: "codex_error", codexInvoked: true, codexInfo: info, error: echoed }],
    };
    await writeFile(join(workspace, configPath), JSON.stringify(failed));
    const reply = await client.callTool({ name: "repair", arguments: { configPath } });
    assert.equal(reply.isError, true);
    const summary = reply.structuredContent;
    assert.deepEqual(JSON.parse(reply.content[0].text), summary);
    assert.equal(summary.status, "error");
    assert.equal(summary.modelCalls, 1);
    assert.deepEqual(summary.attempts[0].codexInfo, info);
    assert.equal(summary.attempts[0].error, summary.error);
    assert.match(summary.error, info ? /rejected the model/ : /repair call failed/);
    assert.doesNotMatch(JSON.stringify(summary), /Private RTL/);
  }
});

async function waitFor(read, label) {
  const deadline = Date.now() + 10000;
  while (Date.now() < deadline) {
    const result = await read().catch((error) => {
      if (error.code === "ENOENT") return null;
      throw error;
    });
    if (result) return result;
    await pause(50);
  }
  throw new Error("Timed out waiting for " + label);
}

test(sharedSuite, async (t) => {
  const testCase = (group, name, body) => runRegisteredCase(group, [sharedSuite, name], () => t.test(name, body));
  if (inventoryPath) {
    t.after(() => writeFile(inventoryPath, JSON.stringify(inventory) + "\n", { flag: "wx" }));
  }
  const temp = await realpath(tmpdir());
  const workspace = await mkdtemp(join(temp, "rtl-mcp-test-"));
  const client = new Client({ name: "rtl-mcp-test", version: "1.0.0" });
  const transport = new StdioClientTransport({
    command: process.execPath,
    args: [server, "--workspace", workspace],
    env: process.env,
    stderr: "pipe",
  });
  t.after(async () => {
    await client.close();
    const resolved = await realpath(workspace);
    assert.equal(dirname(resolved), temp);
    assert.match(basename(resolved), /^rtl-mcp-test-[a-zA-Z0-9]+$/);
    await rm(resolved, { recursive: true, maxRetries: 10, retryDelay: 150 });
  });

  const broken = "故障 project";
  const healthy = "healthy project";
  const holdout = "holdout project";
  const configuration = (project) => project + "/rtlcheck.json";
  for (const name of [broken, healthy, holdout]) {
    await cp(fixture, join(workspace, name), { recursive: true });
  }
  const original = await readFile(join(workspace, broken, "counter.sv"), "utf8");
  const correct = original.replace("count + 8'd2", "count + 8'd1");
  assert.notEqual(original, correct);
  await writeFile(join(workspace, healthy, "counter.sv"), correct);
  await writeFile(
    join(workspace, holdout, "counter.sv"),
    correct.replace("posedge clk)", "posedge clk or negedge rst_n)"),
  );
  // A vendor check can outlast the SDK's default wait while running several native stages.
  const call = (name, args) => client.callTool({ name, arguments: args }, undefined, { timeout: 180000 });
  await client.connect(transport);

  await testCase("core", "discovers both tools with structured result schemas", async () => {
    const { tools } = await client.listTools();
    assert.deepEqual(tools.map((tool) => tool.name).sort(), ["check", "repair"]);
    for (const tool of tools) {
      assert.ok(tool.inputSchema.required.includes("configPath"));
      assert.equal(tool.outputSchema.type, "object");
      assert.ok(tool.outputSchema.properties.reportPath);
    }
    assert.equal(tools.find((tool) => tool.name === "repair").inputSchema.properties.apply.default, false);
    assert.equal(tools.find((tool) => tool.name === "repair").inputSchema.properties.fast.type, "boolean");
  });

  await testCase("core", "checks passing and broken projects in isolated runs", async () => {
    const [pass, fail] = await Promise.all([
      call("check", { configPath: configuration(healthy), outDir: "report dir/check" }),
      call("check", { configPath: configuration(broken) }),
    ]);
    assert.equal(Boolean(pass.isError), false);
    assert.equal(Boolean(fail.isError), false);
    assert.equal(pass.structuredContent.status, "passed");
    assert.equal(pass.structuredContent.validationStatus, "passed");
    assert.equal(pass.structuredContent.exitCode, 0);
    assert.equal(fail.structuredContent.status, "failed");
    assert.equal(fail.structuredContent.exitCode, 1);
    assert.equal(fail.structuredContent.initial.stage, "simulate");
    assert.equal(fail.structuredContent.initial.firstError.inputFile, "counter_tb.sv");
    assert.match(fail.structuredContent.initial.firstError.message, /expected=1 actual=2/);
    assert.equal(fail.structuredContent.configPath, await realpath(join(workspace, configuration(broken))));
    for (const result of [pass, fail]) {
      const data = result.structuredContent;
      assert.deepEqual(JSON.parse(result.content[0].text), data);
      assert.ok((await stat(data.reportPath)).isFile());
      const report = JSON.parse(await readFile(data.reportPath, "utf8"));
      assert.equal(report.status, data.status);
      assert.equal(report.configPath, data.configPath);
      assert.equal(data.modelCalls, 0);
    }
    assert.notEqual(pass.structuredContent.runDirectory, fail.structuredContent.runDirectory);
    assert.equal(await readFile(join(workspace, broken, "counter.sv"), "utf8"), original);
  });

  await testCase("core", "returns the Icarus compiler hint with its original source location", async () => {
    const folder = "missing module";
    await cp(fixture, join(workspace, folder), { recursive: true });
    await writeFile(join(workspace, folder, "counter.sv"), correct.replace("endmodule", "absent_cell child();\nendmodule"));
    const data = (await call("check", { configPath: configuration(folder) })).structuredContent;
    assert.equal(data.initial.stage, "compile");
    assert.equal(data.initial.firstError.inputFile, "counter.sv");
    assert.match(data.initial.firstError.message, /Unknown module type: absent_cell/i);
    assert.equal(data.initial.firstError.compilerHint.category, "unknown_module");
    assert.ok(data.initial.diagnostic.includes(data.initial.firstError.compilerHint.inspection));
  });

  await testCase("gowin", "reports the routed public DUT and distinguishes a failing assertion from an unbound instance", async (t) => {
    const command = process.platform === "win32" ? "gw_sh.exe" : "gw_sh";
    const shell = process.env.RTL_TEST_GOWIN ?? (process.env.PATH ?? "").split(delimiter)
      .filter(Boolean).map(folder => join(folder, command)).find(existsSync);
    if (!shell) return t.skip("Gowin EDA is required for routed netlist simulation");
    const folder = "gowin netlist";
    const dir = join(workspace, folder);
    const examples = new URL("../../examples/evaluation/", import.meta.url);
    await cp(fileURLToPath(new URL("gowin-ddr/", examples)), dir, { recursive: true });
    const config = join(dir, "rtlcheck.json");
    const settings = JSON.parse(await readFile(config, "utf8"));
    settings.synthesis.executable = shell;
    await writeFile(config, JSON.stringify(settings));
    const args = { configPath: configuration(folder), timeoutSeconds: 90 };
    const notifications = [];
    const checked = await client.callTool({ name: "check", arguments: args }, undefined, {
      onprogress: ({ message }) => notifications.push(message),
    });
    const healthy = checked.structuredContent;
    assert.equal(healthy.status, "passed");
    assert.equal(healthy.validationStatus, "passed");
    const netlist = healthy.initial.netlist;
    assert.deepEqual([netlist.engine, netlist.simulator, netlist.sourceStage, netlist.timingAnnotation,
      netlist.libraryFamily, netlist.case], ["gowin", "icarus", "post_route", "none", "gw1n", "edge-order"]);
    const original = JSON.parse(await readFile(healthy.reportPath, "utf8")).initial.netlist;
    assert.deepEqual(netlist.binding, original.binding);
    assert.equal(netlist.binding.instance, "edges_tb.dut");
    assert.equal(netlist.binding.source, netlist.netlistPath);
    const digest = createHash("sha256").update(await readFile(original.exportedPath)).digest("hex").toUpperCase();
    assert.equal(netlist.netlistSha256, digest);
    assert.ok(notifications.some(message => /netlist/i.test(message)));
    assert.doesNotMatch(notifications.join("\n"), /quartus/i);
    const { cases } = JSON.parse(await readFile(new URL("gowin-ddr.json", examples), "utf8"));
    const mutation = cases.find(entry => entry.id === "swapped-pad-edges").mutations[0];
    const rtl = join(dir, mutation.path);
    const correct = await readFile(rtl, "utf8");
    await writeFile(rtl, correct.replace(mutation.before, mutation.after));
    const fault = (await call("check", args)).structuredContent;
    assert.equal(fault.status, "failed");
    assert.equal(fault.initial.netlist.reason, "netlist_simulation_failed");
    assert.equal(fault.initial.netlist.binding.instance, "edges_tb.dut");
    assert.equal(fault.initial.firstError.inputFile, "edges_tb.sv");
    assert.match(fault.initial.firstError.message, /expected=01 actual=10/);
    await writeFile(rtl, correct);
    settings.synthesis.netlistSimulation.instance = "edges_tb.absent";
    await writeFile(config, JSON.stringify(settings));
    const unbound = (await call("check", args)).structuredContent;
    assert.equal(unbound.status, "error");
    assert.equal(unbound.initial.netlist.reason, "instance_not_elaborated");
    assert.equal(unbound.initial.netlist.binding, null);
    assert.equal(unbound.validationStatus, null);
  });

  await testCase("gowin", "reports the three Gowin delay selections and the original maximum-delay assertion", async (t) => {
    const command = process.platform === "win32" ? "gw_sh.exe" : "gw_sh";
    const shell = process.env.RTL_TEST_GOWIN ?? (process.env.PATH ?? "").split(delimiter)
      .filter(Boolean).map(folder => join(folder, command)).find(existsSync);
    const binDirectory = process.env.RTL_TEST_MODELSIM_BIN;
    if (!shell || (!binDirectory && spawnSync("vsim", ["-version"], { windowsHide: true }).status !== 0)) {
      return t.skip("Gowin EDA and ModelSim are required for the routed SDF selections");
    }
    const folder = "Gowin timed netlist";
    await cp(fileURLToPath(new URL("../../examples/evaluation/gowin-ddr/", import.meta.url)),
      join(workspace, folder), { recursive: true });
    const configPath = folder + "/sdf.json";
    const config = join(workspace, configPath);
    const settings = JSON.parse(await readFile(config, "utf8"));
    settings.synthesis.executable = shell;
    if (binDirectory) settings.simulator.binDirectory = binDirectory;
    settings.parameters.SAMPLE_NS = 10;
    settings.synthesis.netlistSimulation.parallelism = 3;
    settings.synthesis.netlistSimulation.sdfSelections = ["typical", "maximum", "minimum"];
    await writeFile(config, JSON.stringify(settings));
    const result = await call("check", { configPath, timeoutSeconds: 85 });
    assert.equal(Boolean(result.isError), false);
    const data = result.structuredContent;
    assert.equal(data.status, "failed");
    assert.equal(data.stage, "netlist");
    assert.equal(data.validationStatus, null);
    const netlist = data.initial.netlist;
    assert.equal(netlist.requestedSelection, "maximum");
    assert.equal(netlist.sdf.actualSelection, "maximum");
    assert.equal(netlist.sdf.part, settings.synthesis.device);
    assert.deepEqual(netlist.selectionRuns.map(run => [run.requestedSelection, run.actualSelection, run.status]), [
      ["typical", "typical", "passed"], ["maximum", "maximum", "failed"], ["minimum", "minimum", "passed"],
    ]);
    const execution = netlist.sdfExecution;
    assert.deepEqual([execution.parallelism, execution.effectiveParallelism], [3, 3]);
    assert.deepEqual(execution.runs.map(run => run.name), ["typical", "maximum", "minimum"]);
    assert.ok(Math.max(...execution.runs.map(run => run.startMs)) < Math.min(...execution.runs.map(run => run.endMs)));
    assert.equal(new Set(netlist.selectionRuns.map(run => run.sdfSha256)).size, 1);
    assert.deepEqual(netlist.selectionRuns[1].firstError, {
      inputFile: "edges_timed_tb.sv", line: 36,
      message: "Rising half frame=2 expected=01 actual=00", simulationTime: 110, simulationTimeUnit: "ns",
    });
    for (const run of netlist.selectionRuns) {
      assert.equal(run.sdfCoverage.status, "passed");
      assert.equal(run.sdfRuntime.status, "passed");
      assert.ok(run.simulationParameters.elaborationArguments.includes("-g/edges_timed_tb/SAMPLE_NS=10"));
      assert.equal(run.nativeSignals.captured.length, 6);
      assert.ok(run.nativeSignals.captured.includes("edges_timed_tb.dut.pads[0].driver.D0"));
      assert.ok(run.nativeSignals.captured.includes("edges_timed_tb.dut.pads[1].driver.CLK"));
      assert.deepEqual(run.nativeSignals.missing, []);
      assert.ok((await stat(run.gtkwPath)).isFile());
      assert.ok((await stat(run.vcdPath)).isFile());
      const bytes = await readFile(run.sdfPath);
      assert.equal(run.sdfSha256, createHash("sha256").update(bytes).digest("hex").toUpperCase());
      assert.ok((await readFile(run.sdfLog, "utf8")).includes("Reading " + run.requestedSelection + " timing"));
    }
  });

  await testCase("gowin", "preserves separate DUT bindings, inputs and timing results for two routed public cases", async (t) => {
    const command = process.platform === "win32" ? "gw_sh.exe" : "gw_sh";
    const shell = process.env.RTL_TEST_GOWIN ?? (process.env.PATH ?? "").split(delimiter)
      .filter(Boolean).map(folder => join(folder, command)).find(existsSync);
    const binDirectory = process.env.RTL_TEST_MODELSIM_BIN;
    if (!shell || (!binDirectory && spawnSync("vsim", ["-version"], { windowsHide: true }).status !== 0)) {
      return t.skip("Gowin EDA and ModelSim are required for named SDF cases");
    }
    const folder = "Gowin separate public cases";
    const target = join(workspace, folder);
    await cp(fileURLToPath(new URL("../../examples/evaluation/gowin-ddr/", import.meta.url)), target, { recursive: true });
    const configPath = folder + "/sdf-phase.json";
    const config = join(workspace, configPath);
    const settings = JSON.parse(await readFile(config, "utf8"));
    settings.synthesis.executable = shell;
    const [control] = settings.regressions;
    if (binDirectory) {
      settings.simulator.binDirectory = binDirectory;
      control.simulator.binDirectory = binDirectory;
    }
    control.id = "at-limit";
    const alternate = structuredClone(control);
    alternate.id = "one-ps-short";
    alternate.top = "edges_hold_tb";
    alternate.testbenches = ["hold_tb.sv"];
    alternate.plusArgs = ["+PHASE_PS=-1744"];
    alternate.waveform.signals = control.waveform.signals.map(signal => signal.replace(control.top, alternate.top));
    const originalBench = await readFile(join(target, control.testbenches[0]), "utf8");
    await writeFile(join(target, alternate.testbenches[0]), originalBench.replaceAll(control.top, alternate.top));
    settings.regressions.push(alternate);
    const replay = settings.synthesis.netlistSimulation;
    const controlInstance = replay.instance;
    delete replay.regression;
    delete replay.instance;
    replay.parallelism = 2;
    replay.sdfCases = { [control.id]: controlInstance, [alternate.id]: `${alternate.top}.dut` };
    await writeFile(config, JSON.stringify(settings));

    const response = await call("check", { configPath, timeoutSeconds: 90 });
    assert.equal(Boolean(response.isError), false);
    const result = response.structuredContent;
    const netlist = result.initial.netlist;
    assert.equal(result.stage, "netlist");
    assert.equal(result.validationStatus, null);
    assert.equal(netlist.case, "one-ps-short");
    assert.deepEqual(netlist.selectionRuns.map(run => [run.case, run.status]), [["at-limit", "passed"], ["one-ps-short", "failed"]]);
    const [passing, failing] = netlist.selectionRuns;
    assert.equal(passing.binding.instance, "edges_phase_tb.dut");
    assert.equal(failing.binding.instance, "edges_hold_tb.dut");
    assert.deepEqual(passing.simulationParameters.plusArgs, ["+PHASE_PS=-1803"]);
    assert.deepEqual(failing.simulationParameters.plusArgs, ["+PHASE_PS=-1744"]);
    assert.equal(passing.sdfSha256, failing.sdfSha256);
    assert.match(passing.testInputSha256, /^[A-F0-9]{64}$/);
    assert.notEqual(passing.testInputSha256, failing.testInputSha256);
    assert.notEqual(passing.gtkwPath, failing.gtkwPath);
    assert.equal(failing.holdEdges.status, "matched");
    assert.equal(failing.holdEdges.clock.signal, "edges_hold_tb.dut.pads[0].driver.CLK");
    assert.equal(failing.holdEdges.intervalFs, 14000);
    assert.equal(failing.holdEdges.limitFs, 15000);
  });

  await testCase("gowin", "returns the scoped Gowin I/O violation and its diagnostic replay", async (t) => {
    const command = process.platform === "win32" ? "gw_sh.exe" : "gw_sh";
    const shell = process.env.RTL_TEST_GOWIN ?? (process.env.PATH ?? "").split(delimiter)
      .filter(Boolean).map(folder => join(folder, command)).find(existsSync);
    const binDirectory = process.env.RTL_TEST_MODELSIM_BIN;
    if (!shell || (!binDirectory && spawnSync("vsim", ["-version"], { windowsHide: true }).status !== 0)) {
      return t.skip("Gowin EDA and ModelSim are required for native I/O slack");
    }
    const folder = "Gowin I/O margin";
    const examples = new URL("../../examples/evaluation/", import.meta.url);
    const target = join(workspace, folder);
    await cp(fileURLToPath(new URL("gowin-io-pipe/", examples)), target, { recursive: true });
    const configPath = configuration(folder);
    const config = join(workspace, configPath);
    const settings = JSON.parse(await readFile(config, "utf8"));
    settings.synthesis.executable = shell;
    if (binDirectory) settings.simulator.binDirectory = binDirectory;
    settings.synthesis.netlistSimulation.replayOnTimingFailure = true;
    await writeFile(config, JSON.stringify(settings));
    const exercise = JSON.parse(await readFile(new URL("gowin-io-slack.json", examples), "utf8")).cases[0];
    for (const mutation of exercise.mutations) {
      const source = join(target, mutation.path);
      const original = await readFile(source, "utf8");
      assert.ok(original.includes(mutation.before));
      await writeFile(source, original.replace(mutation.before, mutation.after));
    }
    const result = await call("check", { configPath, timeoutSeconds: 85 });
    assert.equal(Boolean(result.isError), false);
    const data = result.structuredContent;
    assert.equal(data.status, "failed");
    assert.equal(data.stage, "timing");
    assert.equal(data.validationStatus, null);
    assert.ok(data.initial.timing.worstSetupSlackNs > 0);
    const gate = data.initial.timing.ioSlack;
    assert.deepEqual([gate.status, gate.reason, gate.checked, gate.violations, gate.missing],
      ["failed", "io_slack_violation", 4, 1, 0]);
    const row = gate.firstViolation;
    assert.deepEqual([row.direction, row.port, row.referenceClock, row.referenceEdge, row.slackNs, row.minimumNs,
      row.arrivalNs, row.requiredNs, row.constraintDelayNs],
      ["output", "tx[3]", "board_clk", "rising", 0.718, 1, 12.282, 13, -7]);
    const report = await readFile(gate.reportPath);
    const netlist = await readFile(gate.netlistPath);
    assert.equal(gate.reportSha256, createHash("sha256").update(report).digest("hex").toUpperCase());
    assert.equal(gate.netlistSha256, createHash("sha256").update(netlist).digest("hex").toUpperCase());
    assert.match(report.toString("utf8").split(/\r?\n/)[row.constraintLine - 1], /-7\.000\s+tOut\s+.*tx_3_obuf/);
    const native = JSON.parse(await readFile(data.reportPath, "utf8")).initial;
    const timing = native.timing;
    assert.deepEqual(row, timing.ioSlack.violations[0]);
    const replay = data.initial.netlist;
    assert.equal(replay.diagnosticOnly, true);
    assert.equal(replay.netlistSha256, gate.netlistSha256);
    assert.deepEqual(replay.selectionRuns.map(run => [run.actualSelection, run.status, run.sdfStatus]), [
      ["minimum", "passed", "applied"], ["typical", "passed", "applied"], ["maximum", "failed", "applied"],
    ]);
    assert.equal(new Set(replay.selectionRuns.map(run => run.sdfSha256)).size, 1);
    const maximum = replay.selectionRuns[2];
    assert.deepEqual(maximum.firstError, {
      inputFile: "io_pipe_tb.sv", line: 20, message: "sample=1 input=1 expected=3 actual=1",
      simulationTime: 83, simulationTimeUnit: "ns",
    });
    assert.equal(maximum.vcdPath, native.netlist.selectionRuns[2].waveform.path);
    assert.ok((await stat(maximum.gtkwPath)).isFile());
  });

  await testCase("gowin", "returns distinct Gowin skew endpoints, their models and launch-relative arrivals", async (t) => {
    const command = process.platform === "win32" ? "gw_sh.exe" : "gw_sh";
    const shell = process.env.RTL_TEST_GOWIN ?? (process.env.PATH ?? "").split(delimiter)
      .filter(Boolean).map(folder => join(folder, command)).find(existsSync);
    const binDirectory = process.env.RTL_TEST_MODELSIM_BIN;
    if (!shell || (!binDirectory && spawnSync("vsim", ["-version"], { windowsHide: true }).status !== 0)) {
      return t.skip("Gowin EDA and ModelSim are required for native output skew");
    }
    const folder = "Gowin output bus skew";
    const examples = new URL("../../examples/evaluation/", import.meta.url);
    const target = join(workspace, folder);
    await cp(fileURLToPath(new URL("gowin-io-pipe/", examples)), target, { recursive: true });
    const configPath = folder + "/skew.json";
    const config = join(workspace, configPath);
    const settings = JSON.parse(await readFile(config, "utf8"));
    settings.synthesis.executable = shell;
    if (binDirectory) settings.simulator.binDirectory = binDirectory;
    await writeFile(config, JSON.stringify(settings));
    const { cases } = JSON.parse(await readFile(new URL("gowin-output-skew.json", examples), "utf8"));
    const edit = cases[0].mutations[0];
    const source = join(target, edit.path);
    const original = await readFile(source, "utf8");
    assert.ok(original.includes(edit.before));
    await writeFile(source, original.replace(edit.before, edit.after));
    const result = await call("check", { configPath, timeoutSeconds: 85 });
    assert.equal(Boolean(result.isError), false);
    const data = result.structuredContent;
    assert.equal(data.status, "failed");
    assert.equal(data.stage, "timing");
    assert.equal(data.validationStatus, null);
    assert.equal(data.initial.timing.ioSlack.status, "passed");
    const skew = data.initial.timing.outputBusSkew;
    assert.deepEqual([skew.reason, skew.basis, skew.checked, skew.violations, skew.missing],
      ["output_bus_skew_violation", "setup_hold_envelope", 1, 1, 0]);
    const hit = skew.firstViolation;
    assert.deepEqual([hit.clock, hit.clockEdge, hit.actualNs, hit.limitNs, hit.earliest.actualNs, hit.latest.port, hit.latest.actualNs],
      ["board_clk", "rising", 6.168, 5, 5.963, "tx[3]", 12.131]);
    assert.notEqual(hit.earliest.port, hit.latest.port);
    assert.match(hit.earliest.delayModel, /^Fast/);
    assert.match(hit.latest.delayModel, /^Slow/);
    const report = await readFile(skew.reportPath);
    const netlist = await readFile(skew.netlistPath);
    assert.equal(skew.reportSha256, createHash("sha256").update(report).digest("hex").toUpperCase());
    assert.equal(skew.netlistSha256, createHash("sha256").update(netlist).digest("hex").toUpperCase());
    const lines = report.toString("utf8").split(/\r?\n/);
    assert.match(lines[hit.earliest.launchLine - 1], /active clock edge time/);
    assert.match(lines[hit.latest.arrivalLine - 1], /12\.131.*tx_3_obuf\/O/);
  });

  await testCase("gowin", "keeps fractional Gowin DSP usage distinct from two placed multiplier instances", async (t) => {
    const name = process.platform === "win32" ? "gw_sh.exe" : "gw_sh";
    const shell = process.env.RTL_TEST_GOWIN ?? (process.env.PATH ?? "").split(delimiter)
      .filter(Boolean).map(folder => join(folder, name)).find(existsSync);
    if (!shell) return t.skip("Gowin EDA is required for fitted DSP usage");
    const folder = "packed DSP count";
    const dir = join(workspace, folder);
    await mkdir(dir);
    const filename = "packed_mul.sv";
    await writeFile(join(dir, filename), [
      "module packed_mul(input wire signed [7:0] a,b,c, output wire signed [15:0] x,y);",
      "assign x = a * b;",
      "assign y = a * c;",
      "endmodule",
    ].join("\n"));
    const settings = {
      top: "packed_mul", sources: [filename],
      synthesis: { engine: "gowin", top: "packed_mul", executable: shell,
        device: "GW1NR-LV9QN88PC6/I5", deviceVariant: "GW1NR-9C",
        dspBlocks: { DSP: { min: 0.75 }, MULT9X9: { min: 2, max: 2 } } },
    };
    await writeFile(join(dir, "rtlcheck.json"), JSON.stringify(settings));
    const result = await call("check", { configPath: configuration(folder), timeoutSeconds: 85 });
    assert.equal(Boolean(result.isError), false);
    const data = result.structuredContent;
    assert.equal(data.status, "failed");
    assert.equal(data.stage, "fit");
    assert.equal(data.initial.fit.reason, "dsp_block_limit");
    const usage = data.initial.fit.dspBlocks;
    assert.deepEqual([usage.counts.DSP.used, usage.counts.DSP.available, usage.primitiveCounts.MULT9X9.used, usage.placed],
      [0.5, 10, 2, 2]);
    assert.deepEqual([usage.firstViolation.type, usage.firstViolation.used, usage.firstViolation.limit], ["DSP", 0.5, 0.75]);
    assert.equal(usage.placements[0].site, usage.placements[1].site);
    assert.notEqual(usage.placements[0].location, usage.placements[1].location);
    const artifacts = [[usage.reportPath, usage.reportSha256], [usage.placementPath, usage.placementSha256],
      [usage.netlistPath, usage.netlistSha256]];
    for (const [path, sha] of artifacts) {
      const file = await readFile(path);
      assert.equal(sha, createHash("sha256").update(file).digest("hex").toUpperCase());
    }
    const full = JSON.parse(await readFile(data.reportPath, "utf8"));
    assert.deepEqual(usage.firstViolation, full.initial.fit.dspBlocks.violations[0]);
  });

  await testCase("quartus", "checks quoted I/O assignments even when a mismatched board can fit", async t => {
    const name = process.platform === "win32" ? "quartus_map.exe" : "quartus_map";
    const map = process.env.RTL_TEST_QUARTUS ?? (process.env.PATH ?? "").split(delimiter)
      .filter(Boolean).map(folder => join(folder, name)).find(existsSync);
    if (!map) return t.skip("Quartus is required for board checks");
    const folder = "board literal";
    const dir = join(workspace, folder);
    await cp(fileURLToPath(new URL("../../examples/evaluation/counter", import.meta.url)), dir, { recursive: true });
    const cfg = JSON.parse(await readFile(join(dir, "board.json"), "utf8"));
    cfg.synthesis.executable = map;
    await writeFile(join(dir, "rtlcheck.json"), JSON.stringify(cfg));
    const boardPath = join(dir, "board.qsf");
    const quoted = (await readFile(boardPath, "utf8")).replaceAll("-name IO_STANDARD", '-name "IO_STANDARD"');
    for (const missing of [false, true]) {
      const text = missing ? quoted.replace('LVCMOS" -to count[0]', 'LVCMOS" -to absent') : quoted;
      await writeFile(boardPath, text);
      const result = await call("check", { configPath: configuration(folder), timeoutSeconds: 150 });
      const data = result.structuredContent;
      assert.deepEqual(JSON.parse(result.content[0].text), data);
      const fit = data.initial.fit;
      assert.equal(fit.ioPlacement.status, "placed");
      assert.equal(fit.board.portCount, 11);
      assert.equal(fit.board.matchedPinCount, 11);
      assert.equal(fit.board.matchedIoStandardCount, 11);
      assert.equal(fit.board.complete, !missing);
      assert.equal(fit.board.mismatchCount, missing ? 1 : 0);
      assert.equal(data.status, missing ? "failed" : "passed");
      if (missing) {
        assert.equal(fit.reason, "board_mismatch");
        assert.equal(fit.board.mismatches[0].port, "absent");
      }
      assert.equal(await readFile(boardPath, "utf8"), text);
    }
  });

  await testCase("quartus", "distinguishes an unplaced output from multiple bank attempts and an automatic fit", async t => {
    const name = process.platform === "win32" ? "quartus_map.exe" : "quartus_map";
    const map = process.env.RTL_TEST_QUARTUS ?? (process.env.PATH ?? "").split(delimiter)
      .filter(Boolean).map(folder => join(folder, name)).find(existsSync);
    if (!map) return t.skip("Quartus is required for physical pin placement");
    for (const [fixture, file] of [["quartus-io-fit", "rtlcheck"], ["byte-divrem", "quartus"]]) {
      const dir = join(workspace, fixture);
      await cp(fileURLToPath(new URL("../../examples/evaluation/" + fixture, import.meta.url)), dir, { recursive: true });
      const settings = JSON.parse(await readFile(join(dir, file + ".json"), "utf8"));
      settings.synthesis.executable = map;
      await writeFile(join(dir, "rtlcheck.json"), JSON.stringify(settings));
      const result = await call("check", { configPath: configuration(fixture), timeoutSeconds: 150 });
      const data = result.structuredContent;
      assert.deepEqual(data, JSON.parse(result.content[0].text));
      const fit = data.initial.fit;
      const p = fit.ioPlacement;
      const raw = await readFile(p.reportPath);
      assert.equal(createHash("sha256").update(raw).digest("hex"), p.reportSha256.toLowerCase());
      assert.equal(p.packagePins, 92);
      if (file === "rtlcheck") {
        assert.equal(data.status, "failed");
        assert.equal(fit.reason, "io_placement_capacity");
        assert.equal(p.status, "limited");
        assert.equal(p.totalPins, 83);
        assert.equal(p.unplacedCount, 1);
        assert.equal(p.limits[0].shortfall, 1);
        assert.equal(p.limits[0].available, null);
        assert.equal(p.trialCount, 3);
        assert.ok(p.bankTrials.every(x => x.port === p.unplacedPins[0].port));
        assert.match(raw.toString().split(/\r?\n/)[p.limits[0].reportLine - 1], /Error \(176208\)/);
      } else {
        assert.equal(data.status, "passed");
        assert.equal(p.status, "placed");
        assert.equal(p.totalPins, 22);
        assert.equal(p.noExactLocationCount, 22);
        assert.deepEqual(p.limits, []);
      }
    }
  });

  await testCase("quartus", "reports an excluded reset path on just one clock alias and preserves the complementary removal check", async (t) => {
    const name = process.platform === "win32" ? "quartus_map.exe" : "quartus_map";
    const map = process.env.RTL_TEST_QUARTUS ?? (process.env.PATH ?? "").split(delimiter)
      .filter(Boolean).map(folder => join(folder, name)).find(existsSync);
    if (!map) return t.skip("Quartus is required for native reset timing");
    const folder = "reset clock aliases";
    const dir = join(workspace, folder);
    await cp(fileURLToPath(new URL("../../examples/evaluation/reset-timing", import.meta.url)), dir, { recursive: true });
    for (const fixture of ["alias-groups", "alias-one"]) {
      const settings = JSON.parse(await readFile(join(dir, fixture + ".json"), "utf8"));
      settings.synthesis.executable = map;
      await writeFile(join(dir, "rtlcheck.json"), JSON.stringify(settings));
      const result = await call("check", { configPath: configuration(folder), timeoutSeconds: 120 });
      const data = result.structuredContent;
      const evidence = data.initial.timing.resetPaths;
      const cut = fixture === "alias-one";
      assert.equal(evidence.status, cut ? "failed" : "passed");
      assert.equal(evidence.expected, 24);
      assert.equal(evidence.timed, cut ? 21 : 24);
      const raw = await readFile(evidence.reportPath);
      assert.equal(createHash("sha256").update(raw).digest("hex"), evidence.reportSha256.toLowerCase());
      assert.ok(evidence.worstRemovalSlackNs > 0);
      if (!cut) {
        assert.equal(evidence.firstFailure, null);
        continue;
      }
      const failure = evidence.firstFailure;
      assert.equal(data.initial.timing.reason, "reset_path_false_path");
      assert.equal(failure.clock, "core");
        assert.equal(failure.capturePin, "capture[1]~reg0|clrn");
      assert.equal(failure.check, "recovery");
      assert.equal(failure.to, "capture[1]~reg0");
      assert.equal(failure.slackNs, null);
      assert.equal(failure.reportPath, failure.excludedReportPath);
      assert.match(await readFile(failure.timedReportPath, "utf8"), /Nothing to report/);
      assert.match(await readFile(failure.reportPath, "utf8"), /recovery false paths/);
    }
  });

  await testCase("quartus", "returns separate Quartus physical and 9-bit DSP counts with their native rows", async (t) => {
    const name = process.platform === "win32" ? "quartus_map.exe" : "quartus_map";
    const map = process.env.RTL_TEST_QUARTUS ?? (process.env.PATH ?? "").split(delimiter)
      .filter(Boolean).map(folder => join(folder, name)).find(existsSync);
    if (!map) return t.skip("Quartus is required for native fitted DSP usage");
    const folder = "Quartus DSP count";
    const dir = join(workspace, folder);
    const example = fileURLToPath(new URL("../../examples/evaluation/quartus-q7-products", import.meta.url));
    await cp(example, dir, { recursive: true });
    const config = join(dir, "rtlcheck.json");
    const settings = JSON.parse(await readFile(config, "utf8"));
    settings.synthesis.executable = map;
    settings.synthesis.dspBlocks.MULT9_ELEMENT = { min: 3, max: 3 };
    await writeFile(config, JSON.stringify(settings));
    const result = await call("check", { configPath: configuration(folder), timeoutSeconds: 85 });
    assert.equal(Boolean(result.isError), false, result.content?.[0]?.text);
    const data = result.structuredContent;
    assert.equal(data.status, "failed");
    assert.equal(data.stage, "fit");
    assert.equal(data.modelCalls, 0);
    assert.equal(data.initial.fit.reason, "dsp_block_limit");
    const dsp = data.initial.fit.dspBlocks;
    assert.deepEqual([dsp.counts.DSP.used, dsp.counts.DSP.available, dsp.counts.MULT9_ELEMENT.used, dsp.placed], [1, 15, 2, 2]);
    assert.deepEqual([dsp.counts.MULT9X9.used, dsp.counts.MULT18X18.used], [2, 0]);
    assert.equal(dsp.counts.DSP.source, "fit_report");
    assert.deepEqual([dsp.firstViolation.type, dsp.firstViolation.used, dsp.firstViolation.limit], ["MULT9_ELEMENT", 2, 3]);
    assert.equal(dsp.placements[0].sign, "Signed");
    assert.equal(dsp.placements[0].mode, "Simple Multiplier (9-bit)");
    assert.equal(dsp.placements[0].netlistLine, null);
    assert.notEqual(dsp.placements[0].location, dsp.placements[1].location);
    const report = await readFile(dsp.reportPath);
    const summary = await readFile(dsp.summaryPath);
    assert.equal(dsp.reportSha256, createHash("sha256").update(report).digest("hex").toUpperCase());
    assert.equal(dsp.summarySha256, createHash("sha256").update(summary).digest("hex").toUpperCase());
    assert.equal(report.toString("utf8").split(/\r?\n/)[dsp.firstViolation.line - 1].trim(), dsp.counts.MULT9_ELEMENT.text);
    assert.match(dsp.counts.MULT9X9.text, /Simple Multipliers \(9-bit\)\s+;\s+2\s+;/);
  });

  await testCase("quartus", "returns fitted Quartus RAM width mismatches with the exact report row", async (t) => {
    const name = process.platform === "win32" ? "quartus_map.exe" : "quartus_map";
    const map = process.env.RTL_TEST_QUARTUS ?? (process.env.PATH ?? "").split(delimiter)
      .filter(Boolean).map(folder => join(folder, name)).find(existsSync);
    if (!map) return t.skip("Quartus is required for native RAM instance geometry");
    const folder = "Quartus RAM instance";
    const dir = join(workspace, folder);
    const example = fileURLToPath(new URL("../../examples/evaluation/mixed-width-ram", import.meta.url));
    await cp(example, dir, { recursive: true });
    const config = join(dir, "rtlcheck.json");
    const settings = JSON.parse(await readFile(join(dir, "quartus.json"), "utf8"));
    settings.synthesis.executable = map;
    delete settings.synthesis.ramBlocks;
    delete settings.synthesis.netlistSimulation;
    delete settings.regressions;
    settings.synthesis.ramInstances["altsyncram:storage"].portBWidth = 16;
    await writeFile(config, JSON.stringify(settings));
    const result = await call("check", { configPath: configuration(folder), timeoutSeconds: 85 });
    assert.equal(Boolean(result.isError), false, result.content?.[0]?.text);
    const data = result.structuredContent;
    assert.deepEqual([data.status, data.stage, data.modelCalls], ["failed", "fit", 0]);
    assert.equal(data.initial.fit.reason, "ram_instance_mismatch");
    const fit = data.initial.fit.ramInstances;
    assert.deepEqual([fit.status, fit.checked, fit.mismatchCount], ["failed", 1, 1]);
    assert.deepEqual([fit.instances[0].values.portAWidth, fit.instances[0].values.portBWidth], [8, 32]);
    assert.equal(fit.instances[0].values.mixedPortReadDuringWrite, "Old data");
    const diff = fit.mismatches[0];
    assert.deepEqual([diff.selector, diff.field, diff.expected, diff.actual], ["altsyncram:storage", "portBWidth", 16, 32]);
    const report = await readFile(fit.reportPath);
    assert.equal(fit.reportSha256, createHash("sha256").update(report).digest("hex").toUpperCase());
    assert.equal(report.toString("utf8").split(/\r?\n/)[diff.line - 1].trim(), fit.instances[0].text);
  });

  await testCase("pds", "returns qualified native PDS APM ownership with the unchanged device total", async (t) => {
    const name = process.platform === "win32" ? "pds_shell.exe" : "pds_shell";
    const shell = process.env.RTL_TEST_PANGO ?? (process.env.PATH ?? "").split(delimiter)
      .filter(Boolean).map(folder => join(folder, name)).find(existsSync);
    const modelSim = process.env.RTL_TEST_MODELSIM_BIN;
    if (!shell || (!modelSim && spawnSync("vsim", ["-version"], { windowsHide: true }).status !== 0)) {
      return t.skip("PDS and ModelSim are required for native APM ownership");
    }
    const folder = "PDS APM 归属";
    const dir = join(workspace, folder);
    const example = fileURLToPath(new URL("../../examples/evaluation/pango-apm-rounding", import.meta.url));
    await cp(example, dir, { recursive: true });
    const config = join(dir, "rtlcheck.json");
    const settings = JSON.parse(await readFile(config, "utf8"));
    settings.synthesis.executable = shell;
    if (modelSim) settings.simulator.binDirectory = modelSim;
    await writeFile(config, JSON.stringify(settings));
    const exercise = JSON.parse(await readFile(new URL("../../examples/evaluation/pango-apm.json", import.meta.url), "utf8"));
    const [{ path, before, after }] = exercise.cases[0].mutations;
    const file = join(dir, path);
    const rtl = await readFile(file, "utf8");
    assert.ok(rtl.includes(before));
    await writeFile(file, rtl.replace(before, after));
    const result = await call("check", { configPath: configuration(folder), timeoutSeconds: 90 });
    assert.equal(Boolean(result.isError), false, result.content?.[0]?.text);
    const data = result.structuredContent;
    assert.equal(data.status, "failed");
    assert.equal(data.stage, "fit");
    assert.equal(data.modelCalls, 0);
    assert.equal(data.validationStatus, null);
    assert.equal(data.initial.fit.reason, "dsp_entity_limit");
    const dsp = data.initial.fit.dspBlocks;
    const preferred = "scale_pair/preferred/u_round";
    const auxiliary = "scale_pair/auxiliary/u_round";
    assert.deepEqual([dsp.counts.DSP.used, dsp.counts.DSP.available, dsp.placed], [0.5, 84, 1]);
    assert.deepEqual([dsp.byEntity[preferred].used, dsp.byEntity[auxiliary].used], [0, 0.5]);
    assert.deepEqual([dsp.firstViolation.entity, dsp.firstViolation.used, dsp.firstViolation.limit], [preferred, 0, 0.5]);
    assert.equal(dsp.placements[0].entity, auxiliary);
    assert.equal(dsp.placements[0].primitive, "V_APM_E1");
    assert.equal(dsp.placements[0].useSimd, true);
    const report = await readFile(dsp.reportPath);
    const netlist = await readFile(dsp.netlistPath);
    assert.equal(dsp.reportSha256, createHash("sha256").update(report).digest("hex").toUpperCase());
    assert.equal(dsp.netlistSha256, createHash("sha256").update(netlist).digest("hex").toUpperCase());
    assert.equal(report.toString("utf8").split(/\r?\n/)[dsp.firstViolation.line - 1].trim(), dsp.byEntity[preferred].text);
  });

  await testCase("pds", "returns the exact PDS DRM owner, physical half and collision mode", async (t) => {
    const name = process.platform === "win32" ? "pds_shell.exe" : "pds_shell";
    const shell = process.env.RTL_TEST_PANGO ?? (process.env.PATH ?? "").split(delimiter)
      .filter(Boolean).map(folder => join(folder, name)).find(existsSync);
    const modelSim = process.env.RTL_TEST_MODELSIM_BIN;
    if (!shell || (!modelSim && spawnSync("vsim", ["-version"], { windowsHide: true }).status !== 0)) {
      return t.skip("PDS and ModelSim are required for native DRM ownership");
    }
    const folder = "PDS DRM 归属";
    const dir = join(workspace, folder);
    const example = fileURLToPath(new URL("../../examples/evaluation/pango-drm-banks", import.meta.url));
    await cp(example, dir, { recursive: true });
    const config = join(dir, "rtlcheck.json");
    const settings = JSON.parse(await readFile(config, "utf8"));
    settings.synthesis.executable = shell;
    if (modelSim) settings.simulator.binDirectory = modelSim;
    await writeFile(config, JSON.stringify(settings));
    const exercise = JSON.parse(await readFile(new URL("../../examples/evaluation/pango-drm.json", import.meta.url), "utf8"));
    const [{ path, before, after }] = exercise.cases[0].mutations;
    const file = join(dir, path);
    const rtl = await readFile(file, "utf8");
    assert.ok(rtl.includes(before));
    await writeFile(file, rtl.replace(before, after));
    const result = await call("check", { configPath: configuration(folder), timeoutSeconds: 90 });
    assert.equal(Boolean(result.isError), false, result.content?.[0]?.text);
    const data = result.structuredContent;
    assert.equal(data.status, "failed");
    assert.equal(data.stage, "fit");
    assert.equal(data.modelCalls, 0);
    assert.equal(data.validationStatus, null);
    assert.equal(data.initial.fit.reason, "ram_entity_limit");
    const ram = data.initial.fit.ramBlocks;
    const preferred = "drm_pair/preferred/u_bank";
    const auxiliary = "drm_pair/auxiliary/u_bank";
    assert.deepEqual([ram.counts.DRM.used, ram.counts.DRM.available, ram.placed, ram.physicalSites], [0.5, 134, 1, 1]);
    assert.deepEqual([ram.byEntity[preferred].used, ram.byEntity[auxiliary].used], [0, 0.5]);
    assert.deepEqual([ram.firstViolation.entity, ram.firstViolation.used, ram.firstViolation.limit], [preferred, 0, 0.5]);
    assert.equal(ram.primitiveCounts.V_DRM9K.used, 1);
    const [cell] = ram.placements;
    assert.equal(cell.entity, auxiliary);
    assert.equal(cell.drmUnits, 0.5);
    assert.ok(cell.half === 0 || cell.half === 1);
    assert.equal(cell.location, `${cell.site}/V_DRM9K_${cell.half}`);
    assert.deepEqual([cell.dataWidthA, cell.dataWidthB, cell.writeModeA, cell.writeModeB], [16, 16, "NORMAL_WRITE", "NORMAL_WRITE"]);
    const report = await readFile(ram.reportPath);
    const netlist = await readFile(ram.netlistPath);
    assert.equal(ram.reportSha256, createHash("sha256").update(report).digest("hex").toUpperCase());
    assert.equal(ram.netlistSha256, createHash("sha256").update(netlist).digest("hex").toUpperCase());
    assert.equal(report.toString("utf8").split(/\r?\n/)[ram.firstViolation.line - 1].trim(), ram.byEntity[preferred].text);
  });

  await testCase("pds", "returns the native PDS DRM site violation with the original normalized total", async (t) => {
    const name = process.platform === "win32" ? "pds_shell.exe" : "pds_shell";
    const shell = process.env.RTL_TEST_PANGO ?? (process.env.PATH ?? "").split(delimiter)
      .filter(Boolean).map(folder => join(folder, name)).find(existsSync);
    const modelSim = process.env.RTL_TEST_MODELSIM_BIN;
    if (!shell || (!modelSim && spawnSync("vsim", ["-version"], { windowsHide: true }).status !== 0)) {
      return t.skip("PDS and ModelSim are required for native DRM locations");
    }
    const folder = "PDS DRM 位置";
    const dir = join(workspace, folder);
    const example = fileURLToPath(new URL("../../examples/evaluation/ram-blocks", import.meta.url));
    await cp(example, dir, { recursive: true });
    const config = join(dir, "pango.json");
    const settings = JSON.parse(await readFile(config, "utf8"));
    settings.synthesis.executable = shell;
    if (modelSim) settings.regressions[0].simulator.binDirectory = modelSim;
    await writeFile(config, JSON.stringify(settings));
    const exercise = JSON.parse(await readFile(new URL("../../examples/evaluation/pango-byte-bank.json", import.meta.url), "utf8"));
    const [{ path, before, after }] = exercise.cases.find(item => item.id === "byte-lanes-at-separate-sites").mutations;
    const file = join(dir, path);
    const rtl = await readFile(file, "utf8");
    assert.ok(rtl.includes(before));
    await writeFile(file, rtl.replace(before, after));
    const result = await call("check", { configPath: `${folder}/pango.json`, timeoutSeconds: 90 });
    assert.equal(Boolean(result.isError), false, result.content?.[0]?.text);
    const data = result.structuredContent;
    assert.equal(data.status, "failed");
    assert.equal(data.stage, "fit");
    assert.equal(data.modelCalls, 0);
    assert.equal(data.initial.fit.reason, "ram_site_limit");
    const ram = data.initial.fit.ramBlocks;
    assert.deepEqual([ram.counts.DRM.used, ram.physicalSites, ram.placed], [1, 2, 2]);
    assert.deepEqual(ram.firstViolation, { type: "DRM", used: 2, bound: "max", limit: 1, line: null, metric: "physicalSites" });
    assert.deepEqual(ram.placements.map(cell => cell.site).sort(), ["DRM_178_148", "DRM_178_168"]);
    const netlist = await readFile(ram.netlistPath);
    assert.equal(ram.netlistSha256, createHash("sha256").update(netlist).digest("hex").toUpperCase());
    for (const cell of ram.placements) assert.ok(netlist.toString("utf8").split(/\r?\n/)[cell.netlistLine - 1].includes(cell.location));
  });

  await testCase("pds", "returns the native PDS clock-to-output violation and its report row", async (t) => {
    const command = process.platform === "win32" ? "pds_shell.exe" : "pds_shell";
    const shell = process.env.RTL_TEST_PANGO ?? (process.env.PATH ?? "").split(delimiter)
      .filter(Boolean).map(folder => join(folder, command)).find(existsSync);
    const binDirectory = process.env.RTL_TEST_MODELSIM_BIN;
    if (!shell || (!binDirectory && spawnSync("vsim", ["-version"], { windowsHide: true }).status !== 0)) {
      return t.skip("PDS and ModelSim are required for native output timing");
    }
    const folder = "PDS output delay";
    const filename = "pango-io.json";
    const source = fileURLToPath(new URL("../../examples/evaluation/mes50hp", import.meta.url));
    await cp(source, join(workspace, folder), { recursive: true });
    const config = join(workspace, folder, filename);
    const settings = JSON.parse(await readFile(config, "utf8"));
    settings.synthesis.executable = shell;
    if (binDirectory) settings.simulator.binDirectory = binDirectory;
    settings.synthesis.timing.clockToOutput[0].maxNs = 2;
    await writeFile(config, JSON.stringify(settings));
    const result = await call("check", { configPath: folder + "/" + filename, timeoutSeconds: 85 });
    assert.equal(Boolean(result.isError), false);
    const data = result.structuredContent;
    assert.deepEqual(JSON.parse(result.content[0].text), data);
    assert.equal(data.status, "failed");
    assert.equal(data.stage, "timing");
    assert.equal(data.validationStatus, null);
    const io = data.initial.timing.clockToOutput;
    assert.equal(io.reason, "clock_to_output_violation");
    assert.deepEqual([io.checked, io.violations, io.missing], [4, 2, 0]);
    assert.equal(io.firstMissing, null);
    const native = await readFile(io.reportPath);
    assert.equal(io.reportSha256, createHash("sha256").update(native).digest("hex").toUpperCase());
    const full = JSON.parse(await readFile(data.reportPath, "utf8"));
    assert.deepEqual(io.firstViolation, full.initial.timing.clockToOutput.violations[0]);
    assert.equal(io.firstViolation.limitNs, 2);
    assert.ok(io.firstViolation.actualNs > io.firstViolation.limitNs);
    assert.match(native.toString("utf8").split(/\r?\n/)[io.firstViolation.line - 1], /board_clk\s+led\s+.*SLOW/);
  });

  await testCase("pds", "returns the PDS output skew limit and both measured pin arrivals", async (t) => {
    const command = process.platform === "win32" ? "pds_shell.exe" : "pds_shell";
    const shell = process.env.RTL_TEST_PANGO ?? (process.env.PATH ?? "").split(delimiter)
      .filter(Boolean).map(folder => join(folder, command)).find(existsSync);
    const binDirectory = process.env.RTL_TEST_MODELSIM_BIN;
    if (!shell || (!binDirectory && spawnSync("vsim", ["-version"], { windowsHide: true }).status !== 0)) {
      return t.skip("PDS and ModelSim are required for native output skew");
    }
    const folder = "PDS output skew";
    const source = fileURLToPath(new URL("../../examples/evaluation/pango-led-bus", import.meta.url));
    await cp(source, join(workspace, folder), { recursive: true });
    const config = join(workspace, configuration(folder));
    const settings = JSON.parse(await readFile(config, "utf8"));
    settings.synthesis.executable = shell;
    if (binDirectory) settings.simulator.binDirectory = binDirectory;
    await writeFile(config, JSON.stringify(settings));
    const exercise = JSON.parse(await readFile(new URL("../../examples/evaluation/pango-output-skew.json", import.meta.url), "utf8"));
    const mutation = exercise.cases[0].mutations[0];
    const rtl = join(workspace, folder, mutation.path);
    const original = await readFile(rtl, "utf8");
    assert.ok(original.includes(mutation.before));
    await writeFile(rtl, original.replace(mutation.before, mutation.after));

    const result = await call("check", { configPath: configuration(folder), timeoutSeconds: 85 });
    assert.equal(Boolean(result.isError), false);
    const data = result.structuredContent;
    assert.deepEqual(JSON.parse(result.content[0].text), data);
    assert.equal(data.status, "failed");
    assert.equal(data.stage, "timing");
    assert.equal(data.validationStatus, null);
    assert.equal(data.initial.timing.clockToOutput.status, "passed");
    const skew = data.initial.timing.outputBusSkew;
    assert.equal(skew.reason, "output_bus_skew_violation");
    assert.deepEqual([skew.checked, skew.violations, skew.missing], [2, 1, 0]);
    assert.equal(skew.firstMissing, null);
    const first = skew.firstViolation;
    assert.equal(first.clockEdge, "rising");
    assert.equal(first.corner, "slow");
    assert.equal(first.limitNs, 1.87);
    assert.ok(first.actualNs > first.limitNs);
    assert.notEqual(first.earliest.port, first.latest.port);
    const native = await readFile(skew.reportPath);
    assert.equal(skew.reportSha256, createHash("sha256").update(native).digest("hex").toUpperCase());
    const lines = native.toString("utf8").split(/\r?\n/);
    assert.ok(lines[first.earliest.line - 1].includes(first.earliest.port));
    assert.ok(lines[first.latest.line - 1].includes(first.latest.port));
  });

  await testCase("pds", "returns the PDS DDR input hold limit and its reported falling edge", async (t) => {
    const command = process.platform === "win32" ? "pds_shell.exe" : "pds_shell";
    const shell = process.env.RTL_TEST_PANGO ?? (process.env.PATH ?? "").split(delimiter)
      .filter(Boolean).map(folder => join(folder, command)).find(existsSync);
    const binDirectory = process.env.RTL_TEST_MODELSIM_BIN;
    if (!shell || (!binDirectory && spawnSync("vsim", ["-version"], { windowsHide: true }).status !== 0)) {
      return t.skip("PDS and ModelSim are required for native input timing");
    }
    const folder = "PDS DDR input timing";
    const source = fileURLToPath(new URL("../../examples/evaluation/pango-ddr-capture", import.meta.url));
    await cp(source, join(workspace, folder), { recursive: true });
    const config = join(workspace, configuration(folder));
    const settings = JSON.parse(await readFile(config, "utf8"));
    settings.synthesis.executable = shell;
    if (binDirectory) settings.simulator.binDirectory = binDirectory;
    await writeFile(config, JSON.stringify(settings));
    const exercise = JSON.parse(await readFile(new URL("../../examples/evaluation/pango-ddr-capture.json", import.meta.url), "utf8"));
    const mutation = exercise.cases[0].mutations[0];
    const rtl = join(workspace, folder, mutation.path);
    const original = await readFile(rtl, "utf8");
    assert.ok(original.includes(mutation.before));
    await writeFile(rtl, original.replace(mutation.before, mutation.after));
    const result = await call("check", { configPath: configuration(folder), timeoutSeconds: 85 });
    assert.equal(Boolean(result.isError), false);
    const data = result.structuredContent;
    assert.deepEqual(JSON.parse(result.content[0].text), data);
    assert.equal(data.status, "failed");
    assert.equal(data.stage, "timing");
    assert.equal(data.validationStatus, null);
    const timing = data.initial.timing.inputSetupHold;
    assert.equal(timing.reason, "input_setup_hold_violation");
    assert.deepEqual([timing.checked, timing.violations, timing.missing], [4, 1, 0]);
    const violation = timing.firstViolation;
    assert.deepEqual([violation.clock, violation.port, violation.bound, violation.corner, violation.clockEdge],
      ["board_clk", "data_in", "hold", "slow", "falling"]);
    assert.equal(violation.limitNs, 3.94);
    assert.ok(violation.actualNs > violation.limitNs);
    assert.equal(timing.firstMissing, null);
    const native = await readFile(timing.reportPath);
    assert.equal(timing.reportSha256, createHash("sha256").update(native).digest("hex").toUpperCase());
    assert.match(native.toString("utf8").split(/\r?\n/)[violation.line - 1], /board_clk\s+data_in\s+.*\(f\)\s+SLOW/);
  });

  await testCase("pds", "returns both PDS SDF corners and the original timed assertion from the failing corner", async (t) => {
    const command = process.platform === "win32" ? "pds_shell.exe" : "pds_shell";
    const shell = process.env.RTL_TEST_PANGO ?? (process.env.PATH ?? "").split(delimiter)
      .filter(Boolean).map(folder => join(folder, command)).find(existsSync);
    const binDirectory = process.env.RTL_TEST_MODELSIM_BIN;
    if (!shell || (!binDirectory && spawnSync("vsim", ["-version"], { windowsHide: true }).status !== 0)) {
      return t.skip("PDS and ModelSim are required for dual-corner backannotation");
    }
    const folder = "PDS DDR timing";
    const source = fileURLToPath(new URL("../../examples/evaluation/pango-ddr", import.meta.url));
    await cp(source, join(workspace, folder), { recursive: true });
    const config = join(workspace, configuration(folder));
    const settings = JSON.parse(await readFile(config, "utf8"));
    settings.synthesis.executable = shell;
    if (binDirectory) settings.simulator.binDirectory = binDirectory;
    settings.parameters = { SAMPLE_NS: 8 };
    settings.synthesis.netlistSimulation.sdfCorners = ["fast", "slow"];
    settings.synthesis.netlistSimulation.parallelism = 2;
    await writeFile(config, JSON.stringify(settings));

    const result = await call("check", { configPath: configuration(folder), timeoutSeconds: 85 });
    assert.equal(Boolean(result.isError), false);
    const data = result.structuredContent;
    assert.equal(data.status, "failed");
    assert.equal(data.stage, "netlist");
    assert.equal(data.validationStatus, null);
    const netlist = data.initial.netlist;
    assert.equal(netlist.sdf.corner, "slow");
    assert.equal(netlist.sdfExecution.effectiveParallelism, 2);
    assert.deepEqual(netlist.sdfExecution.runs.map(run => run.name), ["fast", "slow"]);
    assert.deepEqual(netlist.cornerRuns.map(run => [run.requestedCorner, run.actualCorner, run.status, run.sdfStatus]), [
      ["fast", "fast", "passed", "applied"], ["slow", "slow", "failed", "applied"],
    ]);
    const [fast, slow] = netlist.cornerRuns;
    assert.notEqual(fast.sdfSha256, slow.sdfSha256);
    assert.equal(fast.firstError, null);
    assert.deepEqual(slow.firstError, {
      inputFile: "pad_edges_tb.sv", line: 25,
      message: "DDR rising frame=4 expected=01 actual=00", simulationTime: 143, simulationTimeUnit: "ns",
    });
    for (const run of [fast, slow]) {
      assert.match(run.sdfSha256, /^[A-F0-9]{64}$/);
      assert.ok((await stat(run.sdfPath)).isFile());
      assert.ok((await stat(run.vcdPath)).isFile());
      assert.ok((await stat(run.gtkwPath)).isFile());
    }
  });

  await testCase("pds", "keeps static PDS timing failure with both diagnostic SDF runs", async (t) => {
    const command = process.platform === "win32" ? "pds_shell.exe" : "pds_shell";
    const shell = process.env.RTL_TEST_PANGO ?? (process.env.PATH ?? "").split(delimiter)
      .filter(Boolean).map(folder => join(folder, command)).find(existsSync);
    const binDirectory = process.env.RTL_TEST_MODELSIM_BIN;
    if (!shell || (!binDirectory && spawnSync("vsim", ["-version"], { windowsHide: true }).status !== 0)) {
      return t.skip("PDS and ModelSim are required for diagnostic timing replay");
    }
    const folder = "PDS RAM timing";
    const fixture = fileURLToPath(new URL("../../examples/evaluation/ram-blocks", import.meta.url));
    await cp(fixture, join(workspace, folder), { recursive: true });
    const configPath = join(folder, "pango-timing.json");
    const path = join(workspace, configPath);
    const settings = JSON.parse(await readFile(path, "utf8"));
    settings.synthesis.executable = shell;
    if (binDirectory) settings.regressions[0].simulator.binDirectory = binDirectory;
    await writeFile(path, JSON.stringify(settings));

    const { structuredContent: data } = await call("check", { configPath, timeoutSeconds: 95 });
    assert.equal(data.status, "failed");
    assert.equal(data.stage, "timing");
    assert.equal(data.validationStatus, null);
    const { timing, netlist } = data.initial;
    assert.equal(timing.reason, "clock_to_output_violation");
    assert.equal(timing.clockToOutput.firstViolation.corner, "slow");
    assert.equal(netlist.diagnosticOnly, true);
    assert.equal(netlist.status, "passed");
    assert.deepEqual(netlist.cornerRuns.map(run => [run.requestedCorner, run.status, run.sdfStatus]),
      [["fast", "passed", "applied"], ["slow", "passed", "applied"]]);
    assert.ok(netlist.cornerRuns.every(run => existsSync(run.gtkwPath)));
  });

  await testCase("quartus", "returns three distinct Quartus timing models declared in the native manifest", async (t) => {
    const command = process.platform === "win32" ? "quartus_map.exe" : "quartus_map";
    const map = process.env.RTL_TEST_QUARTUS ?? (process.env.PATH ?? "").split(delimiter)
      .filter(Boolean).map(folder => join(folder, command)).find(existsSync);
    const binDirectory = process.env.RTL_TEST_MODELSIM_BIN;
    if (!map || (!binDirectory && spawnSync("vsim", ["-version"], { windowsHide: true }).status !== 0)) {
      return t.skip("Quartus and ModelSim are required for native timing models");
    }
    const folder = "Quartus RAM timing";
    const fixture = fileURLToPath(new URL("../../examples/evaluation/ram-blocks", import.meta.url));
    await cp(fixture, join(workspace, folder), { recursive: true });
    const configPath = join(folder, "quartus-timing.json");
    const path = join(workspace, configPath);
    const settings = JSON.parse(await readFile(path, "utf8"));
    settings.synthesis.executable = map;
    if (binDirectory) settings.regressions[0].simulator.binDirectory = binDirectory;
    await writeFile(path, JSON.stringify(settings));

    const reply = await call("check", { configPath, timeoutSeconds: 100 });
    assert.equal(Boolean(reply.isError), false);
    const data = reply.structuredContent;
    assert.equal(data.status, "passed");
    assert.equal(data.validationStatus, "passed");
    const gate = data.initial.netlist;
    const corners = ["Slow -6 1.2V 85 Model", "Slow -6 1.2V 0 Model", "Fast -M 1.2V 0 Model"];
    assert.equal(gate.case, "native-timing");
    assert.deepEqual(gate.cornerManifest.corners, corners);
    assert.equal(gate.cornerManifest.sha256,
      createHash("sha256").update(await readFile(gate.cornerManifest.path)).digest("hex").toUpperCase());
    assert.deepEqual(gate.cornerRuns.map(run => [run.requestedCorner, run.actualCorner, run.temperatureC, run.status, run.sdfStatus]),
      corners.map((corner, i) => [corner, corner, i === 0 ? 85 : 0, "passed", "applied"]));
    assert.equal(new Set(gate.cornerRuns.map(run => run.sdfSha256)).size, 3);
    assert.ok(gate.cornerRuns.every(run => existsSync(run.gtkwPath)));
    assert.deepEqual(gate.cornerRuns.map(run => run.sdfCoverage.requiredHold[0].value), ["187", "169", "104"]);
    for (const run of gate.cornerRuns) {
      const hold = run.sdfCoverage.requiredHold[0];
      assert.equal(hold.instance, "/bank_timing_tb/dut/storage|auto_generated|ram_block1a0/we_a_register");
      assert.equal(hold.data, "d");
      assert.equal(hold.clock, "posedge clk");
      assert.equal(hold.timescale, "1ps");
      assert.equal(hold.status, "passed");
      assert.deepEqual(hold.gapLines, []);
      const sdf = await readFile(run.sdfPath, "utf8");
      assert.ok(sdf.split(/\r?\n/)[hold.line - 1].includes(`(HOLD d (posedge clk) (${hold.value}:`));
    }
  });

  await testCase("quartus", "returns the same-run clock and data edges for a native Quartus hold violation", async (t) => {
    const command = process.platform === "win32" ? "quartus_map.exe" : "quartus_map";
    const map = process.env.RTL_TEST_QUARTUS ?? (process.env.PATH ?? "").split(delimiter)
      .filter(Boolean).map(folder => join(folder, command)).find(existsSync);
    const binDirectory = process.env.RTL_TEST_MODELSIM_BIN;
    if (!map || (!binDirectory && spawnSync("vsim", ["-version"], { windowsHide: true }).status !== 0)) {
      return t.skip("Quartus and ModelSim are required for native hold waveform evidence");
    }
    const folder = "Quartus hold edges";
    const fixture = fileURLToPath(new URL("../../examples/evaluation/ram-blocks", import.meta.url));
    await cp(fixture, join(workspace, folder), { recursive: true });
    const configPath = join(folder, "quartus-hold-phase.json");
    const path = join(workspace, configPath);
    const settings = JSON.parse(await readFile(path, "utf8"));
    settings.synthesis.executable = map;
    if (binDirectory) settings.regressions[0].simulator.binDirectory = binDirectory;
    settings.synthesis.netlistSimulation.sdfCorners = ["Slow -6 1.2V 85 Model"];
    settings.regressions[0].plusArgs = ["+PHASE_PS=-5192"];
    await writeFile(path, JSON.stringify(settings));

    const reply = await call("check", { configPath, timeoutSeconds: 100 });
    assert.equal(Boolean(reply.isError), false);
    const data = reply.structuredContent;
    assert.equal(data.status, "failed");
    assert.equal(data.validationStatus, null);
    const gate = data.initial.netlist;
    assert.equal(gate.reason, "netlist_sdf_timing_violation");
    const run = gate.cornerRuns[0];
    assert.deepEqual(run.holdEdges, gate.waveform.holdEdges);
    assert.equal(run.holdEdges.status, "matched");
    assert.equal(run.holdEdges.intervalFs, 186000);
    assert.equal(run.holdEdges.limitFs, 187000);
    assert.equal(run.holdEdges.logLine, run.sdfRuntime.firstViolation.logLine);
    assert.deepEqual([run.holdEdges.clock.tick, run.holdEdges.clock.before, run.holdEdges.clock.after], [142544000, "0", "1"]);
    assert.deepEqual([run.holdEdges.data.tick, run.holdEdges.data.before, run.holdEdges.data.after], [142730000, "1", "0"]);
    assert.ok(run.nativeSignals.captured.includes(run.holdEdges.data.signal));
    assert.deepEqual(run.nativeSignals.missing, []);
    assert.ok((await readFile(run.gtkwPath, "utf8")).includes(`${run.holdEdges.data.signal}[0]`));
  });

  await testCase("pds", "returns an applied SDF with a failed scoped coverage gate", async (t) => {
    const command = process.platform === "win32" ? "pds_shell.exe" : "pds_shell";
    const shell = process.env.RTL_TEST_PANGO ?? (process.env.PATH ?? "").split(delimiter)
      .filter(Boolean).map(folder => join(folder, command)).find(existsSync);
    const binDirectory = process.env.RTL_TEST_MODELSIM_BIN;
    if (!shell || (!binDirectory && spawnSync("vsim", ["-version"], { windowsHide: true }).status !== 0)) {
      return t.skip("PDS and ModelSim are required for native SDF coverage");
    }
    const folder = "PDS SDF coverage";
    const source = fileURLToPath(new URL("../../examples/evaluation/pango-ddr-capture", import.meta.url));
    await cp(source, join(workspace, folder), { recursive: true });
    const configPath = folder + "/coverage.json";
    const config = join(workspace, configPath);
    const settings = JSON.parse(await readFile(config, "utf8"));
    settings.synthesis.executable = shell;
    if (binDirectory) settings.simulator.binDirectory = binDirectory;
    settings.synthesis.netlistSimulation.sdfCorners = ["fast"];
    settings.synthesis.netlistSimulation.sdfCoverage.requiredSetupHold[0].clock = "posedge ICLK";
    await writeFile(config, JSON.stringify(settings));
    const result = await call("check", { configPath, timeoutSeconds: 85 });
    assert.equal(Boolean(result.isError), false);
    const data = result.structuredContent;
    assert.deepEqual(JSON.parse(result.content[0].text), data);
    assert.equal(data.status, "failed");
    assert.equal(data.stage, "netlist");
    assert.equal(data.validationStatus, null);
    const netlist = data.initial.netlist;
    assert.equal(netlist.reason, "netlist_sdf_coverage_failed");
    assert.equal(netlist.sdf.status, "applied");
    const scope = netlist.sdf.coverage;
    assert.equal(scope.status, "failed");
    assert.deepEqual(scope, netlist.cornerRuns[0].sdfCoverage);
    assert.deepEqual(scope.counts, { paths: 9, checks: 46, transitions: 0 });
    const audit = JSON.parse(await readFile(scope.path, "utf8"));
    assert.equal(scope.reportSha256, createHash("sha256").update(await readFile(audit.reportPath)).digest("hex").toUpperCase());
    assert.equal(audit.violations[0].clock, "posedge ICLK");
    assert.deepEqual(audit.violations[0].unannotated.map(gap => gap.check), ["SETUP", "HOLD"]);
    assert.ok(netlist.cornerRuns[0].gtkwPath);
  });

  await testCase("pds", "returns the exact native setup violation and separate zeroed-limit records", async (t) => {
    const command = process.platform === "win32" ? "pds_shell.exe" : "pds_shell";
    const shell = process.env.RTL_TEST_PANGO ?? (process.env.PATH ?? "").split(delimiter)
      .filter(Boolean).map(folder => join(folder, command)).find(existsSync);
    const binDirectory = process.env.RTL_TEST_MODELSIM_BIN;
    if (!shell || (!binDirectory && spawnSync("vsim", ["-version"], { windowsHide: true }).status !== 0)) {
      return t.skip("PDS and ModelSim are required for runtime timing evidence");
    }
    const folder = "PDS runtime timing";
    const source = fileURLToPath(new URL("../../examples/evaluation/pango-ddr-capture", import.meta.url));
    await cp(source, join(workspace, folder), { recursive: true });
    const configPath = folder + "/runtime.json";
    const config = join(workspace, configPath);
    const settings = JSON.parse(await readFile(config, "utf8"));
    settings.synthesis.executable = shell;
    if (binDirectory) settings.simulator.binDirectory = binDirectory;
    settings.synthesis.netlistSimulation.sdfCorners = ["slow"];
    await writeFile(config, JSON.stringify(settings));
    const exercise = JSON.parse(await readFile(new URL("../../examples/evaluation/pango-sdf-runtime.json", import.meta.url), "utf8"));
    const mutation = exercise.cases[0].mutations[0];
    const rtl = join(workspace, folder, mutation.path);
    const original = await readFile(rtl, "utf8");
    assert.ok(original.includes(mutation.before));
    await writeFile(rtl, original.replace(mutation.before, mutation.after));
    const result = await call("check", { configPath, timeoutSeconds: 85 });
    assert.equal(Boolean(result.isError), false);
    const data = result.structuredContent;
    assert.deepEqual(JSON.parse(result.content[0].text), data);
    assert.equal(data.stage, "netlist");
    assert.equal(data.status, "failed");
    assert.equal(data.validationStatus, null);
    const netlist = data.initial.netlist;
    assert.equal(netlist.reason, "netlist_sdf_timing_violation");
    assert.equal(netlist.sdf.coverage.status, "passed");
    assert.equal(netlist.waveform.traceBasis, "timingCheck");
    const runtime = netlist.sdf.runtime;
    assert.deepEqual(runtime.counts, { violations: 1, zeroedLimits: 2 });
    assert.deepEqual(runtime, netlist.cornerRuns[0].sdfRuntime);
    const event = runtime.firstViolation;
    assert.deepEqual([event.check, event.simulationTime, event.simulationTimeUnit, event.intervalFs, event.limitFs],
      ["setup", 65353, "ps", 258000, 296000]);
    const matched = netlist.waveform.setupEdges;
    assert.deepEqual(matched, netlist.cornerRuns[0].setupEdges);
    assert.equal(matched.status, "matched");
    assert.equal(matched.data.signal, "ddr_runtime_tb.dut.IOL_327_134/IDDR/V_ISERDES.DI");
    assert.equal(matched.clock.signal, "ddr_runtime_tb.dut.IOL_327_134/IDDR/V_ISERDES.RCLK");
    assert.deepEqual([matched.data.tick, matched.clock.tick], [65095000, 65353000]);
    assert.equal(matched.logLine, event.logLine);
    assert.equal(runtime.firstZeroedLimit.code, "vsim-3004");
    const audit = JSON.parse(await readFile(runtime.path, "utf8"));
    assert.equal(audit.logs.stdout.sha256, createHash("sha256").update(await readFile(event.log)).digest("hex").toUpperCase());
    assert.ok(netlist.waveform.gtkwPath);
  });

  await testCase("core", "returns the VCD value and clock-edge counts for public waveform acceptance", async () => {
    const project = "ddr input";
    const source = fileURLToPath(new URL("../../examples/evaluation/ddr-input", import.meta.url));
    await cp(source, join(workspace, project), { recursive: true });
    const result = await call("check", { configPath: configuration(project) });
    assert.equal(Boolean(result.isError), false);
    const data = result.structuredContent;
    assert.equal(data.validationStatus, "passed");
    const wave = data.waveformAcceptance;
    assert.equal(wave.status, "ready");
    assert.equal(wave.verifyVcd, true);
    assert.equal(wave.sampleCount, 12);
    assert.equal(wave.vcdValueChecks, 30);
    assert.equal(wave.vcdEdgeChecks, 6);
    const full = JSON.parse(await readFile(data.reportPath, "utf8")).waveformAcceptance;
    assert.equal(full.vcdSampleEdges.rise.sampleCount, 3);
    assert.equal(full.vcdSampleEdges.fall.sampleCount, 3);
    const configPath = join(workspace, configuration(project));
    const settings = JSON.parse(await readFile(configPath, "utf8"));
    settings.waveformAcceptance.locations.rise.vcdSampleEdge.edge = "negedge";
    await writeFile(configPath, JSON.stringify(settings));
    const conflicting = (await call("check", { configPath: configuration(project) })).structuredContent;
    assert.equal(conflicting.status, "passed");
    assert.equal(conflicting.waveformAcceptance.status, "invalid_evidence");
    assert.equal(conflicting.waveformAcceptance.vcdPath, null);
    assert.match(conflicting.waveformAcceptance.diagnostic, /VCD 0->1/);
    assert.ok((await stat(conflicting.waveformAcceptance.diagnosticVcdPath)).isFile());
  });

  await testCase("modelsim", "returns ModelSim public acceptance with its verified split-vector waveform and original counter times", async (t) => {
    const binDirectory = process.env.RTL_TEST_MODELSIM_BIN;
    if (!binDirectory && spawnSync("vsim", ["-version"], { windowsHide: true }).status !== 0) {
      return t.skip("ModelSim is required for the ModelSim acceptance fixture");
    }
    const folder = join(workspace, "ModelSim counter");
    const source = fileURLToPath(new URL("../../examples/evaluation/counter", import.meta.url));
    await cp(source, folder, { recursive: true });
    const filename = "waveform-acceptance-modelsim.json";
    const config = join(folder, filename);
    if (binDirectory) {
      const settings = JSON.parse(await readFile(config, "utf8"));
      settings.simulator.binDirectory = binDirectory;
      await writeFile(config, JSON.stringify(settings));
    }
    const result = await call("check", { configPath: "ModelSim counter/" + filename, timeoutSeconds: 60 });
    assert.equal(Boolean(result.isError), false);
    const data = result.structuredContent;
    const wave = data.waveformAcceptance;
    assert.equal(data.validationStatus, "passed");
    assert.equal(wave.engine, "modelsim");
    assert.equal(wave.status, "ready");
    assert.equal(wave.sampleCount, 261);
    assert.equal(wave.vcdValueChecks, 783);
    const table = await readFile(wave.stimulusPath, "utf8");
    assert.match(table, /\| 36 ns \| rst_n=1, en=1 \| count=1 \| count=1 \|/);
    assert.match(table, /\| 2596 ns \| rst_n=1, en=1 \| count=0 \| count=0 \|/);
    const view = await readFile(wave.gtkwPath, "utf8");
    assert.match(view, /counter_tb\.count\[7\]/);
    assert.match(view, /counter_tb\.count\[0\]/);
    assert.match(await readFile(wave.vcdPath, "utf8"), /#2616000000\s+\$dumpall/);
  });

  await testCase("core", "returns both native assertion samples at one timestamp and diagnoses insufficient slots", async () => {
    const project = "sticky status";
    const source = fileURLToPath(new URL("../../examples/evaluation/sticky-status", import.meta.url));
    await cp(source, join(workspace, project), { recursive: true });
    const options = { configPath: configuration(project) };
    const data = (await call("check", options)).structuredContent;
    assert.equal(data.validationStatus, "passed");
    const wave = data.waveformAcceptance;
    assert.equal(wave.status, "ready");
    assert.equal(wave.vcdValueChecks, 22);
    assert.equal(wave.vcdEventChecks, 7);
    assert.equal(wave.vcdSettledDifferenceSamples, 2);
    const samples = JSON.parse(await readFile(wave.eventSamplesPath, "utf8"));
    assert.ok(samples.every(s => s.triggerLocation === "sticky_status_tb.sv:14" && s.location === "sticky_status_tb.sv:15"));
    const at = (tick) => samples.filter(s => s.tick === tick).map(s => [s.slot, s.values["sticky_status_tb.status"]]);
    assert.deepEqual(at(10000), [[1, "01"], [2, "11"]]);
    assert.deepEqual(at(25000), [[1, "10"], [2, "00"]]);
    assert.deepEqual(samples.filter(s => s.settledDifferences).map(s => [s.tick, s.slot, s.settledDifferences["sticky_status_tb.status"]]),
      [[10000, 1, "11"], [25000, 1, "00"]]);
    const configPath = join(workspace, options.configPath);
    const settings = JSON.parse(await readFile(configPath, "utf8"));
    settings.waveformAcceptance.locations.bus.vcdSampleEvent.slots = 1;
    await writeFile(configPath, JSON.stringify(settings));
    const failed = (await call("check", options)).structuredContent;
    assert.equal(failed.status, "passed");
    assert.equal(failed.waveformAcceptance.status, "invalid_evidence");
    assert.equal(failed.waveformAcceptance.eventSamplesPath, null);
    assert.equal(failed.waveformAcceptance.vcdEventChecks, 0);
    assert.equal(failed.waveformAcceptance.vcdSettledDifferenceSamples, 0);
    assert.match(failed.waveformAcceptance.diagnostic, /tick 10000.*at least 2/);
    assert.ok((await stat(failed.waveformAcceptance.diagnosticVcdPath)).isFile());
  });

  await testCase("modelsim", "returns ModelSim assertion slots and their settled differences over stdio", async (t) => {
    const binDirectory = process.env.RTL_TEST_MODELSIM_BIN;
    if (!binDirectory && spawnSync("vsim", ["-version"], { windowsHide: true }).status !== 0) {
      return t.skip("ModelSim is required for the native assertion fixture");
    }
    const project = "ModelSim sticky status";
    const source = fileURLToPath(new URL("../../examples/evaluation/sticky-status", import.meta.url));
    await cp(source, join(workspace, project), { recursive: true });
    const configPath = configuration(project);
    const config = join(workspace, configPath);
    const settings = JSON.parse(await readFile(config, "utf8"));
    settings.simulator = { engine: "modelsim", binDirectory };
    await writeFile(config, JSON.stringify(settings));

    const result = await call("check", { configPath, timeoutSeconds: 60 });
    assert.equal(Boolean(result.isError), false);
    const data = result.structuredContent;
    const wave = data.waveformAcceptance;
    assert.equal(data.validationStatus, "passed");
    assert.deepEqual([wave.engine, wave.status, wave.timescale, wave.vcdEventChecks, wave.vcdSettledDifferenceSamples],
      ["modelsim", "ready", "1fs", 7, 2]);
    const signal = "sticky_status_tb.status";
    const samples = JSON.parse(await readFile(wave.eventSamplesPath, "utf8"));
    assert.deepEqual(samples.filter(sample => sample.tick === 10000000).map(sample => [sample.slot, sample.values[signal]]),
      [[1, "01"], [2, "11"]]);
    assert.deepEqual(samples.map(sample => sample.values[signal]), ["01", "11", "10", "1Z", "1X", "10", "00"]);
    assert.equal(samples[0].settledDifferences[signal], "11");
    const full = JSON.parse(await readFile(data.reportPath, "utf8")).waveformAcceptance;
    assert.equal(full.vcdSampleEvents.bus.binding, "modelsim_breakpoint");
    assert.match(await readFile(wave.gtkwPath, "utf8"), /held_s0_bus_2_0_status/);
  });

  await testCase("modelsim", "returns the ModelSim startup event list with the VCD assertion lane", async (t) => {
    const binDirectory = process.env.RTL_TEST_MODELSIM_BIN;
    if (!binDirectory && spawnSync("vsim", ["-version"], { windowsHide: true }).status !== 0) {
      return t.skip("ModelSim is required for the startup assertion fixture");
    }
    const project = "ModelSim time zero";
    const dir = join(workspace, project);
    const source = fileURLToPath(new URL("../../examples/evaluation/sticky-status", import.meta.url));
    await cp(source, dir, { recursive: true });
    const config = join(dir, "rtlcheck.json");
    const settings = JSON.parse(await readFile(config, "utf8"));
    settings.simulator = { engine: "modelsim", binDirectory };
    await writeFile(config, JSON.stringify(settings));
    const bench = join(dir, "sticky_status_tb.sv");
    const text = await readFile(bench, "utf8");
    const startup = text.replace("#5 clk = 1;", `#0; drive(0, 0, 0); check_now(2'bx0, "Initial pending"); #5 clk = 1;`);
    assert.notEqual(startup, text);
    await writeFile(bench, startup);

    const result = await call("check", { configPath: configuration(project), timeoutSeconds: 60 });
    assert.equal(Boolean(result.isError), false);
    const { validationStatus, waveformAcceptance: wave } = result.structuredContent;
    assert.equal(validationStatus, "passed");
    assert.deepEqual([wave.engine, wave.status, wave.vcdEventChecks], ["modelsim", "ready", 8]);
    const rows = JSON.parse(await readFile(wave.eventSamplesPath, "utf8"));
    assert.deepEqual([rows[0].tick, rows[0].values["sticky_status_tb.status"], rows[0].pulseSource], [0, "X0", "modelsim_list"]);
    assert.ok(rows.slice(1).every(sample => sample.pulseSource === "modelsim_vcd"));
    assert.match(await readFile(wave.startupEventListPath, "utf8"), /^\/sticky_status_tb\/checked_status[ \t]+\r?$/m);
    assert.equal(await readFile(bench, "utf8"), startup);
  });

  await testCase("core", "returns all same-tick input drives and their matched assertions", async () => {
    const project = "priority inputs";
    await cp(fileURLToPath(new URL("../../examples/evaluation/priority-select", import.meta.url)), join(workspace, project), { recursive: true });
    const options = { configPath: configuration(project) };
    const data = (await call("check", options)).structuredContent;
    const wave = data.waveformAcceptance;
    assert.equal(data.validationStatus, "passed");
    assert.equal(wave.status, "ready");
    assert.deepEqual([wave.vcdDriveChecks, wave.vcdEventChecks, wave.vcdValueChecks], [4, 4, 12]);
    const drives = JSON.parse(await readFile(wave.driveEventsPath, "utf8"));
    const assertions = JSON.parse(await readFile(wave.eventSamplesPath, "utf8"));
    assert.deepEqual(drives.filter(d => d.tick === 10000).map(d => d.values["priority_select_tb.requests"]), ["0010", "1010", "1000"]);
    assert.deepEqual(assertions.map(s => [s.drive.sequence, s.drive.slot]), [[1, 1], [2, 2], [3, 3], [4, 1]]);
    const path = join(workspace, options.configPath);
    const settings = JSON.parse(await readFile(path, "utf8"));
    settings.waveformAcceptance.vcdDriveEvent.slots = 2;
    await writeFile(path, JSON.stringify(settings));
    const failed = (await call("check", options)).structuredContent;
    assert.equal(failed.status, "passed");
    assert.equal(failed.waveformAcceptance.status, "invalid_evidence");
    assert.equal(failed.waveformAcceptance.vcdDriveChecks, 0);
    assert.equal(failed.waveformAcceptance.driveEventsPath, null);
    assert.equal(failed.waveformAcceptance.eventSamplesPath, null);
    assert.match(failed.waveformAcceptance.diagnostic, /tick 10000.*vcdDriveEvent\.slots to at least 3/);
  });

  await testCase("core", "reports partially constrained ready bits while retaining the full measured packet handoff", async () => {
    const folder = "packet arbiter";
    await cp(fileURLToPath(new URL("../../examples/evaluation/frame-arb", import.meta.url)), join(workspace, folder), { recursive: true });
    const result = (await call("check", { configPath: configuration(folder) })).structuredContent;
    assert.equal(result.validationStatus, "passed");
    const wave = result.waveformAcceptance;
    assert.deepEqual([wave.status,wave.maskedExpectedValues,wave.unspecifiedExpectedBits,wave.vcdValueChecks], ["ready",4,5,99]);
    const table = await readFile(wave.stimulusPath, "utf8");
    assert.match(table, /A gap B waiting \| 20 ns \| 25 ns \|[^\r\n]*s_ready=0\? \|[^\r\n]*s_ready=1 \|/);
    const events = JSON.parse(await readFile(wave.eventSamplesPath, "utf8"));
    const accepted = events.find(event => event.tick === 65000);
    assert.equal(accepted.values["frame_arb_tb.m_src"], "0");
    assert.equal(accepted.settledDifferences["frame_arb_tb.m_src"], "1");
  });

  await testCase("core", "exposes independent channel transfers before response replacement and reset", async () => {
    const folder = "split write channels";
    await cp(fileURLToPath(new URL("../../examples/evaluation/axil-write", import.meta.url)), join(workspace, folder), { recursive: true });
    const result = (await call("check", { configPath: configuration(folder) })).structuredContent;
    assert.equal(result.validationStatus, "passed");
    const wave = result.waveformAcceptance;
    assert.equal(wave.status, "ready");
    assert.deepEqual(wave.handshakeCounts.B, { transfers: 3, indeterminate: 0, reset: 1, noTransfer: 11 });
    const ledger = JSON.parse(await readFile(wave.handshakeLedgerPath, "utf8"));
    assert.deepEqual(ledger.counts, wave.handshakeCounts);
    assert.equal(wave.handshakeHolds, undefined);
    const responses = ledger.samples.filter(row => row.channels.B === "transfer");
    assert.deepEqual(responses.map(row => [row.tick, row.pins["axil_tb.bresp"]]), [[85000,"00"],[95000,"10"],[155000,"00"]]);
  });

  await testCase("core", "binds Gray jumps to pre-edge samples, catches a reversed chain and rejects truncated evidence", async () => {
    const folder = "gray clock";
    const dir = join(workspace, folder);
    await cp(fileURLToPath(new URL("../../examples/evaluation/async-fifo-flags", import.meta.url)), dir, { recursive: true });
    const path = join(dir, "gray.json");
    const original = await readFile(path, "utf8");
    const request = async edit => {
      const cfg = JSON.parse(original);
      if (edit) edit(cfg.waveformAcceptance);
      await writeFile(path, JSON.stringify(cfg));
      const result = await call("check", { configPath: folder + "/gray.json", timeoutSeconds: 75 });
      const data = result.structuredContent;
      assert.deepEqual(JSON.parse(result.content[0].text), data);
      assert.equal(data.status, "passed");
      assert.equal(data.validationStatus, "passed");
      return data.waveformAcceptance;
    };
    const wave = await request();
    assert.equal(wave.status, "ready", wave.diagnostic);
    const data = JSON.parse(await readFile(wave.grayCrossingLedgerPath, "utf8"));
    assert.deepEqual(data.crossings.map(item => item.summary), wave.grayCrossingSummaries);
    assert.deepEqual(wave.grayCrossingSummaries.map(s => [s.status, s.accepted, s.multiBitSamples, s.resetsBetweenEdges]),
      [["matched",15,4,1], ["matched",13,3,1]]);
    const stage = data.crossings[0].events.find(row => row.tick === 300000);
    assert.deepEqual(stage.stageCaptureTicks, [300000,290000]);
    const reversed = await request(w => { w.grayCrossings = [w.grayCrossings[0]]; w.grayCrossings[0].stages.reverse(); });
    assert.equal(reversed.status, "ready", reversed.diagnostic);
    assert.equal(reversed.grayCrossingSummaries.length, 1);
    assert.equal(reversed.grayCrossingSummaries[0].status, "mismatch");
    const short = await request(w => { w.grayCrossings[0].destinationEdges++; });
    assert.equal(short.status, "invalid_evidence");
    assert.equal(short.grayCrossingLedgerPath, null);
    assert.equal(short.grayCrossingSummaries, null);
    const off = await request(w => { delete w.grayCrossings; });
    assert.equal(off.status, "ready");
    assert.equal(off.grayCrossingLedgerPath, undefined);
    assert.equal(off.grayCrossingSummaries, undefined);
  });

  await testCase("core", "compares integer division with accepted signed mode, exceptions and stalled outputs", async () => {
    const folder = "divrem replay";
    const dir = join(workspace, folder);
    await cp(fileURLToPath(new URL("../../examples/evaluation/divrem", import.meta.url)), dir, { recursive: true });
    const config = join(dir, "rtlcheck.json");
    const cfg = JSON.parse(await readFile(config, "utf8"));
    cfg.validation = cfg.validation.filter(entry => entry.id === "sweep4");
    const readWave = async () => {
      await writeFile(config, JSON.stringify(cfg));
      const result = await call("check", { configPath: configuration(folder), timeoutSeconds: 90 });
      const data = result.structuredContent;
      assert.deepEqual(JSON.parse(result.content[0].text), data);
      assert.equal(data.status, "passed");
      assert.equal(data.validationStatus, "passed");
      assert.equal(data.waveformAcceptance.status, "ready", data.waveformAcceptance.diagnostic);
      return data.waveformAcceptance;
    };
    const wave = await readWave();
    const log = JSON.parse(await readFile(wave.orderedPipelineLedgerPath, "utf8"));
    assert.deepEqual(wave.divisionSummary, log.division.summary);
    assert.deepEqual(wave.divisionSummary, {
      status: "matched", width: 8, delivered: 14, matched: 14, mismatched: 0, indeterminate: 0,
      divideByZero: 3, signedOverflow: 1, truncatedIdentityOnly: 0, holdViolations: 0, holdIndeterminate: 0,
      discardedOnReset: 2, pendingAtEnd: 0, gaps: 0,
    });
    assert.deepEqual(log.division.checks.slice(0, 2).map(row =>
      [row.dividend, row.actualQuotient, row.actualRemainder]), [["-7", "-2", "-1"], ["249", "83", "0"]]);
    const rule = cfg.waveformAcceptance.orderedPipeline.division;
    [rule.divisor, rule.dividend] = [rule.dividend, rule.divisor];
    assert.equal((await readWave()).divisionSummary.status, "mismatch");
    delete cfg.waveformAcceptance.orderedPipeline.division;
    assert.equal((await readWave()).divisionSummary, undefined);
  });

  await testCase("core", "matches signed phase to the accepted vector across the circular boundary and output stalls", async () => {
    const dir = join(workspace, "phase wrap");
    await cp(fileURLToPath(new URL("../../examples/evaluation/cordic-phase", import.meta.url)), dir, { recursive: true });
    const cfg = JSON.parse(await readFile(join(dir, "rtlcheck.json"), "utf8"));
    // The small exhaustive suite keeps the transport test short.
    cfg.validation = cfg.validation.filter(entry => entry.id === "small");
    const request = async () => {
      await writeFile(join(dir, "rtlcheck.json"), JSON.stringify(cfg));
      const result = await call("check", { configPath: configuration("phase wrap"), timeoutSeconds: 90 });
      const data = result.structuredContent;
      assert.deepEqual(JSON.parse(result.content[0].text), data);
      assert.equal(data.status, "passed");
      assert.equal(data.validationStatus, "passed");
      assert.equal(data.waveformAcceptance.status, "ready", data.waveformAcceptance.diagnostic);
      return data.waveformAcceptance;
    };
    const wave = await request();
    const log = JSON.parse(await readFile(wave.orderedPipelineLedgerPath, "utf8"));
    assert.deepEqual(wave.phaseVectorSummary, log.phaseVector.summary);
    assert.deepEqual(wave.phaseVectorSummary, {
      status: "matched", inputWidth: 12, phaseWidth: 12, delivered: 10, matched: 10, mismatched: 0,
      indeterminate: 0, wrapped: 1, zeroVectors: 1, maxAbsErrorCodes: 1, discardedOnReset: 2, pendingAtEnd: 0, gaps: 0,
    });
    const a = log.phaseVector.checks[0];
    assert.deepEqual([a.x, a.y, a.expectedPhase, a.actualPhase, a.linearErrorCodes, a.errorCodes], [-1304, 1, -2048, 2047, 4095, -1]);
    cfg.waveformAcceptance.orderedPipeline.phaseVector.maxErrorCodes = 0;
    const strict = await request();
    assert.equal(strict.phaseVectorSummary.status, "mismatch");
    assert.equal(strict.phaseVectorSummary.mismatched, 2);
  });

  await testCase("core", "reports full FIFO replacement and keeps a wrong depth diagnostic separate from acceptance", async () => {
    const folder = "sync queue";
    const dir = join(workspace, folder);
    await cp(fileURLToPath(new URL("../../examples/evaluation/queue", import.meta.url)), dir, { recursive: true });
    const configPath = folder + "/boundary.json";
    const request = async () => {
      const result = await call("check", { configPath, timeoutSeconds: 75 });
      const data = result.structuredContent;
      assert.deepEqual(JSON.parse(result.content[0].text), data);
      assert.equal(data.status, "passed");
      assert.equal(data.validationStatus, "passed");
      assert.equal(data.waveformAcceptance.status, "ready", data.waveformAcceptance.diagnostic);
      return data.waveformAcceptance;
    };
    const wave = await request();
    const ledger = JSON.parse(await readFile(wave.orderedPipelineLedgerPath, "utf8"));
    assert.deepEqual(wave.fifoSummary, ledger.fifo.summary);
    assert.deepEqual(wave.fifoSummary, {
      status: "matched", depth: 5, checkedHeads: 27, matchedHeads: 27, matchedTransfers: 16,
      fullReplacements: 10, stalledFullEdges: 3, discardedOnReset: 5, mismatchEdges: 0, unknownEdges: 0,
    });
    assert.equal(ledger.fifo.edges.length, 34);
    const path = join(workspace, configPath);
    const cfg = JSON.parse(await readFile(path, "utf8"));
    cfg.waveformAcceptance.orderedPipeline.fifo.depth = 4;
    await writeFile(path, JSON.stringify(cfg));
    const wrong = await request();
    assert.equal(wrong.fifoSummary.status, "mismatch");
    const bad = JSON.parse(await readFile(wrong.orderedPipelineLedgerPath, "utf8"));
    const first = bad.fifo.edges.find(item => item.status === "mismatch");
    assert.equal(first.tick, 65000);
    assert.deepEqual(first.reasons, ["wrong_input_ready"]);
    assert.equal(first.after, null);
  });

  await testCase("core", "separates ordered FIR presentation, transfer and reset without changing the assertion verdict", async () => {
    const folder = "ordered fir";
    const dir = join(workspace, folder);
    await cp(fileURLToPath(new URL("../../examples/evaluation/symmetric-fir", import.meta.url)), dir, { recursive: true });
    const configPath = configuration(folder);
    const request = async () => {
      const result = await call("check", { configPath, timeoutSeconds: 75 });
      const data = result.structuredContent;
      assert.deepEqual(JSON.parse(result.content[0].text), data);
      assert.equal(data.status, "passed");
      assert.equal(data.validationStatus, "passed");
      return data.waveformAcceptance;
    };
    const wave = await request();
    assert.equal(wave.status, "ready", wave.diagnostic);
    const ledger = JSON.parse(await readFile(wave.orderedPipelineLedgerPath, "utf8"));
    assert.deepEqual(wave.orderedPipelineCounts, ledger.counts);
    assert.equal(wave.fifoSummary, undefined);
    assert.deepEqual(ledger.counts, {
      inputTransfers: 8, outputTransfers: 6, delivered: 6, discardedOnReset: 2, pendingAtEnd: 0,
      unresolvedInputs: 0, unpairedOutputs: 0, peakInFlight: 2, stalledCycles: 3,
    });
    assert.deepEqual(ledger.samples.map(item => item.transferCycles), [4,4,3,null,null,2,2,2]);
    assert.deepEqual(ledger.samples.map(item => item.firstValidCycles), [2,4,2,null,null,2,2,2]);
    const path = join(dir, "rtlcheck.json");
    const cfg = JSON.parse(await readFile(path, "utf8"));
    cfg.waveformAcceptance.orderedPipeline.expectedEdges = 18;
    await writeFile(path, JSON.stringify(cfg));
    const incomplete = await request();
    assert.equal(incomplete.status, "invalid_evidence");
    assert.match(incomplete.diagnostic, /expected 18 handshake edges but observed 17/);
    assert.equal(incomplete.orderedPipelineLedgerPath, null);
    assert.equal(incomplete.orderedPipelineCounts, null);
    delete cfg.waveformAcceptance.orderedPipeline;
    await writeFile(path, JSON.stringify(cfg));
    const prior = await request();
    assert.equal(prior.status, "ready");
    assert.equal(prior.orderedPipelineCounts, undefined);
    assert.equal(prior.orderedPipelineLedgerPath, undefined);
  });

  await testCase("core", "identifies a changing blocked CIC word even when every retired sample passes the FIR checker", async () => {
    const folder = "signed decimator";
    const dir = join(workspace, folder);
    await cp(fileURLToPath(new URL("../../examples/evaluation/cic-decimator", import.meta.url)), dir, { recursive: true });
    const path = join(dir, "rtlcheck.json");
    const cfg = JSON.parse(await readFile(path, "utf8"));
    cfg.regressions = cfg.regressions.filter(item => item.id === "paced");
    delete cfg.validation;
    cfg.waveformAcceptance.regression = "paced";
    await writeFile(path, JSON.stringify(cfg));
    const source = join(dir, "cic_stream.sv");
    await writeFile(source, (await readFile(source, "utf8")).replace("assign out_sample = stored_sample;", "assign out_sample = out_ready ? stored_sample : ~stored_sample;"));
    const result = (await call("check", { configPath: configuration(folder) })).structuredContent;
    const wave = result.waveformAcceptance;
    assert.deepEqual([result.status, wave.status, wave.handshakeCounts.input.transfers, wave.handshakeCounts.output.transfers], ["passed","ready",48,16]);
    const ledger = JSON.parse(await readFile(wave.handshakeLedgerPath, "utf8"));
    assert.deepEqual(wave.handshakeHolds, ledger.holds);
    assert.equal(wave.handshakeHolds.input.violations, 0);
    assert.deepEqual(wave.signedSignals, ["audio_tb.in_sample", "audio_tb.out_sample"]);
    assert.equal(wave.handshakeHolds.output.violations, 9);
    const blocked = wave.handshakeHolds.output.runs;
    assert.ok(blocked.total > 0 && blocked.longest.edges > 0);
    assert.equal(Object.values(blocked.endings).reduce((sum, n) => sum + n), blocked.total);
    assert.ok(blocked.heldToTransfer < blocked.endings.transfer);
    assert.deepEqual(wave.handshakeHolds.output.firstViolation, {
      fromTick: 135000, tick: 145000, antecedent: "stalled", status: "violation", reason: "payload_changed",
      changes: { "audio_tb.out_sample": { before: "010001111111", after: "101110000000" } },
    });
    assert.match(await readFile(wave.stimulusPath, "utf8"), /135 ns 至 145 ns/);
  });

  await testCase("core", "reports the selected byte that changes on the READY recovery edge", async () => {
    const folder = "masked hold";
    const dir = join(workspace, folder);
    await cp(fileURLToPath(new URL("../../examples/evaluation/axis-keep-hold", import.meta.url)), dir, { recursive: true });
    const path = join(dir, "rtlcheck.json");
    const cfg = JSON.parse(await readFile(path, "utf8"));
    cfg.parameters = { MODE: 5 };
    await writeFile(path, JSON.stringify(cfg));
    const response = await call("check", {configPath:configuration(folder)});
    assert.equal(response.isError, false);
    const wave = response.structuredContent.waveformAcceptance;
    const ledger = JSON.parse(await readFile(wave.handshakeLedgerPath, "utf8"));
    assert.equal(wave.status, "ready");
    assert.deepEqual(wave.handshakeHolds, ledger.holds);
    assert.deepEqual([wave.handshakeCounts.output.transfers,wave.handshakeHolds.output.held,wave.handshakeHolds.output.violations], [1,1,1]);
    assert.equal(wave.handshakeHolds.output.runs.longestHeldToTransfer, null);
    assert.equal(wave.handshakeHolds.output.runs.longest.ending, "transfer");
    const violation = wave.handshakeHolds.output.firstViolation;
    assert.deepEqual([violation.fromTick,violation.tick,ledger.samples.at(-1).channels.output], [15000,25000,"transfer"]);
    assert.deepEqual(violation.maskStates["hold_word_tb.out_data"], {mask:"hold_word_tb.out_keep",before:"01",after:"01",comparedLanes:"01"});
    assert.deepEqual(violation.changes["hold_word_tb.out_data"], {before:"10XZ001110100001",after:"1110001010100000",lanes:[0]});
    assert.match(await readFile(wave.stimulusPath,"utf8"), /15 ns 至 25 ns.*字段 0/);
  });

  await testCase("formal", "reports the exact elaboration of a 64-bit aperture and its native replay", async (t) => {
    const specified = process.env.RTL_TEST_YOSYS;
    if (!specified && !["yosys","yowasp-yosys"].some(name => spawnSync(name, ["-V"], { windowsHide:true }).status === 0)) {
      return t.skip("Yosys is required for formal elaboration");
    }
    const folder = join(workspace, "aperture");
    await cp(fileURLToPath(new URL("../../examples/evaluation/address-window", import.meta.url)), folder, { recursive:true });
    const path = join(folder, "rtlcheck.json");
    const config = JSON.parse(await readFile(path, "utf8"));
    if (specified) config.formal.executable = specified;
    config.formal.parameters = { AW:64, BASE:"exact-base", WORDS:3 };
    await writeFile(path, JSON.stringify(config).replace('"exact-base"', "9007199254740993"));
    const result = (await call("check", {configPath:"aperture/rtlcheck.json", timeoutSeconds:45})).structuredContent;
    assert.equal(result.status, "passed");
    const formal = result.initial.formal;
    assert.equal(formal.elaboration.top, "window_formal");
    assert.deepEqual(formal.elaboration.parameters, { AW:"64", BASE:"9007199254740993", WORDS:"3" });
    assert.match(formal.elaboration.inputSha256, /^[a-f0-9]{64}$/i);
    assert.equal(formal.replay.elaborationSha256, formal.elaboration.sha256);
    assert.equal(formal.replay.status, "reproduced");
    const detail = JSON.parse(await readFile(result.reportPath, "utf8")).initial.formal;
    const cover = detail.replay.traces.find(trace => trace.id === "inside_window");
    const {pins} = JSON.parse(await readFile(cover.observationsPath, "utf8")).at(-1);
    assert.equal(pins.addr.length, 64);
    assert.equal(BigInt("0b" + pins.addr), 9007199254740993n + BigInt("0b" + pins.offset));
  });

  await testCase("formal", "reports signed native samples as exact strings and preserves an unknown four-state port", async (t) => {
    const yosys = process.env.RTL_TEST_YOSYS;
    if (!yosys && !["yosys","yowasp-yosys"].some(name => spawnSync(name, ["-V"], { windowsHide:true }).status === 0)) {
      return t.skip("Yosys is required for signed samples");
    }
    const folder = join(workspace, "signed-samples");
    await mkdir(folder, { recursive:true });
    await writeFile(join(folder, "pins.sv"), [
      "module pins(input en,output wire signed [128:0] word,output wire signed [3:0] mixed);",
      "assign word=en ? {1'b1,{127{1'b0}},1'b1} : 129'd0;",
      "`ifdef FORMAL", "assign mixed=4'b1001;", "`else", "assign mixed=4'b1xz1;", "`endif", "endmodule"
    ].join("\n"));
    await writeFile(join(folder, "h.sv"), [
      "module h(input en,output wire signed [128:0] word,output wire signed [3:0] mixed);",
      "pins dut(.*); always @* begin broken: assert(!en); on: cover(en); end endmodule"
    ].join("\n"));
    const config = {top:"pins",sources:["pins.sv"],formal:{top:"h",sources:["h.sv"],depth:1,replay:{dut:"pins"}}};
    if (yosys) config.formal.executable = yosys;
    await writeFile(join(folder, "rtlcheck.json"), JSON.stringify(config));
    const compact = (await call("check", {configPath:"signed-samples/rtlcheck.json",outDir:"reports/O'Brien $board",timeoutSeconds:45})).structuredContent;
    assert.equal(compact.status, "failed");
    const trace = compact.initial.formal.replay.first;
    assert.equal(trace.status, "reproduced");
    assert.deepEqual(trace.signedSample, {step:1,timePs:5000,signedDecimal:{word:String(1n-(1n<<128n)),mixed:null}});
    const row = JSON.parse(await readFile(trace.observationsPath, "utf8")).at(-1);
    assert.equal(row.pins.mixed, "1xz1");
    assert.equal(row.decimalPins.word, trace.signedSample.signedDecimal.word);
    const proof = JSON.parse(await readFile(compact.reportPath, "utf8")).initial.formal;
    assert.equal(typeof trace.openCommand, "string");
    assert.equal(trace.openCommand, proof.replay.traces[0].openCommand);
    assert.ok(trace.openCommand.includes("O''Brien $board"));
    for (const file of [trace.vcdPath, trace.gtkwPath]) assert.ok((await stat(file)).isFile());
    assert.equal(proof.portTypes.word.width, 129);
    assert.equal(proof.failureSamples.at(-1).decimalOutputs.mixed, "-7");
  });

  await testCase("formal", "distinguishes closed induction, an arbitrary-state step and a replayable reachable base", async (t) => {
    const specified = process.env.RTL_TEST_YOSYS;
    if (!specified && !["yosys", "yowasp-yosys"].some(name => spawnSync(name, ["-V"], { windowsHide: true }).status === 0)) {
      return t.skip("Yosys is required for temporal induction");
    }
    const folder = join(workspace, "credit-pool");
    await cp(fileURLToPath(new URL("../../examples/evaluation/credit-pool", import.meta.url)), folder, { recursive: true });
    const file = join(folder, "rtlcheck.json");
    const config = JSON.parse(await readFile(file, "utf8"));
    if (specified) config.formal.executable = specified;
    await writeFile(file, JSON.stringify(config));
    const args = { configPath: "credit-pool/rtlcheck.json", timeoutSeconds: 45 };
    const good = (await call("check", args)).structuredContent.initial.formal;
    assert.equal(good.induction.outcome, "proved");
    assert.equal(good.induction.provedDepth, 1);
    assert.equal(good.induction.baseThroughStep, 2);
    assert.match(good.induction.modelSha256, /^[a-f0-9]{64}$/i);
    await writeFile(file, JSON.stringify({ ...config, defines: ["CREDIT_WEAK"], formal: { ...config.formal, induction: { maxDepth: 2 } } }));
    const weak = (await call("repair", args)).structuredContent;
    assert.equal(weak.attempts.length, 0);
    assert.equal(weak.initial.formal.reason, "formal_induction_not_proven");
    assert.equal(weak.initial.formal.induction.outcome, "not_proven");
    assert.equal(weak.initial.formal.induction.failedBaseStep, null);
    const step = JSON.parse(await readFile(weak.initial.formal.induction.stepSamplesPath, "utf8")).at(-1);
    assert.deepEqual([step.outputs.free_slots, step.outputs.used_slots], ["00", "00"]);
    await writeFile(file, JSON.stringify(config));
    const rtl = join(folder, "credit_pool.sv");
    await writeFile(rtl, (await readFile(rtl, "utf8")).replace("give_ok && !take_ok", "give_ok"));
    const bad = (await call("check", args)).structuredContent.initial.formal;
    assert.equal(bad.induction.outcome, "base_refuted");
    assert.equal(bad.induction.failedBaseStep, 4);
    assert.equal(bad.induction.boundedThroughStep, 2);
    assert.equal(bad.induction.stepSamplesPath, null);
    assert.equal(bad.replay.first.witnessSource, "induction_base");
    assert.equal(bad.replay.first.status, "reproduced");
  });

  await testCase("core", "binds decoded I2S words to the original assertion window and the selected VCD", async () => {
    const folder = "serial audio";
    await cp(fileURLToPath(new URL("../../examples/evaluation/i2s-rx", import.meta.url)), join(workspace, folder), { recursive: true });
    const result = (await call("check", { configPath: configuration(folder) })).structuredContent;
    const wave = result.waveformAcceptance;
    assert.deepEqual([result.validationStatus, wave.status, wave.sampleCount, wave.vcdEdgeChecks], ["passed", "ready", 389, 194]);
    const ledger = JSON.parse(await readFile(wave.i2sLedgerPath, "utf8"));
    assert.deepEqual(ledger.counts, wave.i2sCounts);
    assert.deepEqual([ledger.counts.words, ledger.counts.left, ledger.counts.right, ledger.counts.unknownPayloads], [6, 3, 3, 1]);
    assert.equal(ledger.vcdSha256, createHash("sha256").update(await readFile(wave.vcdPath)).digest("hex").toUpperCase());
    assert.equal(ledger.testInputSha256, wave.testInputSha256);
    assert.deepEqual(ledger.words.map(word => word.channel), ["left","right","left","right","left","right"]);
    assert.deepEqual([ledger.words[0].msbTick, ledger.words[0].closingTick, ledger.words[0].paddingBits], [35000, 345000, "01XZ01XZ"]);
    assert.equal(ledger.words[2].payloadBits, "00000000000000000000Z0X0");
    assert.equal(wave.handshakeLedgerPath, undefined);
  });

  await testCase("core", "reports accepted SPI frames and actual receiver results", async () => {
    const folder = "SPI frame evidence";
    await cp(fileURLToPath(new URL("../../examples/evaluation/spi-wire-rx", import.meta.url)), join(workspace, folder), { recursive: true });
    const result = (await call("check", { configPath: configuration(folder) })).structuredContent;
    const wave = result.waveformAcceptance;
    assert.deepEqual([result.status, result.validationStatus, wave.status], ["passed", "passed", "ready"]);
    const ledger = JSON.parse(await readFile(wave.spiLedgerPath, "utf8"));
    assert.deepEqual(ledger.counts, wave.spiCounts);
    assert.equal(ledger.vcdSha256, createHash("sha256").update(await readFile(wave.vcdPath)).digest("hex").toUpperCase());
    assert.deepEqual([ledger.sampleEdge, ledger.words[0].completeTick, ledger.words[0].publication.tick], ["posedge", 320000, 326000]);
    assert.equal(ledger.words[0].misoBits, "01Z0X111");
    assert.equal(ledger.words[2].mosiBits, "10?00101");
    assert.equal(ledger.words[2].publication.status, "unavailable");
    assert.equal(ledger.unpairedPublications[0].reason, "ambiguous_clock");
    assert.ok(ledger.frames.at(-1).endTick > ledger.words.at(-1).publication.tick);
  });

  await testCase("core", "exposes accepted XGMII frames and uncertain verdicts over stdio", async () => {
    const folder = "XGMII evidence";
    await cp(fileURLToPath(new URL("../../examples/evaluation/xgmii-fcs", import.meta.url)), join(workspace, folder), { recursive: true });
    const result = (await call("check", { configPath: folder + "/xgmii-ledger.json" })).structuredContent;
    const wave = result.waveformAcceptance;
    assert.deepEqual([result.status, wave.status, wave.sampleCount], ["passed", "ready", 27]);
    const ledger = JSON.parse(await readFile(wave.xgmiiLedgerPath, "utf8"));
    assert.deepEqual(ledger.counts, wave.xgmiiCounts);
    assert.equal(ledger.vcdSha256, createHash("sha256").update(await readFile(wave.vcdPath)).digest("hex").toUpperCase());
    assert.equal(ledger.testInputSha256, wave.testInputSha256);
    assert.equal(ledger.frames[0].verdict.reason, "reset");
    assert.equal(ledger.frames[1].fcs.bytes[0].bits, "ZZZZ0010");
    assert.deepEqual(ledger.unpairedVerdicts.map(event => event.tick), [146000, 176000, 226000]);
    assert.equal(wave.xgmiiGapCounts, undefined);

    const gapResult = (await call("check", { configPath: folder + "/xgmii-gap-ledger.json" })).structuredContent;
    const gapWave = gapResult.waveformAcceptance;
    assert.deepEqual([gapResult.status, gapWave.status, gapWave.vcdEdgeChecks], ["passed", "ready", 29]);
    assert.deepEqual(gapWave.xgmiiGapCounts, { measured: 2, nonIdle: 1, unavailable: 6 });
    const gapLedger = JSON.parse(await readFile(gapWave.xgmiiLedgerPath, "utf8"));
    assert.equal(gapLedger.vcdSha256, createHash("sha256").update(await readFile(gapWave.vcdPath)).digest("hex").toUpperCase());
    assert.equal(gapLedger.testInputSha256, gapWave.testInputSha256);
    const gaps = gapLedger.interpacketGaps;
    assert.deepEqual(gaps.counts, gapWave.xgmiiGapCounts);
    assert.deepEqual(gaps.intervals.map(row => row.octetTimes), [10, null, null, null, null, null, 10, null, 2]);
    assert.deepEqual(gaps.intervals[6].firstNonIdle, { tick: 226000, lane: 1, control: "0", bits: "XXXXZZZZ" });
    assert.deepEqual(gaps.intervals[7].blockedBy, {
      reason: "unexpected_delimiter", tick: 246000, lane: 7, control: "1", bits: "11111011",
    });
  });

  await testCase("core", "reports VCD-bound RAM provenance and four-state transaction outcomes", async () => {
    const folder = "RAM evidence";
    await cp(fileURLToPath(new URL("../../examples/evaluation/ram-response", import.meta.url)), join(workspace, folder), { recursive: true });
    const normal = (await call("check", { configPath: configuration(folder) })).structuredContent;
    const normalWave = normal.waveformAcceptance;
    assert.deepEqual([normal.status, normal.validationStatus, normalWave.status], ["passed", "passed", "ready"]);
    assert.deepEqual([normalWave.ramTransactionCounts.matched, normalWave.ramTransactionCounts.discarded], [6, 2]);
    const result = (await call("check", { configPath: folder + "/provenance.json" })).structuredContent;
    const wave = result.waveformAcceptance;
    assert.deepEqual([result.status, wave.status, wave.sampleCount], ["passed", "ready", 38]);
    const ledger = JSON.parse(await readFile(wave.ramTransactionLedgerPath, "utf8"));
    assert.deepEqual(ledger.counts, wave.ramTransactionCounts);
    assert.equal(ledger.vcdSha256, createHash("sha256").update(await readFile(wave.vcdPath)).digest("hex").toUpperCase());
    assert.equal(ledger.testInputSha256, wave.testInputSha256);
    assert.deepEqual([ledger.counts.matched, ledger.counts.mismatched, ledger.counts.unavailable], [5, 1, 3]);
    assert.equal(ledger.transactions[0].response.dataBits, "1010XZ01");
    assert.equal(ledger.transactions[5].expected.origin.tick, 166000);
    assert.equal(ledger.transactions[5].response.tick, 186000);
    assert.equal(ledger.transactions[9].response.tagStatus, "mismatch");
    assert.deepEqual(ledger.unpairedResponses.map(({ tick }) => tick), [226000, 336000]);

    const maskedFolder = "Masked RAM evidence";
    await cp(fileURLToPath(new URL("../../examples/evaluation/ram", import.meta.url)), join(workspace, maskedFolder), { recursive: true });
    const maskedRun = (await call("check", { configPath: maskedFolder + "/waveform.json" })).structuredContent;
    const maskedWave = maskedRun.waveformAcceptance;
    assert.deepEqual([maskedRun.status, maskedRun.validationStatus, maskedWave.status, maskedWave.sampleCount],
      ["passed", "passed", "ready", 16]);
    const masked = JSON.parse(await readFile(maskedWave.ramTransactionLedgerPath, "utf8"));
    assert.deepEqual(masked.counts, maskedWave.ramTransactionCounts);
    assert.equal(masked.counts.maskedOffWrites, 1);
    assert.equal(masked.vcdSha256, createHash("sha256").update(await readFile(maskedWave.vcdPath)).digest("hex").toUpperCase());
    assert.deepEqual(masked.transactions[0].expected.lanes.map(({ writeTick, dataBits }) => [writeTick, dataBits]),
      [[46000, "10011010"], [26000, "00010010"]]);
    assert.deepEqual(masked.transactions[3].response.lanes.map(({ status }) => status), ["matched", "unavailable"]);

    const mixedFolder = "Mixed RAM evidence";
    await cp(fileURLToPath(new URL("../../examples/evaluation/mixed-width-ram", import.meta.url)), join(workspace, mixedFolder), { recursive: true });
    const mixedRun = (await call("check", { configPath: mixedFolder + "/provenance.json" })).structuredContent;
    const mixedWave = mixedRun.waveformAcceptance;
    assert.deepEqual([mixedRun.status, mixedRun.validationStatus, mixedWave.status], ["passed", "passed", "ready"]);
    const mixed = JSON.parse(await readFile(mixedWave.ramTransactionLedgerPath, "utf8"));
    assert.deepEqual(mixed.counts, mixedWave.ramTransactionCounts);
    assert.deepEqual([mixed.layout.writeLanes, mixed.layout.readLanes, mixed.layout.writeSelectorWidth], [1, 4, 2]);
    assert.equal(mixed.vcdSha256, createHash("sha256").update(await readFile(mixedWave.vcdPath)).digest("hex").toUpperCase());
    assert.deepEqual(mixed.transactions[1].expected.lanes.map(({ writeTick }) => writeTick), [26000, 36000, 76000, 56000]);
    assert.equal(mixed.transactions[2].collision, "none");

    const holdFolder = "No-change RAM evidence";
    await cp(fileURLToPath(new URL("../../examples/evaluation/ram-no-change", import.meta.url)), join(workspace, holdFolder), { recursive: true });
    const holdRun = (await call("check", { configPath: configuration(holdFolder) })).structuredContent;
    const holdWave = holdRun.waveformAcceptance;
    assert.deepEqual([holdRun.status, holdRun.validationStatus, holdWave.status], ["passed", "passed", "ready"]);
    const hold = JSON.parse(await readFile(holdWave.ramTransactionLedgerPath, "utf8"));
    assert.deepEqual(hold.counts, holdWave.ramTransactionCounts);
    assert.deepEqual([hold.counts.heldCaptures, hold.counts.uncertainCaptures], [7, 2]);
    assert.equal(hold.vcdSha256, createHash("sha256").update(await readFile(holdWave.vcdPath)).digest("hex").toUpperCase());
    assert.deepEqual(hold.transactions[3].capture, {
      action: "held", source: { kind: "read", tick: 56000, addressBits: "00" },
    });
    assert.equal(hold.transactions[3].response.tick, 96000);
  });

  await testCase("formal", "exposes a bounded cover witness and returns a missing scenario without calling the repair model", async (t) => {
    const specified = process.env.RTL_TEST_YOSYS;
    if (!specified && !["yosys", "yowasp-yosys"].some(name => spawnSync(name, ["-V"], { windowsHide: true }).status === 0)) {
      return t.skip("Yosys is required for native coverage");
    }
    const folder = join(workspace, "offer");
    await cp(fileURLToPath(new URL("../../examples/evaluation/elastic", import.meta.url)), folder, { recursive: true });
    const path = join(folder, "initiative-formal.json");
    const config = JSON.parse(await readFile(path, "utf8"));
    config.formal.earliestCovers = ["delivery_after_two_stalls"];
    if (specified) config.formal.executable = specified;
    await writeFile(path, JSON.stringify(config));
    const options = { configPath: "offer/initiative-formal.json" };
    const passed = (await call("check", options)).structuredContent;
    const proof = passed.initial.formal;
    assert.equal(passed.validationStatus, "passed");
    assert.deepEqual([proof.assertions, proof.reachedAssertions, proof.covers, proof.reachedCovers, proof.coverOnly], [3, 3, 2, 2, false]);
    assert.equal(proof.earliestCoverSearch.status, "verified");
    const [delivery] = proof.earliestCoverSearch.covers;
    assert.deepEqual([delivery.id, delivery.status, delivery.step, delivery.provedThroughStep], ["delivery_after_two_stalls", "verified", 5, 4]);
    assert.equal(JSON.parse(await readFile(delivery.stepsPath, "utf8")).at(-1).step, 5);
    assert.ok((await stat(delivery.proofLog)).size > 0);
    const steps = JSON.parse(await readFile(proof.witness.stepsPath, "utf8"));
    assert.equal(steps.at(-1).step, proof.witness.step);
    assert.ok((await stat(proof.witness.vcdPath)).size > 0);
    config.formal.depth = 4;
    await writeFile(path, JSON.stringify(config));
    const missed = (await call("repair", options)).structuredContent;
    assert.equal(missed.modelCalls, 0);
    assert.equal(missed.initial.formal.reason, "required_cover_not_reached");
    assert.deepEqual(missed.initial.formal.missingRequiredCovers, ["delivery_after_two_stalls"]);
    const [unreached] = missed.initial.formal.earliestCoverSearch.covers;
    assert.deepEqual([unreached.status, unreached.step, unreached.provedThroughStep], ["unreached", null, 4]);
  });

  await testCase("formal", "reports native clocked sites and preserves the actual activation count for a reviewed assertion", async (t) => {
    const specified = process.env.RTL_TEST_YOSYS;
    if (!specified && !["yosys", "yowasp-yosys"].some(name => spawnSync(name, ["-V"], { windowsHide: true }).status === 0)) {
      return t.skip("Yosys is required for clocked checks");
    }
    const folder = join(workspace, "spi-edge");
    await cp(fileURLToPath(new URL("../../examples/evaluation/spi-rx", import.meta.url)), folder, { recursive: true });
    const path = join(folder, "rtlcheck.json");
    const config = JSON.parse(await readFile(path, "utf8"));
    if (specified) config.formal.executable = specified;
    const harness = join(folder, "spi_formal.sv");
    const source = (await readFile(harness, "utf8"))
      .replace("input wire clk,rst_n", "input wire unused_mode,clk,rst_n")
      .replace("endmodule", "always @* assume (!unused_mode);\n    always @(posedge clk) if (unused_mode) reserved: assert (mosi);\nendmodule");
    await writeFile(harness, source);
    await writeFile(path, JSON.stringify(config));
    const options = { configPath: "spi-edge/rtlcheck.json" };
    const strict = (await call("check", options)).structuredContent.initial.formal;
    assert.equal(strict.reason, "assertion_not_reached");
    config.formal.reachabilityExemptions = [{ id: "reserved", fileSha256: createHash("sha256").update(source).digest("hex"), reason: "The fixture ties unused_mode low." }];
    await writeFile(path, JSON.stringify(config));
    const checked = (await call("check", options)).structuredContent;
    assert.equal(checked.validationStatus, "passed");
    const proof = checked.initial.formal;
    assert.deepEqual([proof.clockedChecks, proof.assertions, proof.reachedAssertions, proof.exemptUnreached, proof.reachedCovers], [7, 4, 3, 1, 2]);
    const report = JSON.parse(await readFile(checked.reportPath, "utf8"));
    assert.equal(report.initial.formal.clockedChecks.samplePhase, "before_edge");
    assert.equal(report.initial.formal.properties.find(property => property.id === "reserved").reached, false);
  });

  await testCase("formal", "returns original-RTL observations for both covers and a native assertion counterexample", async (t) => {
    const specified = process.env.RTL_TEST_YOSYS;
    if (!specified && !["yosys", "yowasp-yosys"].some(name => spawnSync(name, ["-V"], { windowsHide: true }).status === 0)) {
      return t.skip("Yosys is required for formal replay");
    }
    const folder = join(workspace, "crc");
    await cp(fileURLToPath(new URL("../../examples/evaluation/crc8-stream", import.meta.url)), folder, { recursive: true });
    const path = join(folder, "rtlcheck.json");
    const config = JSON.parse(await readFile(path, "utf8"));
    if (specified) config.formal.executable = specified;
    await writeFile(path, JSON.stringify(config));
    const options = { configPath: "crc/rtlcheck.json" };
    const control = (await call("check", options)).structuredContent;
    const good = control.initial.formal.replay;
    assert.equal(control.validationStatus, "passed");
    assert.deepEqual([good.engine, good.status, good.traces, good.reproduced], ["icarus", "reproduced", 2, 2]);
    assert.deepEqual([good.nativeRuns, good.reusedTraces, good.first.executionId], [2, 0, "t1"]);
    assert.equal(good.first.kind, "cover");
    assert.equal(good.first.witnessSource, "original");
    const dut = join(folder, "crc8_stream.sv");
    const rtl = await readFile(dut, "utf8");
    await writeFile(dut, rtl.replace("else if (enable)", "else if (enable && !start)"));
    const failed = (await call("check", options)).structuredContent;
    const trace = failed.initial.formal.replay.first;
    assert.equal(failed.initial.formal.reason, "assertion_failed");
    assert.deepEqual([trace.kind, trace.id, trace.status], ["assert", "specified_remainder", "reproduced"]);
    const rows = JSON.parse(await readFile(trace.observationsPath, "utf8"));
    assert.equal(rows[0].pins.crc, "xxxxxxxx");
    assert.equal(rows.at(-1).timePs, trace.step * 10000 - 5000);
    assert.deepEqual(rows.at(-1).target, { enable: "1", condition: "0", event: "hit" });
    assert.ok((await stat(trace.vcdPath)).size > 0);
    assert.ok((await readFile(trace.gtkwPath, "utf8")).includes(trace.vcdPath.replaceAll("\\", "/")));
  });

  await testCase("formal", "preserves an unknown source comparison in the compact native replay result", async (t) => {
    const specified = process.env.RTL_TEST_YOSYS;
    if (!specified && !["yosys", "yowasp-yosys"].some(name => spawnSync(name, ["-V"], { windowsHide: true }).status === 0)) {
      return t.skip("Yosys is required for source comparisons");
    }
    const folder = join(workspace, "unknown");
    await mkdir(folder);
    await writeFile(join(folder, "probe.sv"), "module probe(input clk,d,output reg q); always @(posedge clk) q<=d; endmodule");
    await writeFile(join(folder, "h.sv"), "module h(input clk,d,output q); probe dut(.*); always @(posedge clk) begin known: cover(!d && q==q); reflexive: cover(!d && q===q); end endmodule");
    const formal = {top:"h",clock:"clk",sources:["h.sv"],depth:1,requiredCovers:["known","reflexive"],replay:{dut:"probe",reuseStimuli:true}};
    if (specified) formal.executable = specified;
    await writeFile(join(folder, "case.json"), JSON.stringify({top:"probe",sources:["probe.sv"],formal}));
    const reply = (await call("check", {configPath:"unknown/case.json"})).structuredContent;
    const proof = reply.initial.formal;
    assert.equal(proof.reachedCovers, 2);
    assert.equal(proof.replay.status, "inconclusive");
    assert.deepEqual([proof.replay.reproduced, proof.replay.nativeRuns, proof.replay.reusedTraces], [1, 1, 1]);
    assert.equal(proof.replay.first.firstUnknownTargetStep, 1);
    assert.deepEqual(proof.replay.first.endpoint, {condition:"x",enable:"1",event:"unknown"});
    const [row] = JSON.parse(await readFile(proof.replay.first.observationsPath, "utf8"));
    assert.equal(row.pins.q, "x");
    assert.equal(row.timePs, 5000);
  });

  await testCase("formal", "locates an inconclusive native trace after a reproduced trace", async (t) => {
    const specified = process.env.RTL_TEST_YOSYS;
    if (!specified && !["yosys", "yowasp-yosys"].some(name => spawnSync(name, ["-V"], { windowsHide: true }).status === 0)) {
      return t.skip("Yosys is required for native replay evidence");
    }
    const folder = join(workspace, "replay issues");
    await mkdir(folder);
    await writeFile(join(folder, "probe.sv"), "module probe(input clk,d,output reg q); always @(posedge clk) q<=d; endmodule");
    await writeFile(join(folder, "h.sv"), "module h(input clk,d,output q); probe dut(.*); always @(posedge clk) begin a_known: cover(!d && q===q); z_maybe: cover(!d && q==q); end endmodule");
    const formal = {top:"h",clock:"clk",sources:["h.sv"],depth:1,requiredCovers:["a_known","z_maybe"],replay:{dut:"probe",reuseStimuli:true}};
    if (specified) formal.executable = specified;
    await writeFile(join(folder, "case.json"), JSON.stringify({top:"probe",sources:["probe.sv"],formal}));
    const response = (await call("check", {configPath:"replay issues/case.json"})).structuredContent;
    const replay = response.initial.formal.replay;
    assert.equal(replay.reason, "trace_evidence");
    assert.equal(replay.first.status, "reproduced");
    assert.equal(replay.first.id, "a_known");
    assert.deepEqual([replay.firstIssue.id,replay.firstIssue.status,replay.firstIssue.reason], ["z_maybe","inconclusive","unknown_property_or_assumption"]);
    const full = JSON.parse(await readFile(response.reportPath, "utf8")).initial.formal.replay;
    const trace = full.traces.find(entry => entry.id === replay.firstIssue.id);
    assert.equal(replay.firstIssue.observationsPath, trace.observationsPath);
    assert.equal(replay.firstIssue.openCommand, trace.openCommand);
    const [row] = JSON.parse(await readFile(replay.firstIssue.observationsPath, "utf8"));
    assert.deepEqual([row.timePs,row.pins.q,row.target.condition], [5000,"x","x"]);
  });

  await testCase("formal", "reports guarded replay scope and an unknown native qualifier", async (t) => {
    const specified = process.env.RTL_TEST_YOSYS;
    if (!specified && !["yosys", "yowasp-yosys"].some(name => spawnSync(name, ["-V"], { windowsHide: true }).status === 0)) {
      return t.skip("Yosys is required for guarded replay");
    }
    const folder = join(workspace, "guarded replay");
    await mkdir(folder);
    await writeFile(join(folder, "probe.sv"), [
      "module probe(input req, output [1:0] payload, output valid);",
      "`ifdef FORMAL",
      "assign valid=req; assign payload=2'b11;",
      "`else",
      "assign valid=req ? 1'bz : 1'b0; assign payload=2'b0x;",
      "`endif",
      "endmodule",
    ].join("\n"));
    await writeFile(join(folder, "h.sv"), [
      "module h(input req, output [1:0] payload, output valid); probe dut(.*);",
      "always @* begin idle: cover(!req); driven: cover(req); end",
      "endmodule",
    ].join("\n"));
    const formal = {top:"h",depth:1,sources:["h.sv"],requiredCovers:["idle","driven"],
      replay:{dut:"probe",outputGuards:{payload:"valid"}}};
    if (specified) formal.executable = specified;
    await writeFile(join(folder, "case.json"), JSON.stringify({top:"probe",sources:["probe.sv"],formal}));
    const result = await call("check", {configPath:"guarded replay/case.json"});
    assert.equal(result.isError, false);
    assert.equal(result.structuredContent.status, "passed");
    const replay = result.structuredContent.initial.formal.replay;
    assert.deepEqual(replay.outputGuards, {payload:"valid"});
    assert.equal(replay.reproduced, 1);
    assert.equal(replay.firstIssue.reason, "unknown_output_guard");
    assert.deepEqual(replay.firstIssue.firstUnknownGuard, {guard:"valid",step:1,timePs:5000,solver:"1",actual:"z"});
    assert.equal(replay.firstIssue.outputGuardChecks.unknown, 1);
    const [row] = JSON.parse(await readFile(replay.firstIssue.observationsPath, "utf8"));
    assert.equal(row.pins.payload, "0x");
    assert.deepEqual(row.guardStates.valid, {solver:"1",actual:"z",status:"unknown"});
  });

  await testCase("formal", "reports the sampled byte mask and the first unresolved lane", async (t) => {
    const specified = process.env.RTL_TEST_YOSYS;
    if (!specified && !["yosys", "yowasp-yosys"].some(name => spawnSync(name, ["-V"], { windowsHide: true }).status === 0)) {
      return t.skip("Yosys is required for masked replay");
    }
    const folder = join(workspace, "masked replay");
    await mkdir(folder);
    await writeFile(join(folder, "probe.sv"), [
      "module probe(input req, output [15:0] payload, output [-1:0] keep);",
      "`ifdef FORMAL",
      "assign keep=2'b01; assign payload=16'hab45;",
      "`else",
      "assign keep=req ? 2'bz1 : 2'b01; assign payload=16'bxz10110001000101;",
      "`endif",
      "endmodule",
    ].join("\n"));
    await writeFile(join(folder, "h.sv"), [
      "module h(input req, output [15:0] payload, output [-1:0] keep); probe dut(.*);",
      "always @* begin a_partial: cover(!req); z_unknown: cover(req); end",
      "endmodule",
    ].join("\n"));
    const outputMasks = {payload:{mask:"keep",bitsPerLane:8}};
    const formal = {top:"h",depth:1,sources:["h.sv"],requiredCovers:["a_partial","z_unknown"],replay:{dut:"probe",outputMasks}};
    if (specified) formal.executable = specified;
    await writeFile(join(folder, "case.json"), JSON.stringify({top:"probe",sources:["probe.sv"],formal}));
    const result = await call("check", {configPath:"masked replay/case.json"});
    assert.equal(result.isError, false);
    assert.equal(result.structuredContent.status, "passed");
    const replay = result.structuredContent.initial.formal.replay;
    assert.deepEqual(replay.outputMasks, outputMasks);
    assert.equal(replay.reproduced, 1);
    assert.equal(replay.first.outputMaskChecks.inactiveBits, 8);
    assert.equal(replay.firstIssue.reason, "unknown_output_mask");
    assert.deepEqual(replay.firstIssue.firstUnknownMask, {step:1,timePs:5000,port:"payload",mask:"keep",lane:1,maskBit:-1,solver:"0",actual:"z"});
    assert.equal(replay.firstIssue.outputMaskChecks.unknownLanes, 1);
    const [row] = JSON.parse(await readFile(replay.firstIssue.observationsPath, "utf8"));
    assert.equal(row.pins.payload, "xz10110001000101");
    assert.deepEqual(row.maskStates.payload, {mask:"keep",solver:"01",actual:"z1",comparedLanes:"01"});
  });

  await testCase("formal", "locates the initializer failure when replay has no native trace", async (t) => {
    const specified = process.env.RTL_TEST_YOSYS;
    if (!specified && !["yosys", "yowasp-yosys"].some(name => spawnSync(name, ["-V"], { windowsHide: true }).status === 0)) {
      return t.skip("Yosys is required for initializer diagnostics");
    }
    const folder = join(workspace, "initializer diagnostics");
    await mkdir(folder);
    await writeFile(join(folder, "probe.sv"), "module probe(input [1:0] addr,output pin); assign pin=addr[0]; endmodule");
    await writeFile(join(folder, "h.sv"), [
      "module h(input [1:0] addr,output pin,output [7:0] word); probe dut(.*);",
      "reg [7:0] table_data[0:3]; integer i;",
      "initial for(i=0;i<4;i=i+1) table_data[i]=(addr==addr ? 68 : 68)+17*i;",
      "assign word=table_data[addr];",
      "always @* begin exact: assert(pin==addr[0]); selected: cover(addr==1); end endmodule",
    ].join("\n"));
    const formal = {top:"h",sources:["h.sv"],depth:1,requiredCovers:["selected"],replay:{dut:"probe"}};
    if (specified) formal.executable = specified;
    await writeFile(join(folder, "case.json"), JSON.stringify({top:"probe",sources:["probe.sv"],formal}));
    const response = (await call("check", {configPath:"initializer diagnostics/case.json"})).structuredContent;
    assert.equal(response.status, "passed");
    assert.equal(response.initial.formal.reachedCovers, 1);
    const replay = response.initial.formal.replay;
    assert.deepEqual([replay.status,replay.reason,replay.traces,replay.firstIssue], ["inconclusive","observer_unavailable",0,null]);
    assert.match(replay.diagnostic, /memory initializer/);
    assert.equal(replay.initializerPreparation.reason, "initializer_not_proven_constant");
    assert.ok(replay.initializerPreparation.selectedCells > 0);
    assert.match(await readFile(replay.initializerPreparation.diagnosticPath, "utf8"), /Non-constant .* in memory initialization/);
  });

  await testCase("formal", "reports how an asynchronous reset is sampled and links the original native evidence", async (t) => {
    const specified = process.env.RTL_TEST_YOSYS;
    if (!specified && !["yosys", "yowasp-yosys"].some(name => spawnSync(name, ["-V"], { windowsHide: true }).status === 0)) {
      return t.skip("Yosys is required for the reset proof");
    }
    const project = "async reset";
    const source = fileURLToPath(new URL("../../examples/evaluation/reset-release/", import.meta.url));
    await cp(source, join(workspace, project), { recursive: true });
    const configPath = join(workspace, project, "formal.json");
    const config = JSON.parse(await readFile(configPath, "utf8"));
    if (specified) { config.formal.executable = specified; await writeFile(configPath, JSON.stringify(config)); }
    const response = (await call("check", {configPath:project+"/formal.json",timeoutSeconds:60})).structuredContent;
    assert.equal(response.status, "passed");
    assert.equal(response.validationStatus, "passed");
    const proof = response.initial.formal;
    assert.deepEqual([proof.asyncReset.status,proof.asyncReset.sampling], ["modeled","held_input_level"]);
    const [input] = proof.asyncReset.inputs;
    assert.deepEqual([input.port,input.activeLevel,input.bits], ["arst_n",0,2]);
    assert.equal(proof.replay.status, "reproduced");
    assert.match(await readFile(proof.asyncReset.logPath, "utf8"), /ASYNC2SYNC/);
    const full = JSON.parse(await readFile(response.reportPath, "utf8")).initial.formal;
    assert.equal(full.asyncReset.sampledModel, proof.asyncReset.modelPath);
    assert.notEqual(full.preparedModel, proof.asyncReset.modelPath);
    const trace = full.replay.traces.find(entry => entry.id === "reset_asserted");
    const sample = JSON.parse(await readFile(trace.observationsPath,"utf8")).at(-1);
    assert.deepEqual([sample.timePs,sample.pins.arst_n,sample.pins.clk,sample.pins.released], [45000,"0","0","0"]);
  });

  await testCase("formal", "exposes evidence for declared CDC chains and a simulation-surviving fanout", async (t) => {
    const specified = process.env.RTL_TEST_YOSYS;
    if (!specified && !["yosys", "yowasp-yosys"].some(name => spawnSync(name, ["-V"], { windowsHide: true }).status === 0)) {
      return t.skip("Yosys is required for the structural check");
    }
    const project = "pulse CDC";
    const base = fileURLToPath(new URL("../../examples/evaluation/", import.meta.url));
    await cp(join(base, "pulse-cdc"), join(workspace, project), { recursive: true });
    const path = join(workspace, project, "structural.json");
    const options = { configPath: project + "/structural.json" };
    const config = JSON.parse(await readFile(path, "utf8"));
    if (specified) { config.cdc.executable = specified; await writeFile(path, JSON.stringify(config)); }
    const healthy = (await call("check", options)).structuredContent;
    assert.equal(healthy.initial.cdc.status, "passed");
    assert.equal(healthy.initial.cdc.checkedChains, 1);
    const manifest = JSON.parse(await readFile(join(base, "pulse-cdc.json"), "utf8"));
    for (const mutation of manifest.cases.find(c => c.id === "first-stage-drives-logic").mutations) {
      const rtl = join(workspace, project, mutation.path);
      await writeFile(rtl, (await readFile(rtl, "utf8")).replace(mutation.before, mutation.after));
    }
    const failed = (await call("check", options)).structuredContent;
    assert.equal(failed.initial.stage, "cdc");
    assert.equal(failed.initial.cdc.failingChain, "pulse_level");
    assert.equal(failed.initial.cdc.reason, "chain_violation");
    const proof = JSON.parse(await readFile(failed.initial.cdc.evidencePath, "utf8"));
    assert.equal(proof.chains[0].findings[0].pin.type, "$xor");
  });

  await testCase("formal", "checks local reset pins before equivalent release registers can be merged", async (t) => {
    const specified = process.env.RTL_TEST_YOSYS;
    if (!specified && !["yosys", "yowasp-yosys"].some(name => spawnSync(name, ["-V"], { windowsHide: true }).status === 0)) {
      return t.skip("Yosys is required for reset synchronizer checks");
    }
    const project = "reset domains";
    const base = fileURLToPath(new URL("../../examples/evaluation/", import.meta.url));
    await cp(join(base, "reset-domains"), join(workspace, project), { recursive: true });
    const path = join(workspace, project, "rtlcheck.json");
    const options = { configPath: configuration(project) };
    const config = JSON.parse(await readFile(path, "utf8"));
    if (specified) { config.cdc.executable = specified; await writeFile(path, JSON.stringify(config)); }
    const healthy = (await call("check", options)).structuredContent;
    assert.equal(healthy.initial.cdc.status, "passed");
    assert.equal(healthy.initial.cdc.checkedChains, 2);
    assert.equal(healthy.initial.cdc.checkedResetChains, 2);
    const proof = JSON.parse(await readFile(healthy.initial.cdc.evidencePath, "utf8"));
    assert.deepEqual(proof.resetChains.map(c => c.stages.length), [2, 3]);
    const sha = createHash("sha256").update(await readFile(healthy.initial.cdc.resetNetlistPath)).digest("hex");
    assert.equal(proof.resetNetlistSha256.toLowerCase(), sha);
    const manifest = JSON.parse(await readFile(join(base, "reset-domains.json"), "utf8"));
    const [mutation] = manifest.cases.find(c => c.id === "raw-reset-masked-data").mutations;
    const rtl = join(workspace, project, mutation.path);
    await writeFile(rtl, (await readFile(rtl, "utf8")).replaceAll("\r\n", "\n").replace(mutation.before, mutation.after));
    const failed = (await call("check", options)).structuredContent;
    assert.equal(failed.initial.stage, "cdc");
    assert.equal(failed.initial.cdc.failingChain, "a");
    const evidence = JSON.parse(await readFile(failed.initial.cdc.evidencePath, "utf8"));
    assert.equal(evidence.resetChains[0].findings[0].code, "sink_reset");
    assert.equal(evidence.resetChains[0].sinks[0].resetBit, evidence.resetChains[0].sourceBit);
    assert.equal(evidence.resetChains[1].status, "passed");
  });

  await testCase("core", "reports the reset or clock transitions observed while the original DUT was waiting", async () => {
    const project = "mixed reset sensitivity";
    await cp(fileURLToPath(new URL("../../examples/evaluation/reset-release", import.meta.url)), join(workspace, project), { recursive: true });
    const data = (await call("check", { configPath: configuration(project) })).structuredContent;
    const wave = data.waveformAcceptance;
    assert.equal(data.validationStatus, "passed");
    assert.equal(wave.status, "ready");
    assert.deepEqual([wave.vcdCaptureCauseChecks, wave.vcdCaptureCauseCandidates, wave.vcdAmbiguousCaptures], [6, 6, 0]);
    const records = JSON.parse(await readFile(wave.captureEventsPath, "utf8"));
    assert.deepEqual(records.map(r => [r.tick, r.cause.candidates[0].edge]), [
      [3000, "negedge"], [7000, "posedge"], [12000, "posedge"], [16000, "negedge"], [20000, "posedge"], [25000, "posedge"],
    ]);
  });

  await testCase("core", "identifies each original input writer and the DUT clock process that read its inputs", async () => {
    const project = "quadrature sources";
    await cp(fileURLToPath(new URL("../../examples/evaluation/quadrature", import.meta.url)), join(workspace, project), { recursive: true });
    const options = { configPath: configuration(project) };
    const data = (await call("check", options)).structuredContent;
    const wave = data.waveformAcceptance;
    assert.equal(data.validationStatus, "passed");
    assert.equal(wave.status, "ready");
    assert.deepEqual([wave.vcdDriveChecks, wave.vcdEventChecks, wave.vcdValueChecks, wave.vcdCaptureChecks, wave.vcdCaptureValueChecks], [8, 7, 30, 8, 24]);
    const drives = JSON.parse(await readFile(wave.driveEventsPath, "utf8"));
    const captures = JSON.parse(await readFile(wave.captureEventsPath, "utf8"));
    const events = JSON.parse(await readFile(wave.eventSamplesPath, "utf8"));
    assert.deepEqual(drives.filter(d => d.tick === 30000).map(d => [d.sourceId, d.location]), [["phase_a","quadrature_tb.sv:13"],["phase_b","quadrature_tb.sv:18"]]);
    assert.deepEqual([captures[6].tick, captures[6].precedingDriveSequence, events[5].tick, events[5].drive.meaning], [32000, 7, 33000, "inputs_at_clock"]);
    const path = join(workspace, options.configPath);
    const settings = JSON.parse(await readFile(path, "utf8"));
    settings.waveformAcceptance.locations.phase.vcdSampleEvent.driveCaptureEdge.edge = "negedge";
    await writeFile(path, JSON.stringify(settings));
    const failed = (await call("check", options)).structuredContent;
    assert.equal(failed.status, "passed");
    assert.equal(failed.waveformAcceptance.status, "invalid_evidence");
    assert.equal(failed.waveformAcceptance.captureEventsPath, null);
    assert.equal(failed.waveformAcceptance.vcdCaptureChecks, 0);
    assert.ok((await stat(failed.waveformAcceptance.diagnosticVcdPath)).isFile());
  });

  await testCase("core", "routes repair through the original baseline workflow", async () => {
    const result = await call("repair", { configPath: configuration(healthy), repairFile: "counter.sv", fast: true });
    assert.equal(Boolean(result.isError), false);
    const data = result.structuredContent;
    assert.equal(data.mode, "repair");
    assert.equal(data.status, "passed");
    assert.equal(data.applied, false);
    assert.equal(data.modelCalls, 0);
    assert.deepEqual(data.candidateFiles, []);
    assert.equal(JSON.parse(await readFile(data.reportPath, "utf8")).requestedServiceTier, "priority");
    assert.match(data.inputSha256, /^[a-fA-F0-9]{64}$/);
  });

  await testCase("core", "reports ordered progress without sharing validation details", async () => {
    const notifications = [];
    const result = await client.callTool({
      name: "check",
      arguments: { configPath: configuration(holdout) },
    }, undefined, { onprogress: (progress) => notifications.push(progress) });
    assert.equal(result.structuredContent.validationStatus, "failed");
    assert.deepEqual(notifications.map(({ progress }) => progress), notifications.map((_, index) => index + 1));
    assert.ok(notifications.some(({ message }) => /independent validation/i.test(message)));
    assert.ok(notifications.some(({ message }) => /baseline/i.test(message)));
    assert.doesNotMatch(JSON.stringify(notifications), /independent reset check:|counter_validation_tb\.sv/);
  });

  await testCase("core", "pins repair to the inputs from a preceding check", async () => {
    const configPath = configuration(healthy);
    const checked = (await call("check", { configPath })).structuredContent;
    assert.match(checked.inputSha256, /^[a-fA-F0-9]{64}$/);
    const sourcePath = join(workspace, healthy, "counter.sv");
    await writeFile(sourcePath, correct + "\n// Edited after check\n");
    try {
      const stale = await call("repair", { configPath, repairFile: "counter.sv", expectedInputSha256: checked.inputSha256 });
      assert.equal(stale.isError, true);
      assert.equal(stale.structuredContent.initial, null);
      assert.equal(stale.structuredContent.modelCalls, 0);
      assert.match(stale.structuredContent.error, /Input snapshot digest mismatch/);
    } finally {
      await writeFile(sourcePath, correct);
    }
  });

  await testCase("core", "reports an independent validation failure without its private diagnostic", async () => {
    const result = await call("repair", { configPath: configuration(holdout), repairFile: "counter.sv" });
    assert.equal(Boolean(result.isError), false);
    assert.equal(result.structuredContent.status, "failed");
    assert.equal(result.structuredContent.validationStatus, "failed");
    assert.equal(result.structuredContent.stopReason, "validation_failed");
    assert.equal(result.structuredContent.modelCalls, 0);
    assert.doesNotMatch(JSON.stringify(result), /independent reset check:|counter_validation_tb\.sv/);
    assert.match(await readFile(result.structuredContent.reportPath, "utf8"), /independent reset check:/);
  });

  await testCase("core", "keeps private file diagnostics out of preparation errors", async () => {
    const configPath = configuration(holdout);
    const fullPath = join(workspace, configPath);
    const originalConfig = await readFile(fullPath);
    const config = JSON.parse(originalConfig);
    config.validation.testbenches = ["private-missing-validation.sv"];
    await writeFile(fullPath, JSON.stringify(config));
    try {
      const result = await call("check", { configPath });
      assert.equal(result.isError, true);
      assert.equal(result.structuredContent.status, "error");
      assert.equal(result.structuredContent.exitCode, 2);
      assert.doesNotMatch(JSON.stringify(result), /private-missing-validation/);
      assert.ok(result.structuredContent.reportPath);
      assert.match(await readFile(result.structuredContent.reportPath, "utf8"), /private-missing-validation/);
    } finally {
      await writeFile(fullPath, originalConfig);
    }
  });

  await testCase("core", "preserves the requested path for a linked configuration", async () => {
    let linkedConfig;
    if (process.platform === "win32") {
      const linkedProject = join(workspace, "linked project");
      await symlink(join(workspace, broken), linkedProject, "junction");
      linkedConfig = join(linkedProject, "rtlcheck.json");
    } else {
      linkedConfig = join(workspace, broken, "linked-config.json");
      await symlink(join(workspace, configuration(healthy)), linkedConfig, "file");
    }
    const result = await call("check", { configPath: linkedConfig });
    assert.equal(result.structuredContent.status, "failed");
    assert.equal(result.structuredContent.configPath, linkedConfig);
    assert.match(result.structuredContent.initial.firstError.message, /expected=1 actual=2/);
  });

  await testCase("core", "distinguishes a checker error from a failed design", async () => {
    const result = await call("check", {
      configPath: configuration(healthy),
      expectedInputSha256: "0".repeat(64),
    });
    assert.equal(result.isError, true);
    assert.equal(result.structuredContent.status, "error");
    assert.equal(result.structuredContent.exitCode, 2);
    assert.match(result.structuredContent.error, /Input snapshot digest mismatch/);
    assert.equal(result.structuredContent.initial, null);
  });

  await testCase("core", "rejects outside paths and conflicting repair options before launch", async () => {
    for (const [name, args, reason] of [
      ["check", { configPath: "../external.json" }, /workspace/],
      ["check", { configPath: configuration(healthy), outDir: "../outside" }, /workspace/],
      ["repair", { configPath: configuration(healthy), previewReport: "preview.json" }, /apply/],
      ["repair", { configPath: configuration(healthy), previewReport: "preview.json", apply: true, maxAttempts: 1 }, /model options/],
      ["repair", { configPath: configuration(healthy), previewReport: "preview.json", apply: true, fast: true }, /model options/],
    ]) {
      const result = await call(name, args);
      assert.equal(result.isError, true);
      assert.match(result.content[0].text, reason);
      assert.equal(result.structuredContent.exitCode, null);
    }
    const invalid = await call("check", { configPath: configuration(healthy), apply: true });
    assert.equal(invalid.isError, true);
  });

  await testCase("core", "cancels active checks and writeback while preserving their reports", async (cancellationTest) => {
    const project = join(workspace, "cancel project");
    await cp(fixture, project, { recursive: true });
    await writeFile(join(project, "counter_tb.sv"), [
      "module counter_tb;",
      "integer marker;",
      "initial begin",
      '  marker = $fopen("mcp-running.marker", "w");',
      '  $fdisplay(marker, "running");',
      "  $fclose(marker);",
      "  forever #1;",
      "end",
      "endmodule",
    ].join("\n"));
    const configPath = join(project, "rtlcheck.json");
    const digest = await call("check", { configPath, expectedInputSha256: "0".repeat(64) });
    assert.equal(digest.structuredContent.exitCode, 2);
    const preview = join(workspace, "preview used to exercise cancellation");
    const candidatePath = join(preview, "01-repair", "candidate", "counter.sv");
    const candidateFiles = [{ path: "counter.sv", candidatePath, sha256: createHash("sha256").update(correct).digest("hex") }];
    await mkdir(dirname(candidatePath), { recursive: true });
    await writeFile(candidatePath, correct);
    const previewReport = join(preview, "summary.json");
    await writeFile(previewReport, JSON.stringify({
      mode: "repair",
      status: "repaired",
      applied: false,
      configPath,
      inputSha256: digest.structuredContent.inputSha256,
      repairFiles: ["counter.sv"],
      attempts: [{ number: 1, status: "passed", check: { status: "passed" }, candidateFiles }],
      candidateFiles,
    }));
    const simulationStarted = async (outDir) => {
      const entry = await waitFor(async () => (await readdir(outDir))[0], "the active run directory");
      const run = join(outDir, entry);
      const marker = join(run, "00-initial", "work", "mcp-running.marker");
      await waitFor(async () => (await readFile(marker, "utf8")).includes("running"), "the native simulation to start");
      return run;
    };
    const completedRun = (run) => waitFor(async () => {
      const report = await readFile(join(run, "summary.json"), "utf8");
      return report.endsWith("\n") ? JSON.parse(report) : null;
    }, "the cancelled operation to finish");
    for (const [name, options] of [
      ["check", {}],
      ["repair", { repairFile: "counter.sv", previewReport, apply: true }],
    ]) {
      const outDir = join(workspace, name + " cancel result");
      const controller = new AbortController();
      const response = client.callTool({
        name,
        arguments: { configPath, outDir, timeoutSeconds: 5, ...options },
      }, undefined, { signal: controller.signal }).then(
        (result) => ({ result }),
        (error) => ({ error }),
      );
      let run;
      let cancelledAt;
      try {
        run = await simulationStarted(outDir);
      } finally {
        cancelledAt = performance.now();
        controller.abort();
      }
      assert.ok((await response).error);
      const completed = await completedRun(run);
      const elapsedAfterCancel = Math.round(performance.now() - cancelledAt);
      cancellationTest.diagnostic(name + " wrote its cancellation report after " + elapsedAfterCancel + " ms");
      assert.ok(elapsedAfterCancel < 3200, "Stopping the active simulation took " + elapsedAfterCancel + " ms");
      assert.equal(completed.status, "error");
      assert.match(completed.error, /cancelled before publication/);
      assert.equal(completed.stopReason, "cancelled");
      assert.equal(completed.applied, false);
      assert.equal(await readFile(join(project, "counter.sv"), "utf8"), original);
    }
    await client.ping();

    await cancellationTest.test("cancels wire request IDs 0 and empty string", async () => {
      const wire = new StdioClientTransport({ command: process.execPath, args: [server, "--workspace", workspace], env: process.env, stderr: "pipe" });
      const messages = [];
      wire.onmessage = (message) => messages.push(message);
      await wire.start();
      try {
        const send = (message) => wire.send({ jsonrpc: "2.0", ...message });
        await send({
          id: 20,
          method: "initialize",
          params: { protocolVersion: LATEST_PROTOCOL_VERSION, capabilities: {}, clientInfo: { name: "wire-id-test", version: "1.0.0" } },
        });
        await waitFor(async () => messages.find((message) => message.id === 20 && message.result), "MCP initialize response");
        await send({ method: "notifications/initialized" });
        for (const [id, label] of [[0, "numeric zero"], ["", "empty string"]]) {
          const outDir = join(workspace, label + " cancellation report");
          await send({ id, method: "tools/call", params: { name: "check", arguments: { configPath, outDir, timeoutSeconds: 5 } } });
          const run = await simulationStarted(outDir);
          await send({ method: "notifications/cancelled", params: { requestId: id, reason: "MCP interoperability test" } });
          const report = await completedRun(run);
          assert.equal(report.stopReason, "cancelled", label + " request was not cancelled");
        }
        await send({ id: 21, method: "ping" });
        await waitFor(async () => messages.find((message) => message.id === 21 && message.result), "MCP ping response");
        assert.ok(messages.every(({ id }) => id !== 0 && id !== ""));
      } finally {
        await wire.close();
      }
    });
  });
});
