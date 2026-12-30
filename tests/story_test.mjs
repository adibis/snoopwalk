// SPDX-License-Identifier: MIT

// Runs every example and every change it suggests, and checks that each
// does what its words say, that every step has a sentence, and that every
// tab can be drawn at every step.

import assert from "node:assert/strict";
import { readFile } from "node:fs/promises";
import { Engine } from "../web/engine.js";
import { addStatement, change, STATEMENTS, verbs } from "../web/language.js";
import { PANELS, results } from "../web/panels.js";
import { walkOf } from "../web/stage.js";
import { PROTOCOLS, sentence } from "../web/words.js";

// The panels build elements. Nothing here looks at them.
const node = () => ({ append() {}, setAttribute() {}, addEventListener() {}, dataset: {} });
globalThis.document = { createElement: node, createElementNS: node };

const { instance } = await WebAssembly.instantiate(await readFile(new URL("../zig-out/bin/snoopwalk.wasm", import.meta.url)), {});
const engine = new Engine(instance.exports);
const groups = JSON.parse(await readFile(new URL("../examples/examples.json", import.meta.url), "utf8"));

const notes = (states) => states.flatMap((s) => s.notes);
const kinds = (states, kind) => notes(states).filter((n) => n.kind === kind);
/** The last L1 lookup by a CPU: a hit or a miss. */
const lastLookup = (states, cpu) => notes(states).filter((n) => n.master === cpu && (n.kind === "l1_hit" || n.kind === "l1_miss")).at(-1).kind;
/** The physical line the last DMA read came from, and its first word. */
const lastRead = (states) => kinds(states, "dma_read_done").at(-1);
const walkSnoops = (states) => kinds(states, "snoop").filter((n) => n.level != null);

/** What each example and its suggestions claim, held against the runs. */
const CLAIMS = {
  address: [(s) => lastLookup(s, 0) === "l1_miss", (s) => lastLookup(s, 0) === "l1_hit", (s) => kinds(s, "l1_victim").length === 0],
  sharing: [(s) => results(s).snoops === 3, (s) => kinds(s, "l1_hit").some((n) => n.from === "exclusive" && n.to === "modified"), (s) => results(s)["snoops that found nothing"] === 1 && results(s).snoops === 4],
  race: [(s) => results(s)["upgrades that lost"] === 1, (s) => results(s)["upgrades that lost"] === 0 && kinds(s, "l1_miss").some((n) => n.master === 1 && n.request === "read_unique")],
  filter: [(s) => results(s).snoops === 1 && results(s)["snoops the filter spared"] > 0, (s) => results(s).snoops === 12 && results(s)["snoops that found nothing"] === 6],
  writeback: [(s) => results(s)["write backs too late"] === 1, (s) => results(s)["write backs too late"] === 0 && results(s).snoops === 0],
  "dma-read": [(s) => kinds(s, "snoop").every((n) => n.from === "modified" && n.to === "modified") && kinds(s, "snoop").length === 2, (s) => kinds(s, "snoop").every((n) => n.from === "exclusive") && kinds(s, "snoop").length === 2],
  "dma-write": [(s) => kinds(s, "llc_miss").some((n) => n.master === 1 && n.addr === 0x3000), (s) => !kinds(s, "llc_miss").some((n) => n.master === 1 && n.addr === 0x3000)],
  msi: [(s) => results(s).upgrades === 3 && results(s)["L1 hits"] === 0, (s) => results(s).upgrades === 0 && results(s)["L1 hits"] === 3],
  moesi: [(s) => results(s)["data sent from L1 to L1"] === 2 && kinds(s, "snoop").some((n) => n.from === "modified" && n.to === "owned"), (s) => results(s)["data sent from L1 to L1"] === 0 && kinds(s, "snoop").some((n) => n.from === "modified" && n.to === "shared")],
  mesif: [(s) => results(s)["memory reads"] === 2 && kinds(s, "fill").some((n) => n.master === 2 && n.to === "forward"), (s) => results(s)["memory reads"] === 3],
  "no-llc": [(s) => results(s)["memory writes"] === 0 && results(s)["memory reads"] === 1 && results(s)["LLC misses"] === 0, (s) => results(s)["memory writes"] === 1 && results(s)["memory reads"] === 2],
  walk: [(s) => results(s)["table reads"] === 4 && results(s)["TLB hits"] === 1 && kinds(s, "l1_victim").length === 0, (s) => results(s)["table reads"] === 5 && kinds(s, "walk_cache_hit").length === 1, (s) => results(s)["table reads"] === 4 && kinds(s, "l1_victim").length > 0],
  "walk-cache": [(s) => results(s)["table reads"] === 9, (s) => results(s)["table reads"] === 16],
  "shared-walks": [(s) => results(s)["memory reads"] === 5 && walkSnoops(s).length === 1, (s) => results(s)["memory reads"] > 5],
  "dma-smmu": [(s) => walkSnoops(s).some((n) => n.target === 0) && kinds(s, "dma_read_done").map((n) => n.value).join() === "11,22", (s) => walkSnoops(s).length === 0 && kinds(s, "dma_read_done").map((n) => n.value).join() === "11,22"],
  remap: [(s) => lastRead(s).addr === 0x9000 && walkSnoops(s).some((n) => n.level === 3 && n.from === "modified"), (s) => lastRead(s).addr === 0x8000 && results(s)["old translations used"] >= 1],
  forgotten: [(s) => lastRead(s).addr === 0x8000 && results(s)["old translations used"] === 1 && results(s)["used after their invalidate"] === 0, (s) => lastRead(s).addr === 0x9000 && lastRead(s).value === 7 && results(s)["old translations used"] === 0],
  faults: [(s) => results(s).faults === 3 && s.at(-1).translation.events.length === 1, (s) => results(s).faults === 1 && s.at(-1).translation.events.length === 0],
  "walk-race": [(s) => results(s)["used after their invalidate"] >= 1 && lastRead(s).addr === 0x8000, (s) => results(s)["used after their invalidate"] === 0 && kinds(s, "drain_waits").length >= 1 && lastRead(s).addr === 0x9000, (s) => results(s)["walks done again"] === 1 && lastRead(s).addr === 0x9000],
  inclusion: [(s) => results(s)["back-invalidations"] === 2 && lastLookup(s, 0) === "l1_miss", (s) => results(s)["back-invalidations"] === 0 && lastLookup(s, 0) === "l1_hit"],
};

