// SPDX-License-Identifier: MIT

// The drawing: the masters along the top, an L1 under each CPU, the
// interconnect, and the LLC with its snoop filter and memory at the bottom.
// With translation on, an MMU sits between each CPU and its L1, and one SMMU
// in front of the DMA engines.
// At rest every block shows its state in grey. A step lights what it passes
// through, in order, and leaves one block solid.

import { pressable, svg } from "./elements.js";
import { hex, holders, LETTERS, list, plural, PROTOCOLS, RACES, value } from "./words.js";

const WIDTH = 1416;
const STAGE_MS = 200;
const MASTER = { y: 12, h: 54 };
// An L1 lists this many ways of a set, one a row; a wider set says how many
// more there are.
const ROWS = 4;
const ROW = 20;

/** Where the blocks go: an L1 is as tall as the ways it lists, and the MMUs
    take a row of their own. */
// With this many masters or fewer, each column is wide enough to put a CPU's
// MMU beside its L1 and the SMMU where a DMA engine has no cache, so
// translation costs the drawing no height. With more, they take a row of
// their own above the L1s.
const BESIDE = 3;

function layout(ways, translate, beside) {
  const rows = Math.min(ways, ROWS) + (ways > ROWS ? 1 : 0);
  const MMU = { y: 100, h: 46 };
  const L1 = { y: translate && !beside ? MMU.y + MMU.h + 30 : 100, h: 32 + rows * ROW + 24 };
  if (beside) Object.assign(MMU, { y: L1.y, h: L1.h });
  const BUS = { x: 20, y: L1.y + L1.h + 36, w: WIDTH - 40, h: 28 };
  const y = BUS.y + BUS.h + 34;
  return { MMU, L1, BUS, FILTER: { x: 120, y, w: 250, h: 66 }, LLC: { x: 390, y, w: 620, h: 112 }, MEMORY: { x: 1060, y, w: 300, h: 66 }, height: y + 122 };
}

const text = (x, y, content, className, anchor = "start") => svg("text", { x, y, class: className, "text-anchor": anchor }, content);

/** Where each master's column is. */
function columns(n, wide) {
  const w = Math.min(wide ? 440 : 280, (WIDTH - 40) / n);
  const left = (WIDTH - n * w) / 2;
  return [...Array(n).keys()].map((i) => ({ x: left + i * w + 10, w: w - 20, mid: left + i * w + w / 2 }));
}

/** What a step passes through, in order: [block or arrow id, kind]. The last
    block marked "peak" turns solid. */
