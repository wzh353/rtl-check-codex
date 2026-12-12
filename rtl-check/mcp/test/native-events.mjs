const cancellationTypes = new Set(["cancelledByParent", "testAborted", "testTimeoutFailure"]);

export default async function* nativeEvents(source) {
  const parents = [];
  for await (const { type, data } of source) {
    if (type === "test:start") {
      parents.length = data.nesting;
      parents.push(data.name);
      continue;
    }
    if ((type !== "test:pass" && type !== "test:fail") || data.details.type === "suite") continue;
    const path = [...parents.slice(0, data.nesting), data.name];
    let outcome;
    if (data.skip !== undefined) outcome = "skipped";
    else if (data.todo !== undefined) outcome = "todo";
    else if (cancellationTypes.has(data.details.error?.failureType)) outcome = "cancelled";
    else outcome = type === "test:pass" ? "pass" : "fail";
    const reason = typeof data.skip === "string" ? data.skip : undefined;
    yield JSON.stringify({ path, outcome, reason, durationMs: data.details.duration_ms }) + "\n";
  }
}
