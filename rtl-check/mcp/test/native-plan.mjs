export const groupOrder = ["pds", "core", "formal", "gowin", "quartus", "modelsim"];
export const groupEnv = "RTL_MCP_NATIVE_TEST_GROUP";
export const inventoryEnv = "RTL_MCP_NATIVE_TEST_INVENTORY";
export const sharedSuite = "local RTL MCP over stdio";
const outcomes = ["pass", "fail", "cancelled", "skipped", "todo"];

function countCases(cases) {
  const counts = { tests: cases.length, pass: 0, fail: 0, cancelled: 0, skipped: 0, todo: 0 };
  for (const result of cases) {
    if (!outcomes.includes(result.outcome)) throw new Error("Unknown native test outcome.");
    counts[result.outcome]++;
  }
  return counts;
}

function pathKey(path) {
  if (!Array.isArray(path) || !path.length || !path.every(name => typeof name === "string" && name.length)) {
    throw new Error("Native test case is missing its path.");
  }
  return JSON.stringify(path);
}

export function mergeNativeGroups(runs) {
  if (runs.length !== groupOrder.length || runs.some((run, index) => run.group !== groupOrder[index])) {
    throw new Error("Incomplete native test group plan.");
  }
  const inventory = runs[0].inventory;
  if (!Array.isArray(inventory) || !inventory.length) throw new Error("Missing native test inventory.");
  const registered = new Map();
  const shared = pathKey([sharedSuite]);
  for (const entry of inventory) {
    const key = pathKey(entry.path);
    if (!groupOrder.includes(entry.group) || key === shared || registered.has(key)) {
      throw new Error("Invalid or duplicated registration " + key + ".");
    }
    registered.set(key, entry.group);
  }

  const registrations = JSON.stringify(inventory);
  const logical = new Map();
  const wrappers = [];
  for (const run of runs) {
    if (JSON.stringify(run.inventory) !== registrations) throw new Error("Inconsistent test inventory from " + run.group + ".");
    if (run.error || !run.counts || !Array.isArray(run.cases)) throw new Error("Incomplete native results from " + run.group + ".");
    const counted = countCases(run.cases);
    if (Object.keys(counted).some(name => counted[name] !== run.counts[name])) {
      throw new Error("TAP totals and case events disagree in " + run.group + ".");
    }
    const local = new Set();
    for (const result of run.cases) {
      const key = pathKey(result.path);
      if (local.has(key)) throw new Error("Duplicated test " + key + " in " + run.group + ".");
      local.add(key);
      if (key === shared) {
        wrappers.push(result);
        continue;
      }
      const principal = pathKey(result.path.slice(0, result.path[0] === sharedSuite ? 2 : 1));
      if (registered.get(principal) !== run.group || logical.has(key)) {
        throw new Error("Test " + key + " ran in an unexpected group " + run.group + ".");
      }
      logical.set(key, { ...result, group: run.group });
    }
    if (!local.has(shared)) throw new Error("Missing shared test fixture from " + run.group + ".");
    for (const [key, owner] of registered) {
      if (owner === run.group && !local.has(key)) throw new Error("Missing test " + key + " in " + run.group + ".");
    }
  }
  const fixtureOutcome = ["fail", "cancelled", "skipped", "todo", "pass"]
    .find(outcome => wrappers.some(result => result.outcome === outcome));
  const cases = [...logical.values(), { path: [sharedSuite], outcome: fixtureOutcome, group: null }];
  return { inventory, cases, counts: countCases(cases) };
}