export function walkOf(state) {
  const parts = [];
  const add = (...ids) => ids.forEach((id) => parts.push(id));
  const cpu = (i) => state.masters[i].cpu;
  const via = (i) => state.masters[i].translated;
  // The MMU or SMMU translating for a master.
  const unit = (i) => (cpu(i) ? `mmu${i}` : "smmu");
  const down = (i) => (cpu(i) ? (via(i) ? [`mmu${i}`, `tl${i}`, `l1${i}`] : [`ml${i}`, `l1${i}`]) : [`ml${i}`]);
  const toHome = (i) => (cpu(i) ? [`lb${i}`, "bus", "bl", "llc"] : via(i) ? ["smmu", `ts${i}`, "bus", "bl", "llc"] : [`ml${i}`, "bus", "bl", "llc"]);
  const fromHome = (i) => (cpu(i) ? ["bl", "bus", `lb${i}`, `l1${i}`] : via(i) ? ["bl", "bus", `ts${i}`, "smmu", `ml${i}`, `m${i}`] : ["bl", "bus", `ml${i}`, `m${i}`]);
  let peak = null;
  for (const n of state.notes) {
    const i = n.master;
    switch (n.kind) {
      case "l1_hit": case "l1_miss": add(...(via(i) || n.level != null ? [] : [`m${i}`]), ...down(i)); peak = `l1${i}`; break;
      case "tlb_hit": case "tlb_miss": add(`m${i}`, `ml${i}`, unit(i)); peak = unit(i); break;
      case "walk_cache_hit": case "walk_read": case "tlb_fill": case "walk_dropped": add(unit(i)); peak = unit(i); break;
      case "walk_step": add(...(cpu(i) ? [`l1${i}`, `tl${i}`, `mmu${i}`] : ["bl", "bus", `ts${i}`, "smmu"])); peak = unit(i); break;
      case "fault": add(unit(i), `ml${i}`, `m${i}`); peak = unit(i); break;
      case "drain_waits": add(`m${i}`, ...(n.domain === "smmu" ? ["smmu"] : state.masters.map((m, c) => m.cpu && `mmu${c}`).filter(Boolean))); peak = n.domain === "smmu" ? "smmu" : `mmu${i}`; break;
      case "invalidate":
        if (n.domain === "smmu") { add(`m${i}`, `ml${i}`, `mmu${i}`, `tl${i}`, `l1${i}`, `lb${i}`, "bus", "smmu"); peak = "smmu"; }
        else { add(`m${i}`, ...state.masters.map((m, c) => m.cpu && `mmu${c}`).filter(Boolean)); peak = `mmu${i}`; }
        break;
      case "invalidate_done": add(`m${i}`); peak = `m${i}`; break;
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
  return { order: [...new Set(parts)], peak, fault: state.notes.some((n) => n.wrong || n.stale), held: state.notes.some((n) => n.kind === "waits" || n.kind === "way_waits" || n.kind === "drain_waits") };
}

export class Stage {
  constructor({ onBlock }) {
    this.onBlock = onBlock;
    this.root = svg("svg", { class: "sw-stage", viewBox: `0 0 ${WIDTH} 400`, role: "group", "aria-label": "The masters at the top, the interconnect, and the shared LLC with memory at the bottom" },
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
    const beside = c.translate && state.masters.length <= BESIDE;
    this.at = layout(c.l1.ways, c.translate, beside);
    const { MMU, L1, BUS, FILTER, LLC, MEMORY } = this.at;
    this.root.setAttribute("viewBox", `0 0 ${WIDTH} ${this.at.height}`);
    const cols = columns(state.masters.length, beside);
    const focus = state.focus?.addr ?? null;
    const lit = (id) => when.has(id);
    const style = (id) => `--at:${when.get(id) ?? 0}ms;--end:${end}ms`;
    const cls = (id, role) => `sw-block sw-${role}${lit(id) ? " sw-lit" : ""}${id === walk.peak ? ` sw-peak${walk.fault ? " sw-fault" : walk.held && (id === "llc" || id === "smmu" || id.startsWith("mmu")) ? " sw-held" : ""}` : ""}`;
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
      if (m.cpu && beside) {
        // The MMU on the left of the L1 row, the L1 on the right: the
        // master's request goes down into the MMU and across to the L1.
        const left = { x: col.x, w: Math.round(col.w * 0.42) };
        left.mid = left.x + left.w / 2;
        const right = { x: left.x + left.w + 36, w: col.w - left.w - 36 };
        right.mid = right.x + right.w / 2;
        parts.push(arrow(`ml${i}`, `M${left.mid} ${MASTER.y + MASTER.h + 4}V${MMU.y - 4}`));
        parts.push(this.mmu(i, left, state, box));
        parts.push(arrow(`tl${i}`, `M${left.x + left.w + 4} ${L1.y + L1.h / 2}H${right.x - 4}`));
        parts.push(this.l1(i, right, focus, state, box));
        parts.push(arrow(`lb${i}`, `M${right.mid} ${L1.y + L1.h + 4}V${BUS.y - 4}`));
      } else if (m.cpu) {
        if (c.translate) {
          parts.push(arrow(`ml${i}`, `M${col.mid} ${MASTER.y + MASTER.h + 4}V${MMU.y - 4}`));
          parts.push(this.mmu(i, col, state, box));
          parts.push(arrow(`tl${i}`, `M${col.mid} ${MMU.y + MMU.h + 4}V${L1.y - 4}`));
        } else parts.push(arrow(`ml${i}`, `M${col.mid} ${MASTER.y + MASTER.h + 4}V${L1.y - 4}`));
        parts.push(this.l1(i, col, focus, state, box));
        parts.push(arrow(`lb${i}`, `M${col.mid} ${L1.y + L1.h + 4}V${BUS.y - 4}`));
      } else if (m.translated) {
        parts.push(arrow(`ml${i}`, `M${col.mid} ${MASTER.y + MASTER.h + 4}V${MMU.y - 4}`, true));
        parts.push(arrow(`ts${i}`, `M${col.mid} ${MMU.y + MMU.h + 4}V${BUS.y - 4}`, true));
        if (!beside) parts.push(text(col.mid + 8, L1.y + L1.h / 2 + 4, "no cache", "sw-rest"));
      } else {
        parts.push(arrow(`ml${i}`, `M${col.mid} ${MASTER.y + MASTER.h + 4}V${BUS.y - 4}`, true));
        parts.push(text(col.mid + 8, L1.y + L1.h / 2 + 4, c.translate ? "no cache, bypasses the SMMU" : "no cache", "sw-rest"));
      }
    });
    // One SMMU, across the columns of the DMA engines it translates for.
    const through = state.masters.map((m, i) => (!m.cpu && m.translated ? i : -1)).filter((i) => i >= 0);
    if (through.length > 0) parts.push(this.smmu(cols[through[0]].x, cols[through.at(-1)].x + cols[through.at(-1)].w, state, box));
    const owners = state.masters.filter((m) => m.owns !== null).map((m) => `${m.name}'s request holds ${hex(m.owns)}`);
    const waiting = state.masters.filter((m) => m.blocked === "line").map((m) => `${m.name} waits`);
    parts.push(box("bus", "path", BUS, "Interconnect", "Interconnect", text(BUS.x + BUS.w - 10, BUS.y + 19, PROTOCOLS[c.protocol], "sw-rest", "end"), text(BUS.x + 150, BUS.y + 19, [...owners, ...waiting].join(", ") || `no request at the ${c.shared_llc ? "LLC" : "home"}`, "sw-value")));
    parts.push(arrow("bl", `M${LLC.x + LLC.w / 2} ${BUS.y + BUS.h + 4}V${LLC.y - 4}`));
    parts.push(arrow("lm", `M${LLC.x + LLC.w + 4} ${MEMORY.y + MEMORY.h / 2}H${MEMORY.x - 4}`));
    const sharers = focus === null ? null : holders(state.focus.sharers, c.cpus);
    parts.push(box("filter", "state", FILTER, "Snoop filter", "Snoop filter",
      text(FILTER.x + 14, FILTER.y + 44, !c.filter ? "off: snoops every L1" : focus === null ? "which L1s hold a line" : `${hex(focus)}: ${sharers.length ? list(sharers) : "no L1"}`, "sw-value")));
    parts.push(this.llc(focus, state, box));
    const stale = focus !== null && state.focus.memory !== state.focus.latest;
    const tables = state.translation?.tables ?? [];
    const low = tables.length ? Math.min(...tables.map((t) => t.addr)) : null;
    parts.push(box("mem", "host", MEMORY, "Memory", "Memory", text(MEMORY.x + 14, MEMORY.y + 44, focus === null ? "256K" : `${hex(focus)}: ${stale ? "older than a cached copy" : "up to date"}`, "sw-value"),
      low !== null && text(MEMORY.x + MEMORY.w - 10, MEMORY.y + 20, `tables ${hex(low)} up`, "sw-rest", "end")));

    this.root.replaceChildren(this.root.firstChild, ...parts);
    this.root.classList.toggle("sw-still", still);
    return end;
  }

  /** What a translation unit is doing in this step, in a few words. */
  translating(notes, ids, state) {
    const n = [...notes].reverse().find((x) => ids.includes(x.master) && ["tlb_hit", "tlb_miss", "walk_cache_hit", "walk_read", "walk_step", "tlb_fill", "fault", "walk_dropped", "drain_waits", "invalidate"].includes(x.kind));
    const busy = state.masters.find((m, i) => ids.includes(i) && m.walk);
    if (!n) return busy ? `walking ${hex(busy.va)}: level ${busy.walk.level}` : null;
    const v = n.va != null ? hex(n.va) : "";
    switch (n.kind) {
      case "tlb_hit": return `hit: ${v} → ${hex(n.addr)}${n.stale ? ", stale" : n.outdated ? ", old" : ""}`;
      case "tlb_miss": case "walk_read": case "walk_cache_hit": return `walking ${v}: level ${n.kind === "walk_cache_hit" ? n.level + 1 : n.level ?? 0}`;
      case "walk_step": return `walking ${v}: level ${n.level} read`;
      case "tlb_fill": return `fill: ${v} → ${hex(n.addr)}${n.stale ? ", stale" : n.outdated ? ", old" : ""}`;
      case "fault": return `${v}: ${n.fault === "permission" ? "read-only, fault" : `fault at level ${n.level}`}`;
      case "walk_dropped": return `${v}: fill dropped, walks again`;
      case "drain_waits": return n.value != null ? "invalidate waits for walks" : `${v}: waits for a drain`;
      case "invalidate": return `invalidated ${n.value === 1 ? "1 entry" : `${n.value} entries`}`;
    }
    return null;
  }

  mmu(i, col, state, box) {
    const { MMU } = this.at;
    const tlb = state.translation.mmus[i].tlb;
    const doing = this.translating(state.notes, [i], state);
    return box(`mmu${i}`, "state", { x: col.x, y: MMU.y, w: col.w, h: MMU.h }, "MMU", `MMU of ${state.masters[i].name}`,
      text(col.x + col.w - 10, MMU.y + 20, `TLB ${tlb.length} of ${state.config.tlb}`, "sw-rest", "end"),
      this.inside(col, doing, tlb, state.translation.pending.cpus));
  }

  /** A translation unit's news, and, when its box is tall enough, the pages
      its TLB holds. A tall box splits its news after the address. An entry
      the tables no longer give is old while its page waits for an
      invalidate, and stale after. */
  inside({ x, w }, doing, tlb, waiting) {
    const { MMU } = this.at;
    const fit = (s) => this.clip(s, w - 24);
    if (MMU.h < 80) return text(x + 14, MMU.y + 38, fit(doing ?? (tlb.length ? `holds ${plural(tlb.length, "page")}` : "TLB empty")), doing ? "sw-value" : "sw-rest");
    const news = doing === null ? [] : doing.length * 7.8 > w - 24 && doing.includes(": ") ? doing.split(/: (.*)/s).slice(0, 2) : [doing];
    const room = Math.floor((MMU.h - 46 - news.length * ROW) / ROW);
    const shown = tlb.length > room ? Math.max(room - 1, 0) : tlb.length;
    let y = MMU.y + 42;
    const out = news.map((s) => { const t = text(x + 14, y, fit(s), "sw-value"); y += ROW; return t; });
    if (news.length) y += 4;
    if (tlb.length === 0) out.push(text(x + 14, y, "TLB empty", "sw-rest"));
    tlb.slice(0, shown).forEach((e) => { out.push(text(x + 14, y, fit(`${hex(e.va)} → ${hex(e.pa)}${e.current ? "" : waiting.includes(e.va) ? ", old" : ", stale"}`), e.current ? "sw-rest" : "sw-value sw-miss")); y += ROW; });
    if (shown < tlb.length) out.push(text(x + 14, y, `${tlb.length - shown} more`, "sw-rest"));
    return out;
  }

  smmu(left, right, state, box) {
    const { MMU } = this.at;
    const t = state.translation;
    const ids = state.masters.map((m, i) => (!m.cpu && m.translated ? i : -1)).filter((i) => i >= 0);
    const doing = this.translating(state.notes, ids, state);
    const w = right - left;
    const events = t.events.length;
    return box("smmu", "state", { x: left, y: MMU.y, w, h: MMU.h }, "SMMU", "SMMU",
      text(right - 10, MMU.y + 20, this.clip(`TLB ${t.smmu.tlb.length} of ${state.config.tlb}${events ? `, ${plural(events, "event")}` : ""}${w > 400 ? `, ${t.own_io ? "own tables" : "the CPUs' tables"}, ${RACES[state.config.walk_race]}` : ""}`, w - 70), "sw-rest", "end"),
      this.inside({ x: left, w }, doing, t.smmu.tlb, t.pending.smmu));
  }

  clip(s, width) {
    const fit = Math.floor(width / 7.8);
    return s.length > fit ? `${s.slice(0, fit - 1)}…` : s;
  }

  /** What a master is doing, in a few words: what it just finished, if
      that is this step's news. */
  doing(m, state) {
    const i = state.masters.indexOf(m);
    const done = state.notes.find((n) => n.master === i && ["load_done", "store_done", "dma_read_done", "dma_write_done", "invalidate_done"].includes(n.kind));
    if (done) {
      const v = done.value != null && value(done.value);
      const a = hex(done.va ?? done.addr);
      if (done.desc != null) return `remap ${a}: done`;
      return { load_done: `load ${a}: got ${v}`, store_done: `store ${a} ${v}: done`, dma_read_done: `read ${a}: got ${v}, ...`, dma_write_done: `write ${a}: done`, invalidate_done: `invalidate ${a}: done` }[done.kind];
    }
    if (state.notes.some((n) => n.master === i && n.kind === "fault")) return "fault: on to the next";
    if (m.phase === "finished") return "done";
    const statement = (this.lines[m.line - 1] ?? "").split("#")[0].trim().split(/\s+/).slice(1).join(" ");
    if (m.blocked === "line") return `waits for ${hex(m.waits_for)}`;
    if (m.blocked === "way") return "waits for an LLC way";
    if (m.blocked === "drain") return m.phase === "invalidate" ? "waits for walks in flight" : "waits for an invalidate";
    // A wait in the program shows as a start that is still to come.
    const l = state.config.latency;
    const first = { translate: l.tlb, l1_lookup: l.l1, request: l.hop, invalidate: l.hop }[m.phase];
    const fresh = first !== undefined && m.owns === null && m.walk === null;
    return fresh && m.due > state.now + first ? `from tick ${m.due - first}: ${statement}` : statement;
  }

  /** The ways of the set the step's line falls in: each way's line and its
      MESI state, and the way a miss would take next. */
  l1(i, col, focus, state, box) {
    const { L1 } = this.at;
    const shape = state.config.l1;
    // The address this L1 looked up in this step, if it did.
    const look = state.notes.find((n) => n.master === i && (n.kind === "l1_hit" || n.kind === "l1_miss"));
    const about = look?.addr ?? focus;
    const set = about === null ? null : (about >>> shape.offset_bits) & (shape.sets - 1);
    const lines = state.l1s[i].filter((l) => l.set === set);
    const full = lines.length === shape.ways;
    const shown = Math.min(shape.ways, ROWS);
    const rows = [...Array(shown).keys()].map((w) => {
      const line = lines.find((l) => l.way === w);
      const y = L1.y + 30 + w * ROW;
      const st = line?.state ?? "invalid";
      return svg("g", { class: `sw-way sw-${st}${line && line.addr === state.focus?.addr ? " sw-focus" : ""}` },
        svg("rect", { x: col.x + 14, y, width: 20, height: 16, rx: 3 }),
        text(col.x + 24, y + 12, LETTERS[st], "sw-letter", "middle"),
        text(col.x + 42, y + 12, line ? hex(line.addr) : "empty", line ? "sw-value" : "sw-rest"),
        full && line?.next && text(col.x + col.w - 10, y + 12, "next out", "sw-rest", "end"));
    });
    const more = shape.ways > ROWS && text(col.x + 14, L1.y + 30 + ROWS * ROW + 12, `${shape.ways - ROWS} more ways in the L1 tab`, "sw-rest");
    const bottom = L1.y + L1.h - 10;
    const cut = (a) => `tag ${hex(shape.offset_bits + shape.set_bits >= 32 ? 0 : a >>> (shape.offset_bits + shape.set_bits))}, set ${set}, offset ${a & ((1 << shape.offset_bits) - 1)}`;
    const head = look ? text(col.x + col.w - 10, L1.y + 20, look.kind === "l1_hit" ? "hit" : look.request === "upgrade" ? "needs an upgrade" : "miss", look.kind === "l1_hit" ? "sw-value sw-hit" : "sw-value sw-miss", "end")
      : text(col.x + col.w - 10, L1.y + 20, `${shape.bytes >= 1024 ? `${shape.bytes / 1024}K` : shape.bytes}, ${shape.ways}-way`, "sw-rest", "end");
    return box(`l1${i}`, "state", { x: col.x, y: L1.y, w: col.w, h: L1.h }, "L1", `L1 of ${state.masters[i].name}`, head,
      set === null ? text(col.x + 14, L1.y + 46, state.l1s[i].length ? `${plural(state.l1s[i].length, "line")}, none this step's` : "empty", "sw-rest") : [rows, more, text(col.x + 14, bottom, this.clip(look ? cut(look.addr) : `set ${set}`, col.w - 24), "sw-rest")]);
  }

  llc(focus, state, box) {
    const { LLC } = this.at;
    if (!state.config.shared_llc) return box("llc", "state", LLC, "Home, no shared cache", "Home, no shared cache",
      text(LLC.x + 14, LLC.y + 48, "takes the requests for each line in order, and keeps no data", "sw-rest"),
      text(LLC.x + 14, LLC.y + 72, "dirty data an L1 gives up goes to memory", "sw-rest"));
    const shape = state.config.llc;
    const set = focus === null ? null : (focus >> shape.offset_bits) & (shape.sets - 1);
    const lines = state.llc.filter((l) => l.set === set);
    const cell = Math.min(72, (LLC.w - 150) / shape.ways);
    const cells = [...Array(shape.ways).keys()].map((w) => {
      const line = lines.find((l) => l.way === w);
      const x = LLC.x + 14 + w * cell;
      return svg("g", { class: `sw-way ${line ? (line.dirty ? "sw-dirty" : "sw-clean") : "sw-invalid"}${line && line.addr === focus ? " sw-focus" : ""}` },
        svg("rect", { x, y: LLC.y + 32, width: cell - 3, height: 24, rx: 3 }),
        line && cell >= 48 && text(x + (cell - 3) / 2, LLC.y + 48, hex(line.addr), "sw-letter", "middle"));
    });
    const c = state.config;
    // Every set at once, a column of ways each, so that lines outside the
    // step's set stay in view.
    const top = LLC.y + 70;
    const room = LLC.w - 150;
    const map = shape.sets <= room / 4
      ? (() => {
        const w = Math.min(16, room / shape.sets);
        const h = 30 / shape.ways;
        return [text(LLC.x + 14, top + 20, `all ${shape.sets} sets`, "sw-rest"),
          [...Array(shape.sets).keys()].map((n) => svg("g", { class: `sw-set-column${n === set ? " sw-focus-set" : ""}` },
            n === set && svg("rect", { x: LLC.x + 136 + n * w - 1.5, y: top - 1.5, width: w + 0.5, height: 33, class: "sw-set-frame" }),
            [...Array(shape.ways).keys()].map((way) => {
              const line = state.llc.find((l) => l.set === n && l.way === way);
              return svg("rect", { x: LLC.x + 136 + n * w, y: top + way * h, width: w - 2, height: Math.max(1, h - 1), class: `sw-dot ${line ? (line.dirty ? "sw-dirty" : "sw-clean") : "sw-invalid"}` });
            })))];
      })()
      : text(LLC.x + 14, top + 20, `${plural(state.llc.length, "line")} held across its ${shape.sets} sets`, "sw-rest");
    return box("llc", "state", LLC, "Shared LLC", "Shared LLC", map,
      text(LLC.x + LLC.w - 10, LLC.y + 20, `${shape.bytes / 1024}K ${shape.ways}-way, ${c.inclusive ? "inclusive" : "not inclusive"}`, "sw-rest", "end"),
      set === null ? text(LLC.x + 14, LLC.y + 48, "the point every request for a line passes", "sw-rest") : [cells, text(LLC.x + LLC.w - 10, LLC.y + 48, `set ${set}, this step's`, "sw-rest", "end")]);
  }
}
