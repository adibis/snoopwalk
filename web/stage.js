// SPDX-License-Identifier: MIT

// The drawing: the masters along the top, an L1 under each CPU, the
// interconnect, and the LLC with its snoop filter and memory at the bottom.
// At rest every block shows its state in grey. A step lights what it passes
// through, in order, and leaves one block solid.

import { pressable, svg } from "./elements.js";
import { hex, holders, LETTERS, list } from "./words.js";

const WIDTH = 1416;
const HEIGHT = 352;
const STAGE_MS = 200;
const MASTER = { y: 12, h: 54 };
const L1 = { y: 100, h: 78 };
const BUS = { x: 20, y: 214, w: WIDTH - 40, h: 28 };
const FILTER = { x: 120, y: 276, w: 250, h: 66 };
const LLC = { x: 390, y: 276, w: 620, h: 66 };
const MEMORY = { x: 1060, y: 276, w: 300, h: 66 };

const text = (x, y, content, className, anchor = "start") => svg("text", { x, y, class: className, "text-anchor": anchor }, content);

/** Where each master's column is. */
function columns(n) {
  const w = Math.min(220, (WIDTH - 40) / n);
  const left = (WIDTH - n * w) / 2;
  return [...Array(n).keys()].map((i) => ({ x: left + i * w + 10, w: w - 20, mid: left + i * w + w / 2 }));
}

/** What a step passes through, in order: [block or arrow id, kind]. The last
    block marked "peak" turns solid. */
export function walkOf(state) {
  const parts = [];
  const add = (...ids) => ids.forEach((id) => parts.push(id));
  const cpu = (i) => state.masters[i].cpu;
  const down = (i) => (cpu(i) ? [`ml${i}`, `l1${i}`] : [`ml${i}`]);
  const toHome = (i) => (cpu(i) ? [`lb${i}`, "bus", "bl", "llc"] : [`ml${i}`, "bus", "bl", "llc"]);
  const fromHome = (i) => (cpu(i) ? ["bl", "bus", `lb${i}`, `l1${i}`] : ["bl", "bus", `ml${i}`, `m${i}`]);
  let peak = null;
  for (const n of state.notes) {
    const i = n.master;
    switch (n.kind) {
      case "l1_hit": case "l1_miss": add(`m${i}`, ...down(i)); peak = `l1${i}`; break;
      case "l1_victim": add(`l1${i}`); peak = `l1${i}`; break;
      case "write_back_arrived": case "evict_arrived": case "write_back_stale": case "accepted": case "waits":
        add(...toHome(i)); peak = "llc"; break;
      case "llc_hit": case "llc_miss": case "way_waits": case "upgrade_lost": case "llc_write": case "llc_dropped": add("llc"); peak = "llc"; break;
      case "llc_victim": add("llc"); break;
      case "back_invalidate": case "snoop":
        if (n.kind === "snoop" && state.config.filter) add("filter");
        add("llc", "bl", "bus", `lb${n.target}`, `l1${n.target}`); peak = `l1${n.target}`; break;
      case "snoop_skipped": add("filter"); peak = "filter"; break;
      case "memory_read": add("lm", "mem"); peak = "mem"; break;
      case "memory_write": add("lm", "mem"); if (peak === null || peak === "llc") peak = "mem"; break;
      case "fill": add(...fromHome(i)); peak = `l1${i}`; break;
      case "load_done": case "store_done": add(`ml${i}`, `m${i}`); break;
      case "dma_read_done": case "dma_write_done": add(...fromHome(i)); peak = `m${i}`; break;
      case "finished": add(`m${i}`); peak ??= `m${i}`; break;
    }
  }
  // Each place once, at its first visit.
  return { order: [...new Set(parts)], peak, fault: state.notes.some((n) => n.wrong), held: state.notes.some((n) => n.kind === "waits" || n.kind === "way_waits") };
}

export class Stage {
  constructor({ onBlock }) {
    this.onBlock = onBlock;
    this.root = svg("svg", { class: "sw-stage", viewBox: `0 0 ${WIDTH} ${HEIGHT}`, role: "group", "aria-label": "The masters at the top, the interconnect, and the shared LLC with memory at the bottom" },
      svg("defs", {}, ["rest", "lit"].map((kind) => svg("marker", { id: `sw-tip-${kind}`, viewBox: "0 0 8 8", refX: 6, refY: 4, markerUnits: "userSpaceOnUse", markerWidth: 9, markerHeight: 9, orient: "auto-start-reverse" }, svg("path", { d: "M0 0L8 4L0 8z", class: `sw-tip-${kind}` })))));
  }

