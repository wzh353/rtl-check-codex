import { spawn } from "node:child_process";
import { randomUUID } from "node:crypto";
import { writeFileSync } from "node:fs";
import { lstat, realpath, stat, unlink } from "node:fs/promises";
import { tmpdir } from "node:os";
import { dirname, isAbsolute, join, relative, resolve, sep } from "node:path";
import { createInterface } from "node:readline";
import { fileURLToPath } from "node:url";
import { parseArgs } from "node:util";
import { McpServer } from "@modelcontextprotocol/sdk/server/mcp.js";
import { StdioServerTransport } from "@modelcontextprotocol/sdk/server/stdio.js";
import { z } from "zod";
import { resolvePowerShell } from "./powershell.mjs";

const checker = fileURLToPath(new URL("../rtl-check.ps1", import.meta.url));
const defaultWorkspace = fileURLToPath(new URL("../../", import.meta.url));
const { values } = parseArgs({
  options: { workspace: { type: "string" }, pwsh: { type: "string" } },
});
const workspace = await realpath(resolve(values.workspace ?? defaultWorkspace));
if (!(await stat(workspace)).isDirectory()) throw new Error("The MCP workspace must be a directory.");
let pwsh;

const pathValue = z.string().refine((value) => /\S/.test(value) && !value.includes("\0"), "Expected a file path");
const timeout = z.number().int().min(1).max(3600);
const sha256 = z.string().regex(/^[0-9A-Fa-f]{64}$/);
const count = z.number().int().nonnegative();
const stallRun = z.object({
  edges: z.number().int().positive(), fromTick: count, lastTick: count, endTick: count.nullable(),
  ending: z.enum(["transfer", "reset", "cancelled", "withdrawn", "uncertain", "windowEnd"]),
  violations: count, indeterminate: count,
});
const commonInputs = {
  configPath: pathValue.describe("Project configuration JSON. Relative paths start at the configured workspace."),
  outDir: pathValue.optional().describe("Output directory in the workspace. Defaults to .rtlcheck beside the configuration."),
  timeoutSeconds: timeout.optional().describe("EDA time limit passed to rtl-check. Default: 15 seconds."),
  expectedInputSha256: sha256.optional().describe("Require the same project input snapshot SHA-256 before running EDA."),
};
const repairInputs = {
  ...commonInputs,
  repairFile: pathValue.optional().describe("One RTL source path relative to the configuration directory. Defaults to repairFiles in the configuration."),
  apply: z.boolean().default(false).describe("Explicitly authorize writing verified RTL files back to the project."),
  previewReport: pathValue.optional().describe("Saved repair summary.json in the workspace. Requires apply: true. Rechecks and applies the exact saved candidate without calling Codex."),
  maxAttempts: z.number().int().min(1).max(10).optional().describe("Maximum Codex repair rounds. Default: 3."),
  codexTimeoutSeconds: timeout.optional().describe("Time limit for each Codex call. Default: 240 seconds."),
  model: z.string().regex(/^[^\s\0-][^\r\n\0]*$/).optional().describe("Optional Codex model override."),
  fast: z.boolean().optional().describe("Request the priority service tier for Codex repair calls."),
};

