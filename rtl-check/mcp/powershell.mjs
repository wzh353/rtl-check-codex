import { execFile } from "node:child_process";
import { existsSync } from "node:fs";
import { homedir } from "node:os";
import { delimiter, isAbsolute, join, resolve } from "node:path";
import { fileURLToPath } from "node:url";
import { promisify } from "node:util";

const run = promisify(execFile);
const exe = process.platform === "win32" ? "pwsh.exe" : "pwsh";

// Look beside the toolkit, never in a caller-supplied project or the current directory.
export async function resolvePowerShell(explicit, {
  root = fileURLToPath(new URL("../../", import.meta.url)),
  userTools = process.env.RTL_CHECK_TOOL_HOME || join(homedir(), ".rtl-check", "tools"),
  path = process.env.PATH ?? "",
} = {}) {
  if (!isAbsolute(userTools)) throw new Error("RTL_CHECK_TOOL_HOME must be an absolute directory.");
  const candidates = explicit !== undefined ? [resolve(explicit)] : [
    ...path.split(delimiter).map(s => s.trim().replace(/^"(.*)"$/, "$1"))
      .filter(isAbsolute).map(dir => join(dir, exe)),
    join(root, ".tools", "pwsh", exe),
    join(userTools, "pwsh", exe),
  ];
  for (const candidate of new Set(candidates)) {
    if (!existsSync(candidate)) continue;
    try {
      const { stdout } = await run(candidate,
        ["-NoLogo", "-NonInteractive", "-NoProfile", "-Command", "$PSVersionTable.PSVersion.ToString()"],
        { windowsHide: true, timeout: 10000, maxBuffer: 4096 });
      const version = /^(\d+)\.(\d+)\.\d+(?:\.\d+)?$/.exec(stdout.trim());
      if (version && (+version[1] > 7 || (+version[1] === 7 && +version[2] >= 2))) return candidate;
    } catch { /* Ignore a broken PATH entry, but never override --pwsh. */ }
  }
  if (explicit !== undefined) throw new Error("Invalid --pwsh. Supply a working PowerShell 7.2+ executable.");
  const fix = process.platform === "win32"
    ? 'Run powershell.exe -NoProfile -ExecutionPolicy RemoteSigned -File "' + join(root, "tools", "bootstrap.ps1") + '".'
    : "Install pwsh on PATH or pass --pwsh with the full executable path.";
  throw new Error("PowerShell 7.2+ was not found. " + fix);
}
