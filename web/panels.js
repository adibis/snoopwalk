// SPDX-License-Identifier: MIT

// The state behind the drawing, one structure at a time.

import { el } from "./elements.js";
import { cpuName, dirty, hex, holders, LETTERS, list, plural, POLICIES, shape, STATES } from "./words.js";

const empty = (text) => el("p", { class: "sw-empty" }, text);
const heading = (title, hint) => el("h4", {}, title, hint && el("span", {}, hint));
const column = (title, hint, ...rows) => el("div", { class: "sw-column" }, heading(title, hint), rows);

/** A field, and what it was when the step began if that differs. */
function row(name, now, was = now, bad = false) {
  const changed = String(now) !== String(was);
  return el("div", { class: `sw-row${changed ? " sw-changed" : ""}${bad ? " sw-fault" : ""}` }, el("span", {}, name), el("span", {}, changed && [el("s", {}, String(was)), " → "], String(now)));
}

/** What the whole run came to, for the About tab and for comparing runs. */
export function results(states) {
  const end = states.at(-1);
  const t = end.totals;
  const sum = (key) => end.masters.reduce((n, m) => n + m.counters[key], 0);
  return {
    "ends at tick": end.now,
    "steps": states.length - 1,
    "L1 hits": sum("hits"),
    "L1 misses": sum("misses"),
    "upgrades": sum("upgrades"),
    "snoops": t.snoops,
    "snoops that found nothing": t.snoops_empty,
    "snoops the filter spared": t.snoops_skipped,
    "snoops that sent data straight to the requester": t.forwards,
    "back-invalidations": t.back_invalidations,
    "LLC hits": t.llc_hits,
    "LLC misses": t.llc_misses,
    "memory reads": t.memory_reads,
    "memory writes": t.memory_writes,
    "waits at the LLC": sum("waits"),
    "upgrades that lost": t.upgrades_lost,
    "write backs too late": t.stale_write_backs,
  };
}

function about({ note, links = [], states, original, onTry, onUndo, onDifference }) {
  const now = results(states);
  const was = original ?? now;
  const always = ["ends at tick", "L1 misses"];
  const rows = Object.keys(now).filter((name) => always.includes(name) || now[name] !== 0 || was[name] !== 0);
  return [el("div", { class: "sw-columns sw-about" },
    note && column("What to watch", null, el("p", {}, note.watch)),
    note && column("Try this", null, note.try.map((t, i) => el("div", { class: "sw-try" }, el("button", { type: "button", "data-key": `try ${i}`, "aria-label": `Apply: ${t.say}`, onclick: () => onTry(t) }, "Apply"), el("p", {}, t.say)))),
    column("The whole run", original ? "as written → as changed" : null,
      rows.map((name) => row(name, now[name], was[name])),
      !original && links.length > 0 && [heading("Read more"), el("ul", { class: "sw-links" }, links.map(({ title, href }) => el("li", {}, el("a", { href }, title))))],
      original && el("div", { class: "sw-after" }, onDifference && el("button", { type: "button", "data-key": "difference", onclick: onDifference }, "Go to the first difference"), el("button", { type: "button", "data-key": "undo", onclick: onUndo }, "Undo"))))];
}