const nullableText = z.string().nullable();
const replayTraceSummary = z.object({
  id: z.string(), kind: z.string(), step: z.number().int().positive(), status: z.string(),
  reason: nullableText, diagnostic: nullableText,
  executionId: nullableText, witnessSource: z.enum(["original","earliest","induction_base"]).optional(),
  endpoint: z.object({ enable: z.string(), condition: z.string(), event: z.string(),
    samplePhase: z.literal("before_edge").optional(), inputStep: z.number().int().positive().optional(),
    clockEdges: z.array(z.object({ signal: z.string(), edge: z.enum(["posedge","negedge"]), timePs: count })).optional() }).nullable(),
  signedSample: z.object({ step: z.number().int().positive(), timePs: z.number().int().nonnegative(),
    signedDecimal: z.record(z.string(), nullableText).optional(), signedDecimalOmittedCount: z.number().int().nonnegative().optional() }).optional(),
  firstUnknownTargetStep: z.number().int().positive().nullable(),
  symbolicValueChecks: count.optional(),
  firstUnknownSymbolicInput: z.object({ step: z.number().int().positive(), timePs: count.optional(),
    name: z.string(), witnessSignal: z.string(), solver: nullableText, actual: z.string().optional() }).optional(),
  outputGuardChecks: z.object({ active: count, inactive: count, mismatch: count, unknown: count,
    inactiveBits: count, activeUnknownBits: count }).optional(),
  firstUnknownGuard: z.object({ step: z.number().int().positive(), timePs: count, guard: z.string(),
    solver: z.enum(["0","1","x","z"]), actual: z.enum(["0","1","x","z"]) }).optional(),
  outputMaskChecks: z.object({ activeLanes: count, inactiveLanes: count, mismatchLanes: count,
    unknownLanes: count, inactiveBits: count, activeUnknownBits: count }).optional(),
  firstUnknownMask: z.object({ step: z.number().int().positive(), timePs: count, port: z.string(),
    mask: z.string(), lane: count, maskBit: z.number().int(),
    solver: z.enum(["0","1","x","z"]), actual: z.enum(["0","1","x","z"]) }).optional(),
  observationsPath: nullableText, vcdPath: nullableText, gtkwPath: nullableText, openCommand: nullableText.optional(),
  vcdClockEdgeChecks: count.optional(),
  vcdGlobalClockEdgeChecks: count.optional(),
});
const parameterSample = z.object({ bits: z.string().regex(/^[01xz]+$/), description: z.string() });
function portTimingEvidence(bound) {
  const scope = z.object({ clock: z.string(), port: z.string(), corner: z.enum(["slow", "fast"]), bound, limitNs: z.number() });
  return z.object({
    status: z.string(), reason: nullableText, reportPath: nullableText, reportSha256: nullableText,
    checked: count, violations: count, missing: count,
    firstViolation: scope.extend({
      clockEdge: z.enum(["rising", "falling"]), actualNs: z.number(), line: z.number().int().positive(),
      passed: z.literal(false),
    }).nullable(),
    firstMissing: scope.nullable(),
  });
}
const timingEdge = z.enum(["rising", "falling"]);
const outputBusSkewScope = z.object({ id: z.string(), clock: z.string(), clockEdge: timingEdge });
const pangoSkew = outputBusSkewScope.extend({ corner: z.enum(["slow", "fast"]) });
const gowinSkew = outputBusSkewScope.extend({ basis: z.literal("setup_hold_envelope") });
const ioSlackScope = z.object({
  direction: z.enum(["input", "output"]), port: z.string(), referenceClock: z.string(), referenceEdge: timingEdge,
  type: z.enum(["setup", "hold"]), minimumNs: z.number(),
});
const ioSlackEvidence = z.object({
  status: z.string(), reason: nullableText, reportPath: nullableText, reportSha256: sha256.nullable(),
  netlistPath: nullableText, netlistSha256: sha256.nullable(), checked: count, violations: count, missing: count,
  firstViolation: ioSlackScope.extend({
    pad: z.string(), from: z.string(), to: z.string(), pathNumber: z.number().int().positive(),
    line: z.number().int().positive(), detailLine: z.number().int().positive(), constraintLine: z.number().int().positive(),
    delayModel: z.string(), slackNs: z.number(), arrivalNs: z.number(), requiredNs: z.number(), constraintDelayNs: z.number(),
    launchClock: z.string(), launchEdge: timingEdge.nullable(), captureClock: z.string(), captureEdge: timingEdge.nullable(),
    passed: z.literal(false),
  }).nullable(),
  firstMissing: ioSlackScope.extend({ reason: z.string() }).nullable(),
});
const outputArrival = z.object({ port: z.string(), actualNs: z.number(), line: z.number().int().positive() });
const gowinOutputArrival = outputArrival.extend({
  pad: z.string(), launchNs: z.number(), arrivalNs: z.number(), analysis: z.enum(["setup", "hold"]), delayModel: z.string(),
  pathNumber: z.number().int().positive(), launchLine: z.number().int().positive(), arrivalLine: z.number().int().positive(),
  constraintLine: z.number().int().positive(), constraintDelayNs: z.number(), captureClock: z.string(), captureEdge: timingEdge.nullable(),
});
const skewTotals = { limitNs: z.number(), actualNs: z.number() };
const missingSkewRows = { port: z.string(), reason: z.string(), minRows: count, maxRows: count };
const sdfSelection = z.enum(["minimum", "typical", "maximum"]);
const sdfGapCounts = z.object({ paths: count, checks: count, transitions: count });
const sdfCoverage = z.object({
  status: z.string(), path: z.string(), reportSha256: sha256.nullable(), counts: sdfGapCounts.nullable(),
  violations: count, diagnostic: nullableText,
  firstViolation: z.object({ reason: z.string(), message: z.string() }).optional(),
  requiredHold: z.array(z.object({
    instance: z.string(), data: z.string(), clock: z.string(), status: z.string(), timescale: nullableText,
    line: z.number().int().positive().nullable(), value: nullableText, gapLines: z.array(z.number().int().positive()),
  })).optional(),
});
const zeroedTimingLimit = z.object({
  code: z.literal("vsim-3004"), log: z.string(), logLine: count, instance: z.string(), text: z.string(),
  modelFile: z.string(), modelLine: count,
});
const timingViolation = z.object({
  log: z.string(), logLine: count, severity: z.string(), code: nullableText, check: z.string(), arguments: z.string(),
  modelFile: nullableText, modelLine: count.nullable(), text: z.string(), textHash: sha256, instance: z.string(),
  simulationTime: z.number(), simulationTimeUnit: z.string(), timeFs: z.number(),
  edges: z.array(z.object({ event: z.string(), time: z.number(), unit: z.string() })).optional(),
  intervalFs: z.number().optional(), limitFs: z.number().optional(),
});
const sdfRuntime = z.object({
  status: z.string(), path: z.string(), counts: z.object({ violations: count, zeroedLimits: count.nullable() }).nullable(),
  diagnostic: nullableText, firstViolation: timingViolation.nullable(), firstZeroedLimit: zeroedTimingLimit.nullable(),
  primaryError: timingViolation.nullable(),
});
const nativeTimingPins = z.object({
  captured: z.array(z.string()), missing: z.array(z.string()), ambiguous: z.array(z.string()).optional(),
});
const timingWaveEdge = z.object({
  event: z.string(), signal: nullableText, time: z.number(), unit: z.string(), tick: count.nullable(),
  before: nullableText, after: nullableText, transition: z.enum(["posedge", "negedge", "change"]).nullable(),
});
const timingWaveEdges = z.object({
  status: z.enum(["matched", "unavailable"]), instance: z.string(), log: z.string(), logLine: count,
  intervalFs: z.number(), limitFs: z.number(), clock: timingWaveEdge, data: timingWaveEdge,
});
const netlistBinding = z.object({ instance: z.string(), module: z.string(), source: z.string(), method: z.string() });
const sdfRun = z.object({
  status: z.string(), reason: nullableText, netlistPath: nullableText, case: z.string().optional(),
  binding: netlistBinding.nullable(), testInputSha256: sha256.optional(),
  simulationParameters: z.object({
    top: z.string(), engine: z.string(), defines: z.array(z.string()), plusArgs: z.array(z.string()),
    elaborationArguments: z.array(z.string()), passMarker: z.string(),
  }).optional(),
  sdfStatus: nullableText, sdfPath: nullableText, sdfSha256: sha256.nullable(), sdfLog: nullableText,
  sdfCoverage: sdfCoverage.optional(), sdfRuntime: sdfRuntime.optional(),
  vcdPath: nullableText, gtkwPath: nullableText,
  nativeSignals: nativeTimingPins.optional(), holdEdges: timingWaveEdges.optional(), setupEdges: timingWaveEdges.optional(),
  firstError: z.object({ message: nullableText, simulationTime: z.number().nullable(),
    simulationTimeUnit: nullableText, inputFile: z.string().optional(),
    line: z.number().int().positive().optional() }).nullable(),
});
const resourceCount = z.object({
  used: z.number().nonnegative(), available: count.nullable(), line: z.number().int().positive().nullable(),
  text: nullableText, source: z.enum(["pnr_report", "post_place", "fit_report"]).optional(),
  displayUnit: z.string().optional(),
});
const fittedResource = z.object({
  status: z.string(), reason: nullableText,
  reportPath: nullableText, reportSha256: sha256.nullable(), placementPath: nullableText, placementSha256: sha256.nullable(),
  summaryPath: z.string().optional(), summarySha256: sha256.optional(),
  netlistPath: nullableText, netlistSha256: sha256.nullable(), logic: resourceCount.nullable(),
  counts: z.record(z.string(), resourceCount), primitiveCounts: z.record(z.string(), resourceCount),
  byEntity: z.record(z.string(), resourceCount.extend({ lut: count.optional() })).optional(),
  placed: count,
  firstViolation: z.object({
    type: z.string(), used: z.number().nonnegative(), bound: z.enum(["min", "max"]),
    limit: z.number().nonnegative(), line: z.number().int().positive().nullable(),
    entity: z.string().optional(), metric: z.literal("physicalSites").optional(),
  }).nullable(),
});
const fittedPlacement = z.object({
  instance: z.string(), primitive: nullableText, site: z.string(), location: z.string(), text: z.string(),
  entity: z.string().optional(), line: z.number().int().positive(), netlistLine: z.number().int().positive().nullable(),
});
const fittedDsp = fittedResource.extend({
  placements: z.array(fittedPlacement.extend({
    mode: z.string().optional(), sign: z.string().optional(), useSimd: z.boolean().nullable().optional(),
    xSigned: z.boolean().nullable().optional(), ySigned: z.boolean().nullable().optional(),
  })),
});
const fittedRam = fittedResource.extend({
  physicalSites: count.nullable(),
  placements: z.array(fittedPlacement.extend({
    half: z.union([z.literal(0), z.literal(1)]).nullable(), drmUnits: z.union([z.literal(0.5), z.literal(1)]),
    dataWidthA: count.nullable(), dataWidthB: count.nullable(), ramMode: nullableText,
    writeModeA: nullableText, writeModeB: nullableText,
    outputRegisterA: z.boolean().nullable(), outputRegisterB: z.boolean().nullable(),
  })),
});
const ramInstanceValue = z.union([z.string(), count]);
const fittedRamInstances = z.object({
  status: z.enum(["passed", "failed", "error"]),
  reportPath: nullableText, reportSha256: sha256.nullable(), panelLine: count.nullable(),
  checked: count, mismatchCount: count,
  instances: z.array(z.object({
    selector: z.string(), name: z.string(), line: count, text: z.string(),
    values: z.record(z.string(), ramInstanceValue),
  })),
  mismatches: z.array(z.object({
    selector: z.string(), name: z.string(), line: count, field: z.string(), column: z.string(),
    expected: ramInstanceValue, actual: ramInstanceValue,
  })),
});
const checkSummary = z.object({
  status: z.string(),
  stage: z.string(),
  engine: nullableText,
  hardwareEngine: nullableText,
  lint: z.object({
    engine: z.literal("verilator"), status: z.string(), reason: nullableText, top: z.string(),
    warningCount: count, errorCount: count, stdout: nullableText, stderr: nullableText,
  }).optional(),
  fit: z.object({
    status: z.string(), reason: nullableText, dspBlocks: fittedDsp.optional(), ramBlocks: fittedRam.optional(),
    board: z.object({
      status: z.string(), qsf: z.string(), complete: z.boolean(), portCount: count, matchedPinCount: count,
      matchedIoStandardCount: count, mismatchCount: count, unusedQsfSettings: z.array(z.string()),
      mismatches: z.array(z.object({ kind: z.string(), port: z.string(), expected: nullableText, actual: nullableText })),
    }).optional(),
    ioPlacement: z.union([
      z.object({ status: z.literal("unavailable"), diagnostic: z.string() }),
      z.object({
        status: z.enum(["placed", "limited"]), device: z.string(), top: z.string(), revision: z.string(),
        totalPins: count, packagePins: count, pinsLine: count, noExactLocationCount: count.nullable(),
        reportPath: z.string(), reportSha256: sha256, stdoutPath: z.string(), stdoutSha256: sha256,
        summaryPath: z.string(), summarySha256: sha256,
        limits: z.array(z.object({
          kind: z.enum(["standard", "input", "output", "unplaced"]), requested: count, available: count.nullable(),
          standard: nullableText, shortfall: count, code: count, reportLine: count, stdoutLine: count,
        })),
        unplacedCount: count, trialCount: count,
        unplacedPins: z.array(z.object({ port: z.string(), standard: z.string(), code: count, reportLine: count, stdoutLine: count })),
        bankTrials: z.array(z.object({ port: z.string(), bank: z.string(), attempted: count, available: count,
          code: count, reportLine: count, stdoutLine: count })),
        bankWindows: z.array(z.object({ phase: z.enum(["before", "after"]), reportedFree: count, bankCount: count,
          reportLine: count, stdoutLine: count })),
      }),
    ]).optional(),
    ramInstances: fittedRamInstances.optional(),
  }).optional(),
  netlist: z.object({
    status: z.string(), reason: nullableText, case: nullableText, engine: nullableText, simulator: nullableText,
    sourceStage: nullableText, timingAnnotation: nullableText, libraryFamily: nullableText,
    diagnosticOnly: z.boolean().optional(),
    cornerManifest: z.object({ path: z.string(), sha256, corners: z.array(z.string()) }).optional(),
    sdfExecution: z.object({
      parallelism: z.number().int().positive(), effectiveParallelism: z.number().int().positive(), elapsedMs: count,
      runs: z.array(z.object({ name: z.string(), startMs: count, endMs: count })),
    }).optional(),
    requestedSelection: sdfSelection.optional(),
    netlistPath: nullableText, netlistSha256: sha256.nullable(),
    binding: netlistBinding.nullable(),
    parameterBinding: z.object({
      status: z.string(), method: z.string(), instance: z.string(),
      values: z.array(z.object({
        name: z.string(), rtl: parameterSample.nullable(), replay: parameterSample.nullable(),
        synthesized: z.object({ literal: z.string(), bits: nullableText, width: count.nullable(), line: count }).nullable(),
      })),
    }).optional(),
    sdf: z.object({
      status: z.string(), instance: z.string(), selection: z.string(), design: nullableText, timescale: nullableText,
      actualSelection: sdfSelection.nullable().optional(), part: z.string().optional(), process: z.string().optional(),
      temperatureC: z.number().int().optional(),
      corner: nullableText, path: nullableText, sha256: sha256.nullable(), log: nullableText, coverageReport: nullableText,
      diagnostics: z.array(z.object({ severity: z.string(), code: z.string(), text: z.string() })),
      unannotated: sdfGapCounts.optional(), coverage: sdfCoverage.optional(), runtime: sdfRuntime.optional(),
    }).optional(),
    waveform: z.object({
      status: z.string(), path: nullableText, timescale: nullableText, gtkwPath: nullableText, openCommand: nullableText,
      traceBasis: z.enum(["simulationError", "timingCheck"]).optional(),
      nativeSignals: nativeTimingPins.optional(), holdEdges: timingWaveEdges.optional(), setupEdges: timingWaveEdges.optional(),
    }).optional(),
    cornerRuns: z.array(sdfRun.extend({
      requestedCorner: z.string().min(1), actualCorner: nullableText, temperatureC: z.number().int().optional(),
    })).optional(),
    selectionRuns: z.array(sdfRun.extend({
      requestedSelection: sdfSelection, actualSelection: sdfSelection.nullable(),
    })).optional(),
  }).optional(),
  formal: z.object({
    status: z.string(), reason: nullableText, depth: z.number().int().positive(),
    elaboration: z.object({ sha256, inputSha256: sha256, top: z.string(), parameters: z.record(z.string(), z.string()),
      defines: z.array(z.string()), includeDirs: z.array(z.string()) }).optional(),
    assertions: z.number().int().nonnegative(), reachedAssertions: z.number().int().nonnegative(),
    clockedChecks: z.number().int().nonnegative().optional(), exemptUnreached: z.number().int().nonnegative().optional(),
    multiclock: z.object({ samplePhase: z.literal("after_clock_and_inputs"),
      clocks: z.array(z.object({ signal: z.string(), initialLevel: z.union([z.literal(0), z.literal(1)]) })),
      globalClockCells: z.number().int().positive().optional(),
      modelPath: nullableText, modelSha256: sha256.nullable(), logPath: nullableText }).optional(),
    asyncReset: z.object({
      status: z.string(), sampling: z.enum(["held_input_level", "held_through_clock_edges"]), registers: z.number().int().positive(),
      inputs: z.array(z.object({ port: z.string(), activeLevel: z.union([z.literal(0), z.literal(1)]),
        registers: z.number().int().positive(), bits: z.number().int().positive() })),
      modelPath: nullableText, logPath: nullableText,
    }).optional(),
    queryProgress: z.object({ logStatus: z.string(), total: z.number().int().positive(),
      completed: z.number().int().nonnegative().nullable(), active: nullableText, assumptionsFeasible: z.boolean().nullable() }).optional(),
    induction: z.object({ outcome: z.string(), reason: nullableText, maxDepth: z.number().int().positive(),
      boundedThroughStep: z.number().int().positive().nullable(), baseThroughStep: z.number().int().positive().nullable(),
      feasibleThroughStep: z.number().int().positive().nullable(), provedDepth: z.number().int().positive().nullable(),
      failedBaseStep: z.number().int().positive().nullable(), stepSamplesPath: nullableText, modelSha256: sha256.nullable() }).optional(),
    replay: z.object({
      status: z.string(), engine: z.string(), traces: z.number().int().nonnegative(), reproduced: z.number().int().nonnegative(),
      elaborationSha256: sha256.optional(),
      reason: nullableText, diagnostic: nullableText,
      samplePhase: z.literal("after_clock_and_inputs").optional(),
      globalClock: z.object({
        stateCells: z.number().int().positive(), samplePhase: z.literal("before_physical_edges"), signal: z.string(),
      }).optional(),
      symbolicInputs: z.array(z.object({
        name: z.string(), kind: z.enum(["anyconst", "anyseq"]), source: z.string(), witnessSignal: z.string(), vcdSignal: z.string(),
        width: z.number().int().positive(), signed: z.boolean(), msbIndex: z.number().int(), lsbIndex: z.number().int(),
      })).optional(),
      initializerPreparation: z.object({
        status: z.string(), reason: nullableText, selectedCells: z.number().int().nonnegative().nullable(), diagnosticPath: nullableText,
      }).nullable(),
      nativeRuns: z.number().int().nonnegative().optional(), reusedTraces: z.number().int().nonnegative().optional(),
      outputGuards: z.record(z.string(), z.string()).optional(),
      outputMasks: z.record(z.string(), z.object({ mask: z.string(), bitsPerLane: z.number().int().positive() })).optional(),
      first: replayTraceSummary.nullable(),
      firstIssue: replayTraceSummary.nullable(),
    }).optional(),
    covers: z.number().int().nonnegative(), reachedCovers: z.number().int().nonnegative(),
    missingRequiredCovers: z.array(z.string()), coverOnly: z.boolean(),
    earliestCoverSearch: z.object({
      status: z.string(), covers: z.array(z.object({
        id: z.string(), status: z.string(), step: z.number().int().positive().nullable(),
        provedThroughStep: z.number().int().nonnegative().nullable(), stepsPath: nullableText, proofLog: nullableText,
      })),
    }).optional(),
    witness: z.object({ id: z.string(), step: z.number().int().positive(), vcdPath: z.string(), stepsPath: z.string() }).nullable(),
  }).optional(),
  cdc: z.object({
    status: z.string(), reason: nullableText, top: nullableText, evidencePath: nullableText, netlistPath: nullableText,
    checkedChains: z.number().int().nonnegative(), failingChain: nullableText,
    checkedResetChains: z.number().int().nonnegative().optional(), resetNetlistPath: nullableText.optional(),
  }).optional(),
  timing: z.object({
    status: z.string(),
    reason: nullableText,
    worstSetupSlackNs: z.number().nullable(),
    worstHoldSlackNs: z.number().nullable(),
    resetPaths: z.object({
      status: z.string(), reason: z.string(), expected: count, timed: count,
      worstRecoverySlackNs: z.number().nullable(), worstRemovalSlackNs: z.number().nullable(),
      reportPath: nullableText, reportSha256: sha256.nullable(), registersPath: nullableText, registersSha256: sha256.nullable(),
      firstFailure: z.object({
        id: z.string(), from: z.string(), to: z.string(), clock: z.string(), corner: z.string(),
        check: z.enum(["recovery", "removal"]), kind: z.string(), reason: z.string(),
        slackNs: z.number().nullable(), requiredSlackNs: z.number(),
        relationshipNs: z.number().nullable(), relationshipLimitNs: z.number(),
          missingEndpoints: z.array(z.string()), capturePin: nullableText, reportPath: nullableText,
        timedReportPath: nullableText, excludedReportPath: nullableText,
        timedSha256: sha256.nullable(), excludedSha256: sha256.nullable(),
      }).nullable(),
    }).optional(),
    ioSlack: ioSlackEvidence.optional(),
    clockToOutput: portTimingEvidence(z.enum(["min", "max"])).optional(),
    inputSetupHold: portTimingEvidence(z.enum(["setup", "hold"])).optional(),
    outputBusSkew: z.object({
      status: z.string(), reason: nullableText, reportPath: nullableText, reportSha256: nullableText,
      basis: z.literal("setup_hold_envelope").optional(), netlistPath: nullableText.optional(), netlistSha256: sha256.nullable().optional(),
      checked: count, violations: count, missing: count,
      firstViolation: z.union([
        pangoSkew.extend({ ...skewTotals, earliest: outputArrival, latest: outputArrival }),
        gowinSkew.extend({ ...skewTotals, earliest: gowinOutputArrival, latest: gowinOutputArrival }),
      ]).nullable(),
      firstMissing: z.union([pangoSkew.extend(missingSkewRows), gowinSkew.extend(missingSkewRows)]).nullable(),
    }).optional(),
  }).nullable(),
  failedRegression: nullableText,
  firstError: z.object({
    inputFile: nullableText,
    line: z.number().int().nullable(),
    column: z.number().int().optional(),
    code: z.union([z.string(), z.number()]).nullable(),
    message: nullableText,
    simulationTime: z.number().optional(),
    simulationTimeUnit: z.string().optional(),
    simulationTimescale: z.string().optional(),
    compilerHint: z.object({ category: z.string(), inspection: z.string() }).nullable(),
  }).nullable(),
  diagnostic: nullableText,
  waveformPath: nullableText,
});
const resultSchema = z.object({
  mode: z.enum(["check", "repair", "apply"]),
  status: z.enum(["passed", "repaired", "failed", "unresolved", "error"]),
  exitCode: z.number().int().nullable(),
  configPath: nullableText,
  runDirectory: nullableText,
  reportPath: nullableText,
  stage: nullableText,
  initial: checkSummary.nullable(),
  validationStatus: nullableText,
  waveformAcceptance: z.object({
    status: z.string(),
    case: z.string(),
    engine: nullableText.optional(),
    diagnostic: nullableText,
    sampleCount: z.number().int().nonnegative(),
    maskedExpectedValues: z.number().int().nonnegative().optional(),
    unspecifiedExpectedBits: z.number().int().nonnegative().optional(),
    verifyVcd: z.boolean().optional(),
    vcdValueChecks: z.number().int().nonnegative().optional(),
    vcdEdgeChecks: z.number().int().nonnegative().optional(),
    handshakeLedgerPath: nullableText.optional(),
    grayCrossingLedgerPath: nullableText.optional(),
    grayCrossingSummaries: z.array(z.object({
      id: z.string(), status: z.enum(["matched", "mismatch", "inconclusive"]),
      sourceEdges: count, destinationEdges: count, coincidentEdges: count, accepted: count, blocked: count,
      wraps: count, resets: count, resetsBetweenEdges: count, skippedSamples: count, multiBitSamples: count,
      mismatchTicks: count, unknownTicks: count,
    })).nullable().optional(),
    orderedPipelineLedgerPath: nullableText.optional(),
    orderedPipelineCounts: z.object({
      inputTransfers: count, outputTransfers: count, delivered: count, discardedOnReset: count, pendingAtEnd: count,
      unresolvedInputs: count, unpairedOutputs: count, peakInFlight: count, stalledCycles: count,
    }).nullable().optional(),
    divisionSummary: z.object({
      status: z.enum(["matched", "mismatch", "inconclusive"]), width: count, delivered: count,
      matched: count, mismatched: count, indeterminate: count, divideByZero: count, signedOverflow: count,
      truncatedIdentityOnly: count, holdViolations: count, holdIndeterminate: count, discardedOnReset: count,
      pendingAtEnd: count, gaps: count,
    }).nullable().optional(),
    phaseVectorSummary: z.object({
      status: z.enum(["matched", "mismatch", "inconclusive"]), inputWidth: count, phaseWidth: count, delivered: count,
      matched: count, mismatched: count, indeterminate: count, wrapped: count, zeroVectors: count,
      maxAbsErrorCodes: count.nullable(), discardedOnReset: count, pendingAtEnd: count, gaps: count,
    }).nullable().optional(),
    fifoSummary: z.object({
      status: z.enum(["matched", "mismatch", "inconclusive"]), depth: count, checkedHeads: count,
      matchedHeads: count, matchedTransfers: count, fullReplacements: count, stalledFullEdges: count,
      discardedOnReset: count, mismatchEdges: count, unknownEdges: count,
    }).nullable().optional(),
    axisStreamLedgerPath: nullableText.optional(),
    axisStreamCounts: z.object({
      inputTransfers: count, outputTransfers: count, inputBytes: count, outputBytes: count,
      inputEnds: count, outputEnds: count, inputEmptyEnds: count, outputEmptyEnds: count,
      matchedBytes: count, matchedEnds: count, mismatched: count, unexpected: count,
      discardedOnReset: count, pendingAtEnd: count, unpairedInputTransfers: count,
      unpairedOutputTransfers: count, indeterminateEdges: count,
    }).nullable().optional(),
    signedSignals: z.array(z.string()).optional(),
    handshakeHolds: z.record(z.string(), z.object({
      stalledEdges: count, possibleStallEdges: count, held: count, violations: count, indeterminate: count, resetAborts: count,
      runs: z.object({
        total: count, heldToTransfer: count, longest: stallRun.nullable(), longestHeldToTransfer: stallRun.nullable(),
        endings: z.object({transfer: count, reset: count, cancelled: count, withdrawn: count, uncertain: count, windowEnd: count}),
      }).optional(),
      pending: z.enum(["none","stalled","possible"]),
      firstViolation: z.object({
        fromTick: z.number().nonnegative(), tick: z.number().nonnegative(), antecedent: z.literal("stalled"),
        status: z.literal("violation"), reason: z.enum(["valid_dropped","payload_changed"]),
        changes: z.record(z.string(), z.object({ before: z.string(), after: z.string(), lanes: z.array(count).nonempty().optional() })),
        maskStates: z.record(z.string(), z.object({ mask: z.string(), before: z.string(), after: z.string(),
          comparedLanes: z.string().regex(/^[01]+$/) })).optional(),
      }).nullable(),
    })).nullable().optional(),
    i2sLedgerPath: nullableText.optional(),
    i2cLedgerPath: nullableText.optional(),
    i2cCounts: z.object({
      releases: count, captured: count, stretched: count, incomplete: count, unknownData: count, ambiguousData: count,
    }).nullable().optional(),
    spiLedgerPath: nullableText.optional(),
    uartLedgerPath: nullableText.optional(),
    uartCounts: z.object({
      frames: count, valid: count, framingErrors: count, falseStarts: count, indeterminate: count,
      interrupted: count, truncated: count, publications: count, matched: count, mismatched: count,
      unavailable: count, missingPublications: count, unpairedPublications: count,
      receiverFrames: count.optional(), receiverTimingViolations: count.optional(),
      receiverPhaseViolations: count.optional(), unpairedReceiverFrames: count.optional(),
    }).nullable().optional(),
    spiCounts: z.object({
      frames: count, words: count, partialFrames: count, interruptedFrames: count, unknownBits: count, ambiguousBits: count,
      publications: count, matched: count, mismatched: count, unavailable: count, unpairedPublications: count, pendingWords: count,
    }).nullable().optional(),
    i2sCounts: z.object({
      edges: count, words: count, left: count, right: count, unknownPayloads: count,
      lengthMismatches: count, interruptedSlots: count, resetEdges: count,
      unknownControlEdges: count, unalignedEdges: count, trailingBits: count,
      publicationChecks: count.optional(),
    }).nullable().optional(),
    xgmiiLedgerPath: nullableText.optional(),
    xgmiiCounts: z.object({
      frames: count, terminated: count, interrupted: count, matched: count, mismatch: count, indeterminate: count,
      unavailable: count, formatIssues: count, verdictsPaired: count, verdictsUnmatched: count,
    }).nullable().optional(),
    xgmiiGapCounts: z.object({
      measured: count, nonIdle: count, unavailable: count,
    }).nullable().optional(),
    ramTransactionLedgerPath: nullableText.optional(),
    ramTransactionCounts: z.object({
      writes: count, uncertainWrites: count, requests: count, responses: count, paired: count, matched: count,
      mismatched: count, unavailable: count, discarded: count, unpairedRequests: count, unpairedResponses: count,
      pendingAtEnd: count, maskedOffWrites: count.optional(), heldCaptures: count.optional(), uncertainCaptures: count.optional(),
    }).nullable().optional(),
    handshakeCounts: z.record(z.string(), z.object({
      transfers: z.number().int().nonnegative(),
      indeterminate: z.number().int().nonnegative(),
      reset: z.number().int().nonnegative(),
      noTransfer: z.number().int().nonnegative(),
    })).nullable().optional(),
    vcdEventChecks: z.number().int().nonnegative().optional(),
    vcdCompiledAssertionChecks: z.number().int().nonnegative().optional(),
    sourceProgram: z.object({
      binding: z.literal("icarus_compiled_assertion"),
      originalPath: z.string(),
      originalSha256: z.string(),
      replayPath: z.string(),
      replaySha256: z.string(),
      driveLocation: z.string(),
      checkSuccessors: z.record(z.string(), z.array(z.string())).optional(),
    }).and(z.union([
      z.object({ assertionLocation: z.string(), expectedWidth: z.number().int().positive() }),
      z.object({
        checks: z.array(z.object({
          id: z.string(),
          assertionLocation: z.string(),
          expectedWidth: z.number().int().positive(),
        })).min(2),
      }),
    ])).optional(),
    vcdModelSimAssertionChecks: z.number().int().nonnegative().optional(),
    modelsimReplayMode: z.enum(["batch", "console"]).optional(),
    sourceAssertion: z.object({
      binding: z.literal("modelsim_source_assertion"),
      driveLocation: z.string(),
      driveCompletionLocation: z.string(),
    }).and(z.union([
      z.object({
        assertionLocation: z.string(),
        actualSignals: z.array(z.string()),
        expectedOperand: z.string(),
      }),
      z.object({
        checks: z.array(z.object({
          id: z.string(),
          assertionLocation: z.string(),
          actualSignals: z.array(z.string()),
          expectedOperand: z.string(),
        })).min(2),
      }),
    ])).optional(),
    vcdSettledDifferenceSamples: z.number().int().nonnegative().optional(),
    vcdDriveChecks: z.number().int().nonnegative().optional(),
    driveEventsPath: nullableText.optional(),
    vcdCaptureChecks: z.number().int().nonnegative().optional(),
    vcdCaptureValueChecks: z.number().int().nonnegative().optional(),
    vcdCaptureCauseChecks: z.number().int().nonnegative().optional(),
    vcdCaptureCauseCandidates: z.number().int().nonnegative().optional(),
    vcdAmbiguousCaptures: z.number().int().nonnegative().optional(),
    captureEventsPath: nullableText.optional(),
    eventSamplesPath: nullableText.optional(),
    terminalSample: z.object({
      site: z.string(), sequence: z.number().int().positive(), tick: z.string(), driveTick: z.string(),
      expectedSignal: z.string(), driveTickSignal: z.string(),
    }).optional(),
    startupEventListPath: z.string().optional(),
    diagnosticVcdPath: z.string().optional(),
    rtlSha256: sha256.nullable(),
    testInputSha256: sha256.nullable(),
    timescale: nullableText,
    timeUnit: nullableText,
    randomSeeds: z.object({ status: z.string(), values: z.record(z.string(), z.string()), source: z.literal("configuration").optional() }).nullable(),
    vcdPath: nullableText,
    vcdSource: z.literal("modelsim_wlf").optional(),
    gtkwPath: nullableText,
    stimulusPath: nullableText,
    samplingLogPath: nullableText,
    openCommand: nullableText,
  }).nullable(),
  stopReason: nullableText,
  attempts: z.array(z.object({
    number: z.number().int(),
    baseRound: count.optional(),
    status: z.string(),
    codexInvoked: z.boolean(),
    codexInfo: z.object({
      requestedModel: nullableText,
      reportedModel: nullableText,
      cliVersion: nullableText,
      failureReason: z.enum(["model_unsupported", "timeout", "process_error"]).nullable(),
    }).optional(),
    check: checkSummary.nullable(),
    explanation: nullableText,
    error: nullableText,
    regressedReplay: z.object({
      case: nullableText, corner: nullableText, selection: sdfSelection.nullable(),
      instance: z.string(), reason: nullableText, testInputSha256: sha256,
    }).optional(),
    initialNetlistFailure: z.object({
      case: nullableText, instance: z.string(), rtlSha256: sha256.nullable(),
      assertion: z.object({
        inputFile: z.string(), line: z.number().int().positive(), scope: nullableText,
        simulationTime: z.number().nullable(), simulationTimeUnit: nullableText, message: nullableText,
      }),
    }).optional(),
  })),
  modelCalls: z.number().int(),
  candidateFiles: z.array(z.object({ path: z.string(), candidatePath: z.string(), sha256: sha256.nullable() })),
  applied: z.boolean(),
  previewReport: nullableText,
  inputSha256: sha256.nullable(),
  elapsedMs: z.number().int(),
  error: nullableText,
});
const exitCodes = new Map([["passed", 0], ["repaired", 0], ["failed", 1], ["unresolved", 1], ["error", 2]]);
const progressPrefix = "RTL_CHECK_PROGRESS ";
const progressMessages = new Map([
  ["prepare", "Preparing the RTL project"],
  ["baseline", "Running the baseline RTL check"],
  ["replay", "Rechecking the saved RTL preview"],
  ["regression", "Running a public regression"],
  ["pango", "Running Pango PDS hardware checks"],
  ["vivado", "Running AMD Vivado hardware checks"],
  ["gowin", "Running Gowin EDA hardware checks"],
  ["gowin-timing", "Checking Gowin post-route timing"],
  ["radiant", "Running Lattice Radiant hardware checks"],
  ["diamond", "Running Lattice Diamond hardware checks"],
  ["libero", "Running Microchip Libero SoC hardware checks"],
  ["efinity", "Running Efinix Efinity synthesis"],
  ["synthesis", "Running Quartus analysis and synthesis"],
  ["fit", "Running Quartus placement and routing"],
  ["timing", "Running TimeQuest timing analysis"],
  ["netlist", "Checking the generated functional netlist"],
  ["formal", "Running Yosys bounded formal checks"],
  ["cdc", "Checking declared clock-domain synchronizer chains"],
  ["validation", "Running independent validation"],
  ["waveform-acceptance", "Exporting the verified waveform"],
  ["model", "Asking Codex for a repair"],
  ["candidate", "Checking a repair candidate"],
  ["publish", "Publishing verified RTL files"],
  ["finished", "RTL operation finished"],
]);

