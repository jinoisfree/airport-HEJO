import assert from "node:assert/strict";
import {spawnSync} from "node:child_process";
import {mkdirSync, mkdtempSync, rmSync} from "node:fs";
import {tmpdir} from "node:os";
import {join} from "node:path";
import test from "node:test";
import {fileURLToPath} from "node:url";

const root = fileURLToPath(new URL("../", import.meta.url));
const entry = join(root, "live", "check.mjs");

for (const supplied of [false, true]) {
  test(`direct Ego launch refuses ${supplied ? "caller-supplied" : "default"} routing`, t => {
    const home = mkdtempSync(join(tmpdir(), "hejo-entry-"));
    t.after(() => rmSync(home, {recursive: true, force: true}));
    const env = {HOME: home, HERMES_HOME: join(home, "hermes"), TMPDIR: home, PATH: ""};
    mkdirSync(env.HERMES_HOME);
    // Deny subprocesses and writes even if the old live launcher returns.
    const args = ["--permission", `--allow-fs-read=${root}`, entry];
    const marker = "fixture-routing-marker";
    if (supplied) {
      env.EGO_SERVER_NAME = env.EGO_PROFILE_ID = marker;
      args.push(`--ego-server-name=${marker}`, `--profile=${marker}`);
    }
    const result = spawnSync(process.execPath, args, {
      cwd: home, env, encoding: "utf8", timeout: 10_000,
    });
    assert.equal(result.status, 2);
    assert.equal(result.stdout, "");
    assert.ok(result.stderr.includes("Isolated Ego harness required"));
    assert.ok(!result.stderr.includes(marker));
  });
}