/** Where one line is: every copy, and which is the latest. */
function line({ before, after }) {
  const focus = after.focus;
  if (!focus) return [empty("Step to see where a line is. This tab follows the line each step is about.")];
  const c = after.config;
  const a = focus.addr;
  const copyIn = (s, i) => s.l1s[i].find((l) => l.addr === a);
  const llcOf = (s) => s.llc.find((l) => l.addr === a);
  const word = (data) => (data ? hex(parseInt(data.slice(0, 8).match(/../g).reverse().join(""), 16)) : "");
  const l1Rows = [...Array(c.cpus).keys()].map((i) => {
    const now = copyIn(after, i);
    const was = copyIn(before, i);
    return row(`${cpuName(i)}'s L1`, now ? `${STATES[now.state]}, set ${now.set} way ${now.way}` : "no copy", was ? `${STATES[was.state]}, set ${was.set} way ${was.way}` : "no copy");
  });
  const inLlc = llcOf(after);
  const wasLlc = llcOf(before);
  // An LLC copy that differs from the latest is either behind an Owned L1
  // copy, under MOESI, or a way just taken whose data is still to come.
  const llcSays = (l, s) => {
    if (!l) return "no copy";
    const behind = s.focus?.addr === a && l.data !== s.focus.latest;
    const owned = [...Array(c.cpus).keys()].some((i) => dirty(copyIn(s, i)?.state));
    return `${behind ? (owned ? `${l.dirty ? "dirty" : "clean"}, out of date` : "waiting for its data") : l.dirty ? "dirty" : "clean"}, set ${l.set} way ${l.way}`;
  };
  const newest = [...Array(c.cpus).keys()].find((i) => dirty(copyIn(after, i)?.state));
  const victims = after.masters.filter((m) => m.victim?.addr === a);
  const carried = victims.find((m) => dirty(m.victim.state) && !m.victim.taken);
  const where = newest !== undefined ? `${cpuName(newest)}'s L1, ${STATES[copyIn(after, newest).state]}` : carried ? `${carried.name}'s write back, on its way` : inLlc?.dirty ? "the LLC, dirty" : "memory";
  return [el("div", { class: "sw-columns" },
    column(`Copies of ${hex(a)}`, `${c.line}-byte line`, l1Rows,
      victims.map((m) => row(`write back from ${m.name}`, m.victim.taken ? "taken by a snoop" : `on its way, ${STATES[m.victim.state]}`))),
    column("At the LLC", null,
      row("LLC", llcSays(inLlc, after), llcSays(wasLlc, before)),
      row("snoop filter", c.filter ? list(holders(focus.sharers, c.cpus)) || "no L1" : "off"),
      row("memory", focus.memory === focus.latest ? "up to date" : "out of date", undefined, false)),
    column("The latest data", null,
      row("is in", where),
      row("first word", word(focus.latest)),
      focus.memory !== focus.latest && row("memory's first word", word(focus.memory))))];
}

function bits(n, width) {
  return width === 0 ? "" : n.toString(2).padStart(width, "0");
}

/** How the step's address is cut up by each cache. */
function address({ after }) {
  const note = after.notes.find((n) => n.kind === "l1_hit" || n.kind === "l1_miss") ?? after.notes[0];
  if (!note) return [empty("Step to see how an address is cut into tag, set and offset.")];
  const a = note.addr;
  const split = (name, s) => {
    const offset = a & ((1 << s.offset_bits) - 1);
    const set = (a >>> s.offset_bits) & (s.sets - 1);
    const tag = s.offset_bits + s.set_bits >= 32 ? 0 : a >>> (s.offset_bits + s.set_bits);
    return el("div", { class: "sw-split" },
      heading(name, shape(s)),
      el("div", { class: "sw-fields" },
        el("span", { class: "sw-tag" }, el("b", {}, bits(tag, s.tag_bits)), el("small", {}, `tag ${hex(tag)}, ${s.tag_bits} bits`)),
        s.set_bits > 0 && el("span", { class: "sw-set" }, el("b", {}, bits(set, s.set_bits)), el("small", {}, `set ${set}, ${s.set_bits} bits`)),
        el("span", { class: "sw-offset" }, el("b", {}, bits(offset, s.offset_bits)), el("small", {}, `offset ${offset}, ${s.offset_bits} bits`))));
  };
  const c = after.config;
  return [heading(`${hex(a)}, as each cache cuts it`, `${c.line}-byte lines`), split("Each L1", c.l1), split("The LLC", c.llc),
    el("p", { class: "sw-hint" }, "Two addresses with the same set bits compete for that set's ways, however far apart they are.")];
}

