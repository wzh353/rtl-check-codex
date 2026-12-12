import assert from "node:assert/strict";
import { mkdtemp, mkdir, rmdir, symlink, unlink } from "node:fs/promises";
import { tmpdir } from "node:os";
import { basename, dirname, join } from "node:path";
import test from "node:test";
import { resolvePowerShell } from "../powershell.mjs";

test("checks a real host and never falls back from a bad explicit --pwsh", async () => {
  const good = await resolvePowerShell();
  const options = { path: dirname(good) };
  await assert.rejects(resolvePowerShell(process.execPath, options), /Invalid --pwsh/);
  assert.equal(await resolvePowerShell(good, { path: "" }), good);
});

test("tries PATH before local and per-user portable hosts, without searching the caller workspace", async t => {
  const good = await resolvePowerShell();
  const root = await mkdtemp(join(tmpdir(), "rtl host "));
  const userTools = join(root, "user");
  const localTools = join(root, ".tools");
  const options = { root, userTools, path: "" };
  const links = [];
  const dirs = [];
  t.after(async () => {
    for (const link of links) await unlink(link);
    for (const dir of dirs) await rmdir(dir);
    await rmdir(root);
  });
  await assert.rejects(resolvePowerShell(undefined, options),
    process.platform === "win32" ? /bootstrap\.ps1/ : /Install pwsh/);
  for (const dir of [userTools, localTools]) {
    await mkdir(dir);
    dirs.push(dir);
    const link = join(dir, "pwsh");
    await symlink(dirname(good), link, process.platform === "win32" ? "junction" : "dir");
    links.push(link);
    assert.equal(await resolvePowerShell(undefined, options), join(link, basename(good)));
  }
  assert.equal(await resolvePowerShell(undefined, { ...options, path: dirname(good) }), good);
});