// SDK 1.32.2 ignores falsy cancellation IDs. Translate these two valid IDs inside the SDK only.
class RtlStdioTransport extends StdioServerTransport {
  #sdkIds = new Map([[0, randomUUID()], ["", randomUUID()]]);
  #wireIds = new Map([...this.#sdkIds].map(([wire, sdk]) => [sdk, wire]));

  async start() {
    const receive = this.onmessage;
    this.onmessage = (message, extra) => {
      const requestId = this.#sdkIds.get(message.id);
      if ("method" in message && requestId !== undefined) {
        message = { ...message, id: requestId };
      } else if (message.method === "notifications/cancelled") {
        const cancellationId = this.#sdkIds.get(message.params?.requestId);
        if (cancellationId !== undefined) message = { ...message, params: { ...message.params, requestId: cancellationId } };
      }
      receive?.(message, extra);
    };
    await super.start();
  }

  send(message, options) {
    const wireId = this.#wireIds.get(message.id);
    return super.send(wireId !== undefined && !("method" in message) ? { ...message, id: wireId } : message, options);
  }
}

function requireWorkspacePath(path, label) {
  const location = relative(workspace, path);
  if (isAbsolute(location) || location === ".." || location.startsWith(".." + sep)) {
    throw new Error(label + " must be inside the MCP workspace.");
  }
  return path;
}