/** A cache as sets and ways: the sets in use, and the one this step touched. */
function grid(lines, s, touched, cell, rows) {
  const used = new Set(lines.map((l) => l.set));
  if (touched !== null) used.add(touched);
  const sets = [...used].sort((x, y) => x - y);
  const shown = sets.length > rows ? sets.filter((x) => Math.abs(x - touched) < rows) : sets;
  if (shown.length === 0) return [empty("Empty: no line has been loaded yet.")];
  return [
    el("table", { class: "sw-grid" },
      el("thead", {}, el("tr", {}, el("th", {}, "set"), [...Array(s.ways).keys()].map((w) => el("th", {}, `way ${w}`)))),
      el("tbody", {}, shown.slice(0, rows).map((set) => el("tr", { class: set === touched ? "sw-touched" : "" },
        el("th", {}, String(set)),
        [...Array(s.ways).keys()].map((w) => cell(lines.find((l) => l.set === set && l.way === w))))))),
    el("p", { class: "sw-hint" }, `${plural(used.size - (lines.some((l) => l.set === touched) || touched === null ? 0 : 1), "set")} of ${s.sets} in use. ${POLICIES[s.policy]}: the number is the line's place in use order, 0 the oldest; next marks the way a miss in a full set would take.`),
  ];
}

function l1({ after, h, rows }) {
  const s = after.config.l1;
  const note = after.notes.find((n) => (n.master === h && n.set != null && ["l1_hit", "l1_miss", "l1_victim", "fill"].includes(n.kind)) || (n.target === h && n.kind !== "waits"));
  const touched = note ? (note.addr >> s.offset_bits) & (s.sets - 1) : null;
  const cell = (l) => el("td", { class: l ? `sw-${l.state}` : "sw-invalid" }, l ? [el("b", {}, LETTERS[l.state]), ` ${hex(l.addr)} `, el("small", {}, `${l.age}${l.next ? " next" : ""}`)] : "");
  return [heading(`L1 of ${cpuName(h)}`, shape(s)), grid(after.l1s[h], s, touched, cell, rows)];
}

function llc({ after, rows }) {
  const s = after.config.llc;
  const c = after.config;
  const note = after.notes.find((n) => n.kind.startsWith("llc") || n.kind === "accepted");
  const touched = note ? (note.addr >> s.offset_bits) & (s.sets - 1) : null;
  const cell = (l) => el("td", { class: l ? (l.dirty ? "sw-dirty" : "sw-clean") : "sw-invalid" }, l ? [`${hex(l.addr)} `, el("small", {}, `${l.dirty ? "dirty " : ""}${holders(l.sharers, c.cpus).map((n) => n.slice(3)).join("")} ${l.age}${l.next ? " next" : ""}`)] : "");
  return [heading("Shared LLC", `${shape(s)}, ${c.inclusive ? "inclusive" : "not inclusive"}; digits after an address are the CPUs whose L1 holds it`), grid(after.llc, s, touched, cell, rows)];
}

function counters({ before, after }) {
  const names = ["hits", "misses", "upgrades", "write_backs", "snooped", "snooped_empty", "back_invalidated", "waits"];
  const says = { hits: "L1 hits", misses: "L1 misses", upgrades: "upgrades", write_backs: "write backs", snooped: "snoops received", snooped_empty: "found nothing", back_invalidated: "back-invalidated", waits: "waits at the LLC" };
  return [el("table", { class: "sw-counts" },
    el("thead", {}, el("tr", {}, el("th", {}, ""), after.masters.map((m) => el("th", {}, m.name)))),
    el("tbody", {}, names.map((k) => el("tr", {}, el("th", {}, says[k]), after.masters.map((m, i) => {
      const was = before.masters[i].counters[k];
      const now = m.counters[k];
      return el("td", { class: now !== was ? "sw-changed" : "" }, m.cpu || ["waits"].includes(k) ? String(now) : "");
    })))))];
}

export const PANELS = {
  About: { draw: about, name: "This example" },
  Line: { draw: line, name: "The line" },
  Address: { draw: address, name: "Address" },
  L1: { draw: l1, perCpu: true },
  LLC: { draw: llc },
  Counters: { draw: counters },
};

