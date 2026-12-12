import assert from "node:assert/strict";
import test from "node:test";
import nativeEvents from "./native-events.mjs";
import { groupOrder, mergeNativeGroups, sharedSuite } from "./native-plan.mjs";

function runsWithCases() {
  const inventory = groupOrder.map(group => ({ group, path: [sharedSuite, "check " + group] }));
  return inventory.map(({ group, path }) => ({
    group, inventory: structuredClone(inventory),
    cases: [{ path, outcome: "pass" }, { path: [sharedSuite], outcome: "pass" }],
    counts: { tests: 2, pass: 2, fail: 0, cancelled: 0, skipped: 0, todo: 0 }
  }));
}

test("keeps nested cases and counts the repeated fixture once", () => {
  const runs = runsWithCases();
  const core = runs.find(run => run.group === "core");
  core.cases.unshift({ path: [sharedSuite, "check core", "nested"], outcome: "pass" });
  core.counts.tests++;
  core.counts.pass++;
  const result = mergeNativeGroups(runs);
  assert.equal(result.counts.pass, groupOrder.length + 2);
  assert.equal(result.counts.tests, result.cases.length);
  assert.deepEqual(result.cases.find(test => test.path.length === 3).path, [sharedSuite, "check core", "nested"]);
  assert.equal(result.cases.filter(test => test.path.length === 1).length, 1);
});

test("retains skips and collapses failed fixture results without losing failures", () => {
  const runs = runsWithCases();
  const pds = runs.find(run => run.group === "pds");
  pds.cases.forEach(entry => { entry.outcome = "fail"; });
  pds.counts.pass = 0;
  pds.counts.fail = 2;
  const formal = runs.find(run => run.group === "formal");
  formal.cases[0].outcome = "skipped";
  formal.counts.pass--;
  formal.counts.skipped++;
  const result = mergeNativeGroups(runs);
  assert.equal(result.counts.tests, groupOrder.length + 1);
  assert.equal(result.counts.fail, 2);
  assert.equal(result.counts.skipped, 1);
});

test("rejects an omitted case even with consistent TAP totals", () => {
  const runs = runsWithCases();
  runs[0].cases.shift();
  runs[0].counts.tests--;
  runs[0].counts.pass--;
  assert.throws(() => mergeNativeGroups(runs), /Missing test/);
});

test("rejects repeated and misrouted cases", () => {
  const duplicate = runsWithCases();
  duplicate[0].cases.push(duplicate[0].cases[0]);
  duplicate[0].counts.tests++;
  duplicate[0].counts.pass++;
  assert.throws(() => mergeNativeGroups(duplicate), /Duplicated test/);

  const misrouted = runsWithCases();
  misrouted[0].cases[0].path = misrouted[1].cases[0].path;
  assert.throws(() => mergeNativeGroups(misrouted), /unexpected group/);
});

test("rejects inconsistent inventory and mismatched native totals", () => {
  const inventory = runsWithCases();
  inventory[1].inventory[0].path = [sharedSuite, "disagreement"];
  assert.throws(() => mergeNativeGroups(inventory), /Inconsistent test inventory/);

  const totals = runsWithCases();
  totals[0].counts.pass--;
  assert.throws(() => mergeNativeGroups(totals), /TAP totals and case events disagree/);
});

test("retains Node's cancellation categories and skip reasons", async () => {
  const failures = ["testTimeoutFailure", "testAborted", "cancelledByParent", "testCodeFailure"];
  const events = failures.map(failureType => ({
    type: "test:fail",
    data: { nesting: 0, name: failureType, details: { error: { failureType } } }
  }));
  events.push({ type: "test:pass", data: { nesting: 0, name: "skipped", skip: "", details: {} } });
  const results = [];
  for await (const line of nativeEvents(events)) results.push(JSON.parse(line));
  assert.deepEqual(results.map(result => result.outcome), ["cancelled", "cancelled", "cancelled", "fail", "skipped"]);
  assert.equal(results.at(-1).reason, "");
});