async function projectFile(path, label) {
  const requested = requireWorkspacePath(resolve(workspace, path), label);
  requireWorkspacePath(await realpath(dirname(requested)), label);
  const actual = requireWorkspacePath(await realpath(requested), label);
  if (!(await stat(actual)).isFile()) throw new Error(label + " must name a file.");
  return requested;
}

async function outputDirectory(path) {
  const requested = requireWorkspacePath(resolve(workspace, path), "outDir");
  let ancestor = requested;
  for (;;) {
    const info = await lstat(ancestor).catch((error) => {
      if (error.code === "ENOENT") return null;
      throw error;
    });
    if (info) {
      const actual = requireWorkspacePath(await realpath(ancestor), "outDir");
      if (!(await stat(actual)).isDirectory()) throw new Error("outDir must name a directory.");
      return resolve(actual, relative(ancestor, requested));
    }
    // The existing workspace root was resolved during startup.
    if (ancestor === workspace) throw new Error("The MCP workspace is no longer available.");
    ancestor = dirname(ancestor);
  }
}

async function runChecker(args, signal, onProgress) {
  signal.throwIfAborted();
  pwsh ??= await resolvePowerShell(values.pwsh);
  signal.throwIfAborted();
  const cancellationFile = join(tmpdir(), "rtl-mcp-cancel-" + randomUUID());
  const child = spawn(pwsh, args, {
    cwd: workspace,
    env: { ...process.env, RTL_CHECK_CANCEL_FILE: cancellationFile, RTL_CHECK_MCP_PROGRESS: onProgress ? "1" : "" },
    shell: false,
    windowsHide: true,
    detached: process.platform !== "win32",
    stdio: ["ignore", "pipe", "pipe"],
  });
  let cancellationRequested = false;
  const cancel = () => {
    // The worker stops the current child and keeps its report and cleanup path.
    try {
      writeFileSync(cancellationFile, "", { flag: "wx" });
      cancellationRequested = true;
    } catch (error) {
      console.error("Could not signal RTL cancellation: " + error.message);
    }
  };
  signal.addEventListener("abort", cancel, { once: true });
  const output = [];
  let bytes = 0;
  let stderr = "";
  const limit = 32 * 1024 * 1024;
  child.stdout.on("data", (chunk) => {
    bytes += chunk.length;
    if (bytes <= limit) output.push(chunk);
  });
  const lines = createInterface({ input: child.stderr, crlfDelay: Infinity });
  lines.on("line", (line) => {
    const phase = line.startsWith(progressPrefix) ? line.slice(progressPrefix.length) : null;
    if (onProgress && progressMessages.has(phase)) onProgress(phase);
    else stderr = (stderr + line + "\n").slice(-4096);
  });
  try {
    const exitCode = await new Promise((done, reject) => {
      child.once("error", (error) => reject(new Error("Could not start PowerShell: " + error.message)));
      child.once("close", done);
    });
    if (bytes > limit) {
      throw Object.assign(new Error("The RTL checker report exceeds 32 MiB. See the local output directory."), { exitCode });
    }
    let report;
    try {
      report = JSON.parse(Buffer.concat(output).toString("utf8").trim());
    } catch {
      if (stderr.trim()) console.error(stderr.trim());
      throw Object.assign(new Error("The RTL checker did not return JSON. See the server log."), { exitCode });
    }
    if (report?.schemaVersion !== 1 || !exitCodes.has(report.status) || exitCodes.get(report.status) !== exitCode) {
      throw Object.assign(new Error("The RTL checker report did not match its exit code."), { exitCode });
    }
    return { exitCode, report };
  } finally {
    lines.close();
    signal.removeEventListener("abort", cancel);
    if (cancellationRequested) {
      await unlink(cancellationFile).catch((error) => {
        if (error.code !== "ENOENT") console.error("Could not remove the RTL cancellation marker: " + error.message);
      });
    }
  }
}