  /** A new run, and the program's lines, for the masters to show theirs. */
  open(states, lines) {
    this.states = states;
    this.lines = lines;
  }

  /** Draws state number "at". Returns how long, when played, until its main
      block turns solid. */
  draw(at, { still = false, tempo = 1 } = {}) {
    const state = this.states[at];
    const walk = at > 0 ? walkOf(state) : { order: [], peak: null };
    const gap = STAGE_MS * tempo;
    const when = new Map(walk.order.map((id, i) => [id, i * gap]));
    const end = walk.order.length * gap;
    const c = state.config;
    const cols = columns(state.masters.length);
    const focus = state.focus?.addr ?? null;
    const lit = (id) => when.has(id);
    const style = (id) => `--at:${when.get(id) ?? 0}ms;--end:${end}ms`;
    const cls = (id, role) => `sw-block sw-${role}${lit(id) ? " sw-lit" : ""}${id === walk.peak ? ` sw-peak${walk.fault ? " sw-fault" : walk.held && id === "llc" ? " sw-held" : ""}` : ""}`;
    const box = (id, role, { x, y, w, h }, title, label, ...inside) => svg("g", { class: cls(id, role), style: style(id), ...pressable(label, () => this.onBlock(id)) },
      svg("rect", { x, y, width: w, height: h, rx: 6, class: "sw-box" }), svg("path", { d: `M${x + 4} ${y + 6}V${y + h - 6}`, class: "sw-edge" }),
      text(x + 14, y + 20, title, "sw-name"), inside);
    const arrow = (id, d, dashed = false) => svg("path", { d, class: `${lit(id) ? "sw-arrow" : "sw-wire"}${dashed ? " sw-dashed-wire" : ""}`, style: style(id), "marker-end": `url(#sw-tip-${lit(id) ? "lit" : "rest"})`, "marker-start": `url(#sw-tip-${lit(id) ? "lit" : "rest"})` });

    const parts = [];
    state.masters.forEach((m, i) => {
      const col = cols[i];
      const doing = this.doing(m, state);
      parts.push(box(`m${i}`, m.cpu ? "path" : "host", { x: col.x, y: MASTER.y, w: col.w, h: MASTER.h }, m.name, `${m.name}: ${doing}`,
        text(col.x + 14, MASTER.y + 40, this.clip(doing, col.w - 20), "sw-value")));
      if (m.cpu) {
        parts.push(arrow(`ml${i}`, `M${col.mid} ${MASTER.y + MASTER.h + 4}V${L1.y - 4}`));
        parts.push(this.l1(i, col, focus, state, box));
        parts.push(arrow(`lb${i}`, `M${col.mid} ${L1.y + L1.h + 4}V${BUS.y - 4}`));
      } else {
        parts.push(arrow(`ml${i}`, `M${col.mid} ${MASTER.y + MASTER.h + 4}V${BUS.y - 4}`, true));
        parts.push(text(col.mid + 8, L1.y + L1.h / 2 + 4, "no cache", "sw-rest"));
      }
    });
    const owners = state.masters.filter((m) => m.owns !== null).map((m) => `${m.name}'s request holds ${hex(m.owns)}`);
    const waiting = state.masters.filter((m) => m.blocked === "line").map((m) => `${m.name} waits`);
    parts.push(box("bus", "path", BUS, "Interconnect", "Interconnect", text(BUS.x + 150, BUS.y + 19, [...owners, ...waiting].join(", ") || "no request at the LLC", "sw-value")));
    parts.push(arrow("bl", `M${LLC.x + LLC.w / 2} ${BUS.y + BUS.h + 4}V${LLC.y - 4}`));
    parts.push(arrow("lm", `M${LLC.x + LLC.w + 4} ${LLC.y + LLC.h / 2}H${MEMORY.x - 4}`));
    const sharers = focus === null ? null : holders(state.focus.sharers, c.cpus);
    parts.push(box("filter", "state", FILTER, "Snoop filter", "Snoop filter",
      text(FILTER.x + 14, FILTER.y + 44, !c.filter ? "off: snoops every L1" : focus === null ? "which L1s hold a line" : `${hex(focus)}: ${sharers.length ? list(sharers) : "no L1"}`, "sw-value")));
    parts.push(this.llc(focus, state, box));
    const stale = focus !== null && state.focus.memory !== state.focus.latest;
    parts.push(box("mem", "host", MEMORY, "Memory", "Memory", text(MEMORY.x + 14, MEMORY.y + 44, focus === null ? "256K" : `${hex(focus)}: ${stale ? "out of date" : "up to date"}`, stale ? "sw-value sw-stale" : "sw-value")));

    this.root.replaceChildren(this.root.firstChild, ...parts);
    this.root.classList.toggle("sw-still", still);
    return end;
  }

