// SPDX-License-Identifier: MIT

// Loads the built module the way the page does and checks it answers.

import { readFile } from "node:fs/promises";

const bytes = await readFile(new URL("../zig-out/bin/snoopwalk.wasm", import.meta.url));
const { instance } = await WebAssembly.instantiate(bytes, {});
const version = instance.exports.sim_version();
if (version !== 3) {
  console.error(`sim_version() is ${version}, expected 3`);
  process.exit(1);
}
console.log("wasm smoke: ok");