function progressReporter({ _meta, signal, sendNotification }) {
  const progressToken = _meta?.progressToken;
  if (progressToken === undefined) return undefined;
  let progress = 0;
  return (phase) => {
    if (signal.aborted) return;
    sendNotification({
      method: "notifications/progress",
      params: { progressToken, progress: ++progress, message: progressMessages.get(phase) },
    }).catch((error) => {
      if (!signal.aborted) console.error("Could not send RTL progress: " + error.message);
    });
  };
}

function excerpt(text, limit = 1600) {
  if (typeof text !== "string") return null;
  return text.length > limit ? text.slice(0, limit) + " …" : text;
}

function summarizeReplayTrace(trace) {
  if (!trace) return null;
  return {
    id: trace.id, kind: trace.kind, step: trace.step, status: trace.status,
    reason: trace.reason ?? null, diagnostic: excerpt(trace.diagnostic, 400),
    executionId: trace.executionId ?? null, witnessSource: trace.witnessSource,
    endpoint: trace.endpoint ?? null, signedSample: trace.signedSample,
    firstUnknownTargetStep: trace.firstUnknownTarget?.step ?? null,
    symbolicValueChecks: trace.symbolicValueChecks,
    firstUnknownSymbolicInput: trace.firstUnknownSymbolicInput,
    outputGuardChecks: trace.outputGuardChecks,
    firstUnknownGuard: trace.firstUnknownGuard ?? undefined,
    outputMaskChecks: trace.outputMaskChecks,
    firstUnknownMask: trace.firstUnknownMask ?? undefined,
    observationsPath: trace.observationsPath ?? null, vcdPath: trace.vcdPath ?? null,
    gtkwPath: trace.gtkwPath ?? null, openCommand: trace.openCommand ?? null,
    vcdClockEdgeChecks: trace.vcdClockEdgeChecks,
    vcdGlobalClockEdgeChecks: trace.vcdGlobalClockEdgeChecks,
  };
}