  clip(s, width) {
    const fit = Math.floor(width / 7.8);
    return s.length > fit ? `${s.slice(0, fit - 1)}…` : s;
  }

  /** What a master is doing, in a few words. */
  doing(m, state) {
    if (m.phase === "finished") return "done";
    const statement = (this.lines[m.line - 1] ?? "").split("#")[0].trim().split(/\s+/).slice(1).join(" ");
    if (m.blocked === "line") return `waits for ${hex(m.waits_for)}`;
    if (m.blocked === "way") return "waits for an LLC way";
    // A wait in the program shows as a start that is still to come.
    const first = m.cpu ? state.config.latency.l1 : state.config.latency.hop;
    const fresh = m.phase === (m.cpu ? "l1_lookup" : "request") && m.owns === null;
    return fresh && m.due > state.now + first ? `from tick ${m.due - first}: ${statement}` : statement;
  }

  /** The ways of the set the step's line falls in, each with its MESI state. */
  l1(i, col, focus, state, box) {
    const shape = state.config.l1;
    const set = focus === null ? null : (focus >> shape.offset_bits) & (shape.sets - 1);
    const lines = state.l1s[i].filter((l) => l.set === set);
    const cell = Math.min(30, (col.w - 28) / shape.ways);
    const cells = [...Array(shape.ways).keys()].map((w) => {
      const line = lines.find((l) => l.way === w);
      const x = col.x + 14 + w * cell;
      const st = line?.state ?? "invalid";
      return svg("g", { class: `sw-way sw-${st}${line && line.addr === focus ? " sw-focus" : ""}` },
        svg("rect", { x, y: L1.y + 32, width: cell - 3, height: 24, rx: 3 }),
        cell >= 14 && text(x + (cell - 3) / 2, L1.y + 48, LETTERS[st], "sw-letter", "middle"));
    });
    return box(`l1${i}`, "state", { x: col.x, y: L1.y, w: col.w, h: L1.h }, "L1", `L1 of ${state.masters[i].name}`,
      text(col.x + col.w - 10, L1.y + 20, `${shape.bytes / 1024 >= 1 ? `${shape.bytes / 1024}K` : shape.bytes} ${shape.ways}-way`, "sw-rest", "end"),
      set === null ? text(col.x + 14, L1.y + 48, "empty", "sw-rest") : cells,
      set !== null && text(col.x + 14, L1.y + 72, `set ${set}`, "sw-rest"));
  }

  llc(focus, state, box) {
    const shape = state.config.llc;
    const set = focus === null ? null : (focus >> shape.offset_bits) & (shape.sets - 1);
    const lines = state.llc.filter((l) => l.set === set);
    const cell = Math.min(64, (LLC.w - 150) / shape.ways);
    const cells = [...Array(shape.ways).keys()].map((w) => {
      const line = lines.find((l) => l.way === w);
      const x = LLC.x + 14 + w * cell;
      return svg("g", { class: `sw-way ${line ? (line.dirty ? "sw-dirty" : "sw-clean") : "sw-invalid"}${line && line.addr === focus ? " sw-focus" : ""}` },
        svg("rect", { x, y: LLC.y + 32, width: cell - 3, height: 24, rx: 3 }),
        line && cell >= 40 && text(x + (cell - 3) / 2, LLC.y + 48, line.addr.toString(16).toUpperCase(), "sw-letter", "middle"));
    });
    const c = state.config;
    return box("llc", "state", LLC, "Shared LLC", "Shared LLC",
      text(LLC.x + LLC.w - 10, LLC.y + 20, `${shape.bytes / 1024}K ${shape.ways}-way, ${c.inclusive ? "inclusive" : "not inclusive"}`, "sw-rest", "end"),
      set === null ? text(LLC.x + 14, LLC.y + 48, "the point every request for a line passes", "sw-rest") : [cells, text(LLC.x + LLC.w - 10, LLC.y + 48, `set ${set}`, "sw-rest", "end")]);
  }
}
