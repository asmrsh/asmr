"use strict";

const { spawnSync } = require("child_process");
const fs = require("fs");
const path = require("path");

function run(argv0) {
  if (process.platform !== "linux" || process.arch !== "x64") {
    process.stderr.write(
      `error: asmr only supports Linux x86_64 (detected ${process.platform}/${process.arch})\n`
    );
    process.exit(1);
  }

  const binPath = path.join(__dirname, "asmr-linux-x86_64");
  if (!fs.existsSync(binPath)) {
    process.stderr.write(`error: bundled asmr binary not found at ${binPath}\n`);
    process.exit(1);
  }

  try {
    fs.accessSync(binPath, fs.constants.X_OK);
  } catch {
    try {
      fs.chmodSync(binPath, 0o755);
    } catch {
      // ignore if read-only filesystem
    }
  }

  const res = spawnSync(binPath, process.argv.slice(2), {
    stdio: "inherit",
    argv0,
  });

  if (res.error) {
    process.stderr.write(`error: failed to execute ${binPath}: ${res.error.message}\n`);
    process.exit(1);
  }

  if (res.signal) {
    process.kill(process.pid, res.signal);
  }

  process.exit(res.status === null ? 1 : res.status);
}

module.exports = { run };