function summarizeSdfRun(run) {
  const simulation = run.simulationParameters;
  return {
    status: run.status, reason: run.reason ?? null, netlistPath: run.netlistPath ?? null, case: run.case ?? undefined,
    binding: run.binding ?? null, testInputSha256: run.testInputSha256 ?? undefined,
    simulationParameters: simulation ? {
      top: simulation.top, engine: simulation.engine, defines: simulation.defines, plusArgs: simulation.plusArgs,
      passMarker: simulation.passMarker,
      elaborationArguments: (run.check?.simulate?.arguments ?? run.check?.elaborate?.arguments ?? [])
        .filter(argument => argument.startsWith("-g/")),
    } : undefined,
    sdfStatus: run.sdf?.status ?? null, sdfPath: run.sdf?.path ?? null,
    sdfSha256: run.sdf?.sha256 ?? null, sdfLog: run.sdf?.log ?? null, sdfCoverage: run.sdf?.coverage, sdfRuntime: run.sdf?.runtime,
    vcdPath: run.waveform?.path ?? null, gtkwPath: run.waveform?.gtkwPath ?? null,
    nativeSignals: run.waveform?.nativeSignals, holdEdges: run.waveform?.holdEdges, setupEdges: run.waveform?.setupEdges,
    firstError: run.firstError ? {
      message: run.firstError.message ?? null, simulationTime: run.firstError.simulationTime ?? null,
      simulationTimeUnit: run.firstError.simulationTimeUnit ?? null,
      inputFile: run.firstError.fromTestbench ? run.firstError.inputFile ?? undefined : undefined,
      line: run.firstError.fromTestbench ? run.firstError.line ?? undefined : undefined,
    } : null,
  };
}

function summarizeFittedResource(resource, fit) {
  return {
    status: resource.status, reason: resource.reason ?? null, counts: resource.counts, primitiveCounts: resource.primitiveCounts,
    byEntity: resource.byEntity ?? undefined,
    reportPath: fit.reportPath ?? null, reportSha256: resource.reportSha256 ?? null,
    summaryPath: fit.summaryPath ?? undefined, summarySha256: resource.summarySha256 ?? undefined,
    placementPath: fit.placementPath ?? null, placementSha256: resource.placementSha256 ?? null,
    netlistPath: resource.netlistPath ?? null, netlistSha256: resource.netlistSha256 ?? null, logic: resource.logic ?? null,
    placed: resource.placements.length, placements: resource.placements.slice(0, 8), firstViolation: resource.violations[0] ?? null,
  };
}