function check(name, source, claim) {
  const states = engine.record(source);
  const end = states.at(-1);
  assert.equal(end.status, "done", `${name}: line ${end.line}: ${end.message}`);
  for (const [i, s] of states.entries()) {
    for (const n of s.notes) {
      assert.ok(!n.wrong, `${name}: step ${i} reads a stale value`);
      const said = sentence(n, s);
      assert.notEqual(said, n.kind, `${name}: no sentence for ${n.kind}`);
      assert.ok(!/undefined|NaN|null/.test(said), `${name}: step ${i}: ${said}`);
    }
    if (i > 0) assert.ok(walkOf(s).order.length > 0, `${name}: step ${i} lights nothing`);
    for (const [tab, panel] of Object.entries(PANELS)) {
      for (let h = 0; h < (panel.perCpu ? s.config.cpus : 1); h++) {
        panel.draw({ note: null, states, before: states[Math.max(0, i - 1)], after: s, h, rows: 8 });
      }
      void tab;
    }
  }
  // The first tab's protocol table, as the page builds it.
  const runs = Object.keys(PROTOCOLS).map((protocol) => {
    const ran = engine.record(addStatement(source, `protocol ${protocol}`).text);
    assert.equal(ran.at(-1).status, "done", `${name} under ${protocol}: ${ran.at(-1).message}`);
    return { protocol, status: "done", results: results(ran) };
  });
  PANELS.About.draw({ note: null, states, before: states[0], after: states.at(-1), compare: runs, onProtocol: () => {} });
  if (claim) assert.ok(claim(states), `${name} does not do what its words say`);
  return states;
}

let examples = 0;
for (const group of groups) {
  for (const example of group.examples) {
    examples += 1;
    const source = await readFile(new URL(`../examples/${example.file}.sw`, import.meta.url), "utf8");
    const claims = CLAIMS[example.file];
    assert.ok(claims, `${example.file} has no claims to check`);
    assert.equal(claims.length, example.try.length + 1, `${example.file}: one claim for the example and one for each suggestion`);
    check(example.file, source, claims[0]);
    example.try.forEach((t, i) => check(`${example.file}, suggestion ${i + 1}`, change(source, t), claims[i + 1]));
  }
}

// Every statement the guide offers runs, added to an empty program.
for (const [, , list] of STATEMENTS) {
  for (const s of list) {
    const translating = STATEMENTS.find(([name]) => name === "Translation")[2].includes(s);
    const base = translating ? "translate on\nmap 0x401000 0x5000\ndmas 1" : s.add.startsWith("dma") ? "dmas 1" : "";
    const { text } = addStatement(base, s.add);
    const end = engine.record(text).at(-1);
    assert.equal(end.status, "done", `${s.add}: ${end.message}`);
  }
}

// What a page may count of a reader's program: the statements it knows,
// never addresses, values or comments.
assert.deepEqual(verbs("# Ada\ncpus 2\ncpu1 store 0x40 7 # Ada\nAda wrote this\ndma0 read 0x0 64"), ["cpu store", "cpus", "dma read"]);

console.log(`story: ${examples} examples and their suggestions ok`);