function summarizeCheck(check) {
  if (!check) return null;
  const error = check.firstError;
  const time = error?.simulationTime;
  const simulationTime = typeof time === "number" && Math.abs(time) <= Number.MAX_SAFE_INTEGER ? time : undefined;
  const timing = check.timing;
  const portTimingSummary = evidence => evidence ? {
    status: evidence.status, reason: evidence.reason ?? null,
    reportPath: timing.reportPath ?? null, reportSha256: evidence.reportSha256 ?? null,
    checked: evidence.checks.length, violations: evidence.violations.length, missing: evidence.missing.length,
    firstViolation: evidence.violations[0] ?? null, firstMissing: evidence.missing[0] ?? null,
  } : undefined;
  const outputBusSkew = timing?.outputBusSkew;
  const reset = timing?.resetPaths;
  const ioSlack = timing?.ioSlack;
  const skewViolation = outputBusSkew?.violations[0];
  const fit = check.fit;
  const placement = fit?.ioPlacement;
  const board = check.synthesis?.engine === "quartus" ? fit?.board : undefined;
  const dsp = fit?.dspBlocks;
  const drm = check.synthesis?.engine === "pango" ? fit?.ramBlocks : undefined;
  const ramInstances = fit?.ramInstances;
  const netlist = check.netlist;
  const formal = check.formal;
  const multiclock = formal?.multiclock;
  const asyncReset = formal?.asyncReset;
  const witness = formal?.covers?.find(cover => cover.reached);
  const replay = formal?.replay;
  const initializer = replay?.initializerPreparation;
  const replayIssue = replay?.traces.find(trace => trace.status !== "reproduced" && trace.status === replay.status);
  return {
    status: check.status,
    stage: check.stage,
    engine: check.engine ?? null,
    hardwareEngine: check.synthesis?.engine ?? null,
    lint: check.lint ? {
      engine: check.lint.engine, status: check.lint.status, reason: check.lint.reason ?? null, top: check.lint.top,
      warningCount: check.lint.warningCount, errorCount: check.lint.errorCount,
      stdout: check.lint.process?.stdout ?? null, stderr: check.lint.process?.stderr ?? null,
    } : undefined,
    fit: dsp || drm || ramInstances || placement || board ? {
      status: fit.status, reason: fit.reason ?? null,
      board: board ? {
        status: board.status, qsf: board.qsf, complete: board.complete, portCount: board.portCount,
        matchedPinCount: board.matchedPinCount, matchedIoStandardCount: board.matchedIoStandardCount,
        mismatchCount: board.mismatches.length, mismatches: board.mismatches.slice(0, 16),
        unusedQsfSettings: board.unusedQsfSettings,
      } : undefined,
      ioPlacement: !placement || placement.status === "unavailable" ? placement : {
        status: placement.status, revision: placement.revision, top: placement.top, device: placement.device,
        totalPins: placement.totalPins, packagePins: placement.packagePins, pinsLine: placement.pinsLine,
        noExactLocationCount: placement.noExactLocation?.count ?? null,
        reportPath: placement.reportPath, reportSha256: placement.reportSha256,
        summaryPath: placement.summaryPath, summarySha256: placement.summarySha256,
        stdoutPath: placement.stdoutPath, stdoutSha256: placement.stdoutSha256,
        limits: placement.limits, unplacedCount: placement.unplacedPins.length, trialCount: placement.bankTrials.length,
        unplacedPins: placement.unplacedPins.slice(0, 8), bankTrials: placement.bankTrials.slice(0, 12),
        bankWindows: placement.bankWindows.map(({ phase, reportedFree, banks, reportLine, stdoutLine }) =>
          ({ phase, reportedFree, bankCount: banks.length, reportLine, stdoutLine })),
      },
      dspBlocks: dsp ? summarizeFittedResource(dsp, fit) : undefined,
      ramBlocks: drm ? { ...summarizeFittedResource(drm, fit), physicalSites: drm.physicalSites ?? null } : undefined,
      ramInstances: ramInstances ? {
        status: ramInstances.status, reportPath: fit.reportPath ?? null,
        reportSha256: ramInstances.reportSha256 ?? null, panelLine: ramInstances.panelLine ?? null,
        checked: ramInstances.instances.length, mismatchCount: ramInstances.mismatches.length,
        instances: ramInstances.instances.slice(0, 8), mismatches: ramInstances.mismatches.slice(0, 8),
      } : undefined,
    } : undefined,
    netlist: netlist ? {
      status: netlist.status, reason: netlist.reason ?? null, case: netlist.case ?? null,
      engine: netlist.engine ?? check.synthesis?.engine ?? null, simulator: netlist.check?.engine ?? null,
      sourceStage: netlist.sourceStage ?? null, timingAnnotation: netlist.timingAnnotation ?? null,
      diagnosticOnly: netlist.diagnosticOnly ?? undefined,
      cornerManifest: netlist.cornerManifest ?? undefined,
      sdfExecution: netlist.sdfExecution ?? undefined,
      requestedSelection: netlist.requestedSelection ?? undefined,
      libraryFamily: netlist.libraryFamily ?? null, netlistPath: netlist.netlistPath ?? null,
      netlistSha256: netlist.netlistSha256 ?? null, binding: netlist.binding ?? null,
      parameterBinding: netlist.parameterBinding ?? undefined,
      sdf: netlist.sdf ?? undefined,
      waveform: netlist.waveform ? { status: netlist.waveform.status, path: netlist.waveform.path,
        timescale: netlist.waveform.timescale, gtkwPath: netlist.waveform.gtkwPath, openCommand: netlist.waveform.openCommand,
        traceBasis: netlist.waveform.traceBasis, nativeSignals: netlist.waveform.nativeSignals,
        holdEdges: netlist.waveform.holdEdges, setupEdges: netlist.waveform.setupEdges } : undefined,
      cornerRuns: netlist.cornerRuns?.map(run => ({
        ...summarizeSdfRun(run),
        requestedCorner: run.requestedCorner, actualCorner: run.sdf?.corner ?? null,
        temperatureC: run.sdf?.temperatureC,
      })),
      selectionRuns: netlist.selectionRuns?.map(run => ({
        ...summarizeSdfRun(run),
        requestedSelection: run.requestedSelection, actualSelection: run.sdf?.actualSelection ?? null,
      })),
    } : undefined,
    formal: formal ? {
      elaboration: formal.elaboration ? { sha256: formal.elaboration.sha256, inputSha256: formal.elaboration.inputSha256,
        top: formal.elaboration.top, parameters: formal.elaboration.parameters, defines: formal.elaboration.defines,
        includeDirs: formal.elaboration.includeDirs } : undefined,
      status: formal.status, reason: formal.reason ?? null, depth: formal.depth,
      assertions: formal.properties?.length ?? 0, reachedAssertions: formal.reachedCount ?? 0,
      clockedChecks: formal.clockedChecks?.sites.length,
      multiclock: multiclock ? { samplePhase: multiclock.samplePhase, clocks: multiclock.clocks,
        globalClockCells: multiclock.globalClockCells,
        modelPath: multiclock.modelPath ?? null, modelSha256: multiclock.modelSha256 ?? null, logPath: multiclock.process?.stdout ?? null } : undefined,
      asyncReset: asyncReset ? { status: asyncReset.status, sampling: asyncReset.sampling, registers: asyncReset.registers,
        inputs: asyncReset.inputs, modelPath: asyncReset.sampledModel ?? null, logPath: asyncReset.process?.stdout ?? null } : undefined,
      exemptUnreached: formal.reachabilityExemptions?.filter(entry => entry.applied).length,
      queryProgress: formal.queryProgress ? { logStatus: formal.queryProgress.logStatus, total: formal.queryProgress.total,
        completed: formal.queryProgress.completed, active: formal.queryProgress.active, assumptionsFeasible: formal.assumptionsFeasible ?? null } : undefined,
      induction: formal.induction ? { outcome: formal.induction.outcome, reason: formal.induction.reason ?? null,
        maxDepth: formal.induction.maxDepth, boundedThroughStep: formal.induction.boundedThroughStep ?? null, baseThroughStep: formal.induction.baseThroughStep ?? null,
        feasibleThroughStep: formal.induction.feasibleThroughStep ?? null, provedDepth: formal.induction.provedDepth ?? null, failedBaseStep: formal.induction.failedBaseStep ?? null,
        stepSamplesPath: formal.induction.stepSamplesPath ?? null, modelSha256: formal.induction.modelSha256 ?? null } : undefined,
      replay: replay ? { status: replay.status, engine: replay.engine, traces: replay.traces.length, elaborationSha256: replay.elaborationSha256,
        reason: replay.reason ?? null, diagnostic: excerpt(replay.diagnostic, 400),
        samplePhase: multiclock ? replay.samplePhase : undefined,
        globalClock: replay.globalClock,
        symbolicInputs: replay.symbolicInputs?.map(({ name, kind, source, witnessSignal, vcdSignal, width, signed, msbIndex, lsbIndex }) =>
          ({ name, kind, source, witnessSignal, vcdSignal, width, signed, msbIndex, lsbIndex })),
        initializerPreparation: initializer ? { status: initializer.status, reason: initializer.reason ?? null,
          selectedCells: initializer.selectedCells ?? null, diagnosticPath: initializer.reason ? replay.prepare?.stderr ?? null : null } : null,
        nativeRuns: replay.nativeRuns, reusedTraces: replay.reusedTraces,
        outputGuards: replay.outputGuards,
        outputMasks: replay.outputMasks,
        reproduced: replay.traces.filter(trace => trace.status === "reproduced").length,
        first: summarizeReplayTrace(replay.traces[0]),
        firstIssue: summarizeReplayTrace(replayIssue),
      } : undefined,
      covers: formal.covers?.length ?? 0, reachedCovers: formal.reachedCoverCount ?? 0,
      missingRequiredCovers: formal.missingRequiredCovers ?? [], coverOnly: formal.coverOnly ?? false,
      earliestCoverSearch: formal.earliestCoverSearch ? {
        status: formal.earliestCoverSearch.status,
        covers: formal.covers.filter(cover => cover.earliest).map(({id, earliest}) => ({
          id, status: earliest.status, step: earliest.step, provedThroughStep: earliest.provedThroughStep,
          stepsPath: earliest.stepsPath, proofLog: earliest.prefixProof?.log ?? null,
        })),
      } : undefined,
      witness: witness ? { id: witness.id, step: witness.witnessStep, vcdPath: witness.vcdPath, stepsPath: witness.stepsPath } : null,
    } : undefined,
    cdc: check.cdc ? {
      status: check.cdc.status, reason: check.cdc.reason ?? null, top: check.cdc.top ?? null,
      evidencePath: check.cdc.evidencePath ?? null, netlistPath: check.cdc.netlistPath ?? null,
      checkedChains: (check.cdc.chains?.length ?? 0) + (check.cdc.resetChains?.length ?? 0),
      ...(check.cdc.resetChains ? {
        checkedResetChains: check.cdc.resetChains.length, resetNetlistPath: check.cdc.resetNetlistPath ?? null,
      } : {}),
      failingChain: [...(check.cdc.chains ?? []), ...(check.cdc.resetChains ?? [])]
        .find(chain => chain.status === (check.cdc.reason === "cdc_inconclusive" ? "inconclusive" : "failed"))?.id ?? null,
    } : undefined,
    timing: timing ? {
      status: timing.status,
      reason: timing.reason ?? null,
      worstSetupSlackNs: timing.worstSetupSlackNs ?? null,
      worstHoldSlackNs: timing.worstHoldSlackNs ?? null,
      resetPaths: reset ? {
        status: reset.status, reason: reset.reason, expected: reset.expected, timed: reset.timed,
        worstRecoverySlackNs: reset.worstRecoverySlackNs, worstRemovalSlackNs: reset.worstRemovalSlackNs,
        reportPath: reset.reportPath, reportSha256: reset.reportSha256,
        registersPath: reset.registersPath, registersSha256: reset.registersSha256,
        firstFailure: reset.checks.find(row => row.reason !== "covered") ?? null,
      } : undefined,
      ioSlack: ioSlack ? {
        status: ioSlack.status, reason: ioSlack.reason ?? null, reportPath: timing.reportPath ?? null,
        reportSha256: ioSlack.reportSha256 ?? null, netlistPath: ioSlack.netlistPath ?? null, netlistSha256: ioSlack.netlistSha256 ?? null,
        checked: ioSlack.checks.length, violations: ioSlack.violations.length, missing: ioSlack.missing.length,
        firstViolation: ioSlack.violations[0] ?? null, firstMissing: ioSlack.missing[0] ?? null,
      } : undefined,
      clockToOutput: portTimingSummary(timing.clockToOutput),
      inputSetupHold: portTimingSummary(timing.inputSetupHold),
      outputBusSkew: outputBusSkew ? {
        status: outputBusSkew.status, reason: outputBusSkew.reason ?? null,
        basis: outputBusSkew.basis, netlistPath: outputBusSkew.netlistPath, netlistSha256: outputBusSkew.netlistSha256,
        reportPath: timing.reportPath ?? null, reportSha256: outputBusSkew.reportSha256 ?? null,
        checked: outputBusSkew.checks.length, violations: outputBusSkew.violations.length, missing: outputBusSkew.missing.length,
        firstViolation: skewViolation ? {
          id: skewViolation.id, clock: skewViolation.clock, clockEdge: skewViolation.clockEdge, corner: skewViolation.corner,
          basis: skewViolation.basis,
          limitNs: skewViolation.limitNs, actualNs: skewViolation.actualNs, earliest: skewViolation.earliest, latest: skewViolation.latest,
        } : null,
        firstMissing: outputBusSkew.missing[0] ?? null,
      } : undefined,
    } : null,
    failedRegression: check.failedRegression ?? null,
    firstError: error ? {
      inputFile: error.inputFile ?? null,
      line: error.line ?? null,
      column: error.column ?? undefined,
      code: error.code ?? null,
      message: excerpt(error.message),
      simulationTime,
      simulationTimeUnit: simulationTime === undefined ? undefined : error.simulationTimeUnit ?? undefined,
      simulationTimescale: error.simulationTimescale ?? undefined,
      compilerHint: error.compilerHint ?? null,
    } : null,
    diagnostic: excerpt(check.diagnostic),
    waveformPath: check.waveform?.path ?? null,
  };
}

async function savedReport(runDirectory) {
  if (!runDirectory) return null;
  const reportPath = join(runDirectory, "summary.json");
  const info = await stat(reportPath).catch(() => null);
  return info?.isFile() ? reportPath : null;
}

function codexFailure(attempt) {
  switch (attempt.codexInfo?.failureReason) {
    case "model_unsupported": return "Codex rejected the model for this ChatGPT account. Check the CLI executable and version in the repair attempt.";
    case "timeout": return "The Codex repair call timed out. See the local repair attempt.";
    default: return "The Codex repair call failed. See the local repair attempt and its logs.";
  }
}

function publicError(report, fallback) {
  if (!report?.error) return excerpt(fallback);
  if (report.validation?.status === "error") return "Independent validation could not complete. See the local report.";
  const last = report.attempts?.at(-1);
  if (last?.status === "codex_error") return codexFailure(last);
  if (/^(Input snapshot digest mismatch|Candidate digest mismatch|Project inputs have changed|The RTL operation was cancelled)\b/.test(report.error)) {
    return excerpt(report.error);
  }
  return "The RTL checker reported a configuration, tool, or writeback error. Review the local report or CLI output.";
}

async function resultFor(mode, started, { report, exitCode, error, configPath } = {}) {
  const attempts = (report?.attempts ?? []).map((attempt) => {
    const regression = attempt.regressedReplay;
    const original = attempt.initialNetlistFailure;
    return {
      number: attempt.number,
      baseRound: attempt.baseRound ?? undefined,
      status: attempt.status,
      codexInvoked: Boolean(attempt.codexInvoked || attempt.codex),
      codexInfo: attempt.codexInfo ? {
        requestedModel: attempt.codexInfo.requestedModel ?? null,
        reportedModel: attempt.codexInfo.reportedModel ?? null,
        cliVersion: attempt.codexInfo.cliVersion ?? null,
        failureReason: attempt.codexInfo.failureReason ?? null,
      } : undefined,
      check: summarizeCheck(attempt.check),
      explanation: excerpt(attempt.explanation),
      error: attempt.status === "codex_error" ? codexFailure(attempt) : excerpt(attempt.error),
      regressedReplay: regression ? {
        case: regression.case ?? null, corner: regression.corner ?? null, selection: regression.selection ?? null,
        instance: regression.instance, reason: regression.reason ?? null, testInputSha256: regression.testInputSha256,
      } : undefined,
      initialNetlistFailure: original ? {
        case: original.case ?? null, instance: original.instance, rtlSha256: original.rtlSha256 ?? null,
        assertion: {
          inputFile: original.assertion.inputFile, line: original.assertion.line, scope: original.assertion.scope ?? null,
          simulationTime: original.assertion.simulationTime ?? null, simulationTimeUnit: original.assertion.simulationTimeUnit ?? null,
          message: excerpt(original.assertion.message, 600),
        },
      } : undefined,
    };
  });
  const validationStatus = report?.validation?.status ?? null;
  const initial = summarizeCheck(report?.initial);
  const wave = report?.waveformAcceptance;
  const stage = validationStatus && validationStatus !== "passed"
    ? "validation"
    : attempts.findLast((attempt) => attempt.check)?.check.stage ?? initial?.stage ?? null;
  const reportPath = await savedReport(report?.runDirectory);
  const verifiedPreview = mode === "repair" && report?.status === "repaired" && !report.applied;
  const result = {
    mode,
    status: report?.status ?? "error",
    exitCode: exitCode ?? null,
    configPath: report?.configPath ?? configPath ?? null,
    runDirectory: report?.runDirectory ?? null,
    reportPath,
    stage,
    initial,
    validationStatus,
    waveformAcceptance: wave ? {
      status: wave.status,
      case: wave.case,
      engine: wave.engine ?? null,
      diagnostic: excerpt(wave.diagnostic),
      sampleCount: wave.sampleCount,
      maskedExpectedValues: wave.maskedExpectedValues,
      unspecifiedExpectedBits: wave.unspecifiedExpectedBits,
      verifyVcd: wave.verifyVcd,
      vcdValueChecks: wave.vcdValueChecks,
      vcdEdgeChecks: wave.vcdEdgeChecks,
      handshakeLedgerPath: wave.handshakeLedgerPath,
      grayCrossingLedgerPath: wave.grayCrossingLedgerPath,
      grayCrossingSummaries: wave.grayCrossingSummaries,
      orderedPipelineLedgerPath: wave.orderedPipelineLedgerPath,
      orderedPipelineCounts: wave.orderedPipelineCounts,
      fifoSummary: wave.fifoSummary,
      phaseVectorSummary: wave.phaseVectorSummary,
      divisionSummary: wave.divisionSummary,
      axisStreamLedgerPath: wave.axisStreamLedgerPath,
      axisStreamCounts: wave.axisStreamCounts,
      signedSignals: wave.signedSignals,
      handshakeHolds: wave.handshakeHolds,
      i2sLedgerPath: wave.i2sLedgerPath,
      i2cLedgerPath: wave.i2cLedgerPath,
      i2cCounts: wave.i2cCounts,
      spiLedgerPath: wave.spiLedgerPath,
      uartLedgerPath: wave.uartLedgerPath,
      uartCounts: wave.uartCounts,
      spiCounts: wave.spiCounts,
      i2sCounts: wave.i2sCounts,
      xgmiiLedgerPath: wave.xgmiiLedgerPath,
      xgmiiCounts: wave.xgmiiCounts,
      xgmiiGapCounts: wave.xgmiiGapCounts,
      ramTransactionLedgerPath: wave.ramTransactionLedgerPath,
      ramTransactionCounts: wave.ramTransactionCounts,
      handshakeCounts: wave.handshakeCounts,
      vcdEventChecks: wave.vcdEventChecks,
      vcdCompiledAssertionChecks: wave.vcdCompiledAssertionChecks,
      sourceProgram: wave.sourceProgram?.binding === "icarus_compiled_assertion" ? wave.sourceProgram : undefined,
      vcdModelSimAssertionChecks: wave.vcdModelSimAssertionChecks,
      modelsimReplayMode: wave.modelsimReplayMode,
      sourceAssertion: wave.sourceAssertion,
      vcdSettledDifferenceSamples: wave.vcdSettledDifferenceSamples,
      vcdDriveChecks: wave.vcdDriveChecks,
      driveEventsPath: wave.driveEventsPath,
      vcdCaptureChecks: wave.vcdCaptureChecks,
      vcdCaptureValueChecks: wave.vcdCaptureValueChecks,
      vcdCaptureCauseChecks: wave.vcdCaptureCauseChecks,
      vcdCaptureCauseCandidates: wave.vcdCaptureCauseCandidates,
      vcdAmbiguousCaptures: wave.vcdAmbiguousCaptures,
      captureEventsPath: wave.captureEventsPath,
      eventSamplesPath: wave.eventSamplesPath,
      terminalSample: wave.terminalSample,
      startupEventListPath: wave.startupEventListPath,
      diagnosticVcdPath: wave.diagnosticVcdPath,
      rtlSha256: wave.rtlSha256 ?? null,
      testInputSha256: wave.testInputSha256 ?? null,
      timescale: wave.timescale ?? null,
      timeUnit: wave.timeUnit ?? null,
      randomSeeds: wave.randomSeeds ?? null,
      vcdPath: wave.vcdPath ?? null,
      vcdSource: wave.vcdSource,
      gtkwPath: wave.gtkwPath ?? null,
      stimulusPath: wave.stimulusPath ?? null,
      samplingLogPath: wave.samplingLogPath ?? null,
      openCommand: wave.openCommand ?? null,
    } : null,
    stopReason: report?.stopReason ?? null,
    attempts,
    modelCalls: attempts.filter((attempt) => attempt.codexInvoked).length,
    candidateFiles: (report?.candidateFiles ?? []).map((file) => ({
      path: file.path,
      candidatePath: file.candidatePath,
      sha256: file.sha256 ?? null,
    })),
    applied: report?.applied ?? false,
    previewReport: report?.previewReport ?? (verifiedPreview ? reportPath : null),
    inputSha256: report?.inputSha256 ?? null,
    elapsedMs: Math.round(performance.now() - started),
    error: publicError(report, error),
  };
  return {
    isError: result.status === "error",
    content: [{ type: "text", text: JSON.stringify(result) }],
    structuredContent: result,
  };
}

async function runTool(tool, inputs, extra) {
  const started = performance.now();
  const mode = inputs.previewReport ? "apply" : tool;
  const onProgress = progressReporter(extra);
  let configPath;
  let nativeExitCode;
  try {
    if (inputs.previewReport && !inputs.apply) throw new Error("previewReport requires apply: true.");
    if (inputs.previewReport && (inputs.fast || [inputs.maxAttempts, inputs.codexTimeoutSeconds, inputs.model].some((value) => value !== undefined))) {
      throw new Error("Omit model options when applying an existing preview.");
    }
    configPath = await projectFile(inputs.configPath, "configPath");
    const outDir = await outputDirectory(inputs.outDir ?? join(dirname(configPath), ".rtlcheck"));
    const args = ["-NoLogo", "-NoProfile", "-NonInteractive", "-File", checker, mode, "-Config", configPath, "-OutDir", outDir, "-Json"];
    for (const [key, flag] of [["timeoutSeconds", "-TimeoutSeconds"], ["expectedInputSha256", "-ExpectedInputSha256"]]) {
      if (inputs[key] !== undefined) args.push(flag, String(inputs[key]));
    }
    if (inputs.repairFile) {
      const file = inputs.repairFile;
      args.push("-RepairFile", file.startsWith("-") ? "./" + file : file);
    }
    if (mode === "apply") {
      args.push("-PreviewReport", await projectFile(inputs.previewReport, "previewReport"));
    } else if (mode === "repair") {
      for (const [key, flag] of [["maxAttempts", "-MaxAttempts"], ["codexTimeoutSeconds", "-CodexTimeoutSeconds"], ["model", "-Model"]]) {
        if (inputs[key] !== undefined) args.push(flag, String(inputs[key]));
      }
      if (inputs.fast) args.push("-Fast");
      if (inputs.apply) args.push("-Apply");
    }
    const { exitCode, report } = await runChecker(args, extra.signal, onProgress);
    nativeExitCode = exitCode;
    if (report.mode !== mode) throw new Error("The RTL checker returned a report for a different mode.");
    return await resultFor(mode, started, { report, exitCode });
  } catch (error) {
    return await resultFor(mode, started, { error: error.message, configPath, exitCode: error.exitCode ?? nativeExitCode });
  } finally {
    onProgress?.("finished");
  }
}

const server = new McpServer({ name: "rtl-check", version: "1.0.0" });
server.registerTool("check", {
  title: "Check RTL",
  description: "Run the project's local RTL checks and return a compact result and report path. Does not modify RTL source files.",
  inputSchema: z.strictObject(commonInputs),
  outputSchema: resultSchema,
  annotations: { destructiveHint: false },
}, (inputs, extra) => runTool("check", inputs, extra));

server.registerTool("repair", {
  title: "Repair RTL",
  description: "Run the existing Codex repair and independent acceptance workflow. Preview is the default. Set apply to true only with explicit authorization to write RTL. To publish a saved preview without a new model call, include its previewReport.",
  inputSchema: z.strictObject(repairInputs),
  outputSchema: resultSchema,
  annotations: { destructiveHint: true },
}, (inputs, extra) => runTool("repair", inputs, extra));

await server.connect(new RtlStdioTransport());
process.stdin.once("end", () => {
  server.close().catch((error) => console.error(error.message));
});
