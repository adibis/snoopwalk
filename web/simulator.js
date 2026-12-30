// SPDX-License-Identifier: MIT

// The simulator's page. It runs a program once, keeps every state, and lets
// the reader walk through it a step at a time. It decides nothing about the
// hardware: if a fact is missing here, the module should report it.

import { el, refill } from "./elements.js";
import { Engine, MAX_STEPS } from "./engine.js";
import { guide } from "./guide.js";
import { addStatement, change, verbs } from "./language.js";
import { PANELS, results } from "./panels.js";
import { Stage } from "./stage.js";
import { cpuName, isKey, PROTOCOLS, sentence } from "./words.js";

const TEMPOS = { Slow: 1.8, Normal: 1, Fast: 0.4 };
const HOLD_MS = 700;
// A changed program is counted once the reader has paused this long, so that
// typing one line is not a dozen programs; and no more than so many a visit.
const SETTLE_MS = 2000;
const MOST_PROGRAMS = 20;
const names = Object.keys(PANELS);
// The steps the Translation tab is about.
const TRANSLATING = new Set(["tlb_hit", "tlb_miss", "walk_cache_hit", "walk_read", "walk_step", "tlb_fill", "fault", "walk_dropped", "drain_waits", "invalidate", "invalidate_done"]);
const title = (name) => PANELS[name].name ?? name;

/**
 * Puts the simulator in an element.
 * @param base address its files are served from, ending in a slash
 * @param start the example to open, or else the first
 * @param onChoose called with a file chosen from the menu, in place of opening it here
 * @param links further reading for that example, as { title, href }
 * @param home address of a page that lists the examples
 * The address's #step=N opens the example at step N, and follows the reader
 * while the program is the example as written, so a step can be shared.
 * @param onEvent called with a name and details when a reader does something
 *   worth counting, for the page to pass to its analytics; the simulator
 *   itself sends nothing anywhere
 */
export async function mount(root, { base, start, onChoose, links = [], home, onEvent }) {
  const [engine, groups] = await Promise.all([Engine.open(new URL("snoopwalk.wasm", base)), fetch(new URL("examples/examples.json", base)).then((r) => r.json())]);
  const examples = new Map(groups.flatMap((group) => group.examples).map((example) => [example.file, example]));
  start ??= [...examples.keys()][0];
  const reduced = matchMedia("(prefers-reduced-motion: reduce)");
  const narrow = matchMedia("(max-width: 899px)");
  let states = [];
  let keys = [];
  let at = 0;
  let running = false;
  let tempo = TEMPOS.Normal;
  let note = null;
  let original = null;
  let panel = "About";
  let cpu = 0;
  let pinned = false;
  let generation = 0;
  let runs = 0;
  const told = new Set();
  let changedBy = "edit";
  let settling;
  const programs = new Set();
  const tell = (name, details = {}, key = name) => {
    const example = note?.file ?? null;
    const once = key && `${key} ${example}`;
    if (!onEvent || (once && told.has(once))) return;
    if (once) told.add(once);
    try { onEvent(name, { example, ...details }); } catch { /* the page's own fault, not the run's */ }
  };
  /** A changed program that ran, by what it used and how it ended; never its text. */
  const tellProgram = () => {
    const text = editor.value;
    if (text === original.source || programs.has(text) || programs.size >= MOST_PROGRAMS) return;
    programs.add(text);
    const lines = text.split("\n").filter((line) => line.split("#")[0].trim()).length;
    // Masters' statements and settings go in two fields, each well under
    // the 100 characters an analytics field keeps.
    const used = verbs(text);
    const end = states.at(-1);
    tell("sw_custom_run", { status: end?.status ?? "invalid", statements: used.filter((v) => v.includes(" ")).join(","), settings: used.filter((v) => !v.includes(" ")).join(","), protocol: end?.config.protocol, lines, how: changedBy }, null);
  };

  const off = (button, yes) => button.setAttribute("aria-disabled", String(yes));
  const move = (act) => (e) => { if (e.currentTarget.getAttribute("aria-disabled") !== "true") act(); };
  const button = (text, hint, onclick, className) => el("button", { type: "button", title: hint, onclick, class: className }, text);
  const chooser = el("select", { "aria-label": "Example program", onchange: () => {
    if (!onChoose) return choose(chooser.value);
    const file = chooser.value;
    chooser.value = start;
    onChoose(file);
  } }, groups.map((group) => el("optgroup", { label: group.name }, group.examples.map((example) => el("option", { value: example.file }, example.title)))));
  const backButton = button("Back", "One step back (left arrow)", move(() => { stop(); go(at - 1); }));
  const stepButton = button("Step", "One step forward (right arrow)", move(() => { tell("sw_play", { how: "step" }, "play step"); stop(); go(at + 1, true); }), "sw-strong");
  const jumpButton = button("Jump", "On to the next snoop, eviction or race", move(() => { tell("sw_play", { how: "jump" }, "play jump"); stop(); go(next(), true); }));
  const runButton = button("Run", "Play the steps", move(() => (running ? stop() : (tell("sw_play", { how: "run" }, "play run"), run()))));
  const marks = el("div", { class: "sw-marks", "aria-hidden": "true" });
  const slider = el("input", { type: "range", min: 0, step: 1, "aria-label": "Position in the run", oninput: () => { tell("sw_play", { how: "slider" }, "play slider"); const to = Number(slider.value); stop(); go(to); } });
  const count = el("output", { class: "sw-count", title: "The step, and the tick it happens at; in brackets, the ticks since the step before" });
  const help = guide(engine.record("")[0].config, add);
  const more = el("details", { class: "sw-more" }, el("summary", { title: "How fast Run plays" }, "Speed"), el("div", {},
    el("label", {}, "Speed", el("select", { onchange: (e) => { tempo = TEMPOS[e.target.value]; } }, Object.keys(TEMPOS).map((name) => el("option", { selected: name === "Normal" }, name))))));
  const ask = (tab) => { stop(); more.open = false; tell("sw_guide", { tab }, `guide ${tab}`); help.open(tab); };
  const guideButton = button("Guide", "How to use this, every statement, and what the picture means (question mark)", () => ask("start"));

  const caption = el("p", { class: "sw-caption", "aria-live": "polite" });
  const stage = new Stage({ onBlock: (id) => {
    tell("sw_block", { block: id.replace(/\d+$/, "") }, `block ${id}`);
    if (id.startsWith("mmu") || id === "smmu") pin("Translation");
    else if (id.startsWith("l1")) pin("L1", Number(id.slice(2)));
    else if (id === "llc") pin("LLC");
    else if (id === "filter" || id === "mem") pin("Line");
    else if (id.startsWith("m")) pin("Counters");
    else pin("Line");
  } });
  const editor = el("textarea", { class: "sw-editor", spellcheck: "false", autocapitalize: "off", autocomplete: "off", wrap: "off", "aria-label": "Program", oninput: () => edited() });
  const marker = el("div", { class: "sw-marker", "aria-hidden": "true" });
  const gutter = el("div", { class: "sw-gutter", "aria-hidden": "true" });
  const problem = el("p", { class: "sw-problem", role: "status" });
  const tabs = names.map((name) => el("button", { type: "button", onclick: () => { tell("sw_tab", { tab: name }, `tab ${name}`); pinned && panel === name ? unpin() : pin(name); } }, title(name), el("span", { class: "sw-tags", "aria-hidden": "true" })));
  const cpuChoice = el("span", { class: "sw-hosts", role: "group", "aria-label": "CPU" });
  const unpinButton = button("Pinned ×", "Follow the steps again", () => unpin(), "sw-unpin");
  const body = el("div", { class: "sw-body" });

  root.classList.add("sw");
  root.replaceChildren(
    el("div", { class: "sw-bar" }, home ? el("a", { class: "sw-home", href: home }, "All examples") : null, chooser, el("div", { class: "sw-moves" }, backButton, stepButton, jumpButton, runButton), el("div", { class: "sw-time" }, marks, slider), count, guideButton, more),
    el("div", { class: "sw-says" }, caption),
    el("div", { class: "sw-drawing" }, stage.root),
    el("div", { class: "sw-program" }, el("div", { class: "sw-program-head" }, el("h4", {}, "Program"), button("Add a line", "Choose from every statement and setting", () => ask("statements"))), el("div", { class: "sw-code" }, gutter, el("div", { class: "sw-text" }, marker, editor)), problem),
    el("div", { class: "sw-state" }, el("div", { class: "sw-tabs" }, el("span", { role: "group", "aria-label": "State" }, tabs), el("span", {}, unpinButton, cpuChoice)), body),
    help.root);
  editor.addEventListener("scroll", placeMarker);
  document.addEventListener("keydown", (e) => {
    if (e.key === "Escape" && more.open) { more.open = false; more.firstChild.focus(); }
    if (e.target !== document.body && !root.contains(e.target)) return;
    if (help.root.open || e.target === editor || e.target.tagName === "SELECT" || e.altKey || e.ctrlKey || e.metaKey) return;
    if (e.key === "ArrowRight") { e.preventDefault(); stepButton.click(); }
    if (e.key === "ArrowLeft") { e.preventDefault(); backButton.click(); }
    if (e.key === "?") { e.preventDefault(); ask("start"); }
  });
  document.addEventListener("pointerdown", (e) => { if (!more.contains(e.target)) more.open = false; });

  const STEP = /^#step=(\d+)$/;
  /** The step the address asks for, if any. */
  const linked = () => Number(STEP.exec(location.hash)?.[1] ?? NaN);
  /** Keeps #step in the address in line with the picture; any other anchor
      the host page uses is left alone. */
  function mark() {
    if (location.hash && !STEP.test(location.hash)) return;
    const want = at > 0 && editor.value === original.source ? `#step=${at}` : "";
    if (want !== location.hash) history.replaceState(history.state, "", want || location.pathname + location.search);
  }

  async function choose(file, step = NaN) {
    const response = await fetch(new URL(`examples/${file}.sw`, base));
    if (!response.ok) { problem.textContent = "That example could not be downloaded."; return; }
    editor.value = (await response.text()).trimEnd();
    note = examples.get(file);
    original = { source: editor.value };
    editor.scrollTop = 0;
    load();
    if (step > 0) go(step);
    tell("sw_open", { via: step > 0 ? "link" : "page" });
  }

  let typing;
  function edited() {
    changedBy = "edit";
    clearTimeout(typing);
    renderProgram();
    typing = setTimeout(load, 150);
  }

  /** Makes a suggested change to the example as it was written, so that one
      suggestion does not pile up on another. */
  function attempt(suggestion) {
    if (suggestion) tell("sw_try", { index: note.try.indexOf(suggestion) }, `try ${note.try.indexOf(suggestion)}`);
    replace(suggestion ? change(original.source, suggestion) : original.source);
    changedBy = "try";
    load();
  }

  /** Unlike setting the value, this can be undone by the reader. */
  function replace(text) {
    editor.focus({ preventScroll: true });
    editor.select();
    if (!document.execCommand("insertText", false, text)) editor.value = text;
    editor.setSelectionRange(0, 0);
    editor.blur();
  }

  /** Puts a statement from the guide into the program, as if it were typed. */
  function add(statement) {
    tell("sw_add_statement", { statement: statement.split(" ").slice(0, 2).join(" ").replace(/\d/g, "") }, null);
    const { text, line } = addStatement(editor.value, statement);
    replace(text);
    changedBy = "guide";
    editor.focus();
    load();
    const begin = text.split("\n").slice(0, line).join("\n").length + (line > 0 ? 1 : 0);
    editor.setSelectionRange(begin, text.indexOf("\n", begin) < 0 ? text.length : text.indexOf("\n", begin));
  }

  function load() {
    clearTimeout(typing);
    stop();
    pinned = false;
    states = engine.record(editor.value);
    stage.open(states, editor.value.split("\n"));
    keys = states.map((s, i) => (i > 0 && s.notes.some(isKey) ? i : -1)).filter((i) => i >= 0);
    slider.max = states.length - 1;
    slider.disabled = states.length <= 1;
    const steps = states.length - 1;
    marks.replaceChildren(...states.slice(1).map((s, i) => (keys.includes(i + 1) || steps <= 40) && el("i", { class: `${s.notes.some((n) => n.wrong) ? "sw-fault" : ""}${keys.includes(i + 1) ? " sw-key" : ""}`, style: `left:${((i + 1) / steps) * 100}%` })).filter(Boolean));
    if (editor.value === original.source) Object.assign(original, { results: results(states), texts: states.map((s) => s.notes.map((n) => n.kind).join()) });
    // A run the model's own check stopped is a bug in Snoopwalk, worth
    // hearing about from readers' programs too.
    const end = states.at(-1);
    if (end.status === "broken") tell("sw_broken", { message: end.message.slice(0, 100), custom: editor.value !== original.source }, `broken ${end.message}`);
    clearTimeout(settling);
    if (onEvent) settling = setTimeout(tellProgram, SETTLE_MS);
    at = -1;
    go(0);
  }

  /** The next step of note, or the last. */
  function next() {
    return keys.find((i) => i > at) ?? states.length - 1;
  }

  /** Shows the picture after "target" steps, played or at once. */
  async function go(target, play = false) {
    const mine = ++generation;
    const fresh = target !== at;
    at = Math.max(0, Math.min(states.length - 1, target));
    const last = states.length - 1;
    if (at > 0 && at === last) {
      const changed = editor.value !== original.source;
      tell("sw_finish", { changed, status: states[at].status }, `finish ${changed}`);
    }
    if (fresh && !pinned) follow();
    mark();
    renderCaption();
    renderControls();
    renderProgram(states[at]);
    const played = play && !reduced.matches && at > 0;
    if (played) {
      const length = stage.draw(at, { tempo });
      renderState();
      await pause(length);
      return mine === generation;
    }
    stage.draw(at, { still: true });
    renderState();
    return true;
  }

  const pause = (ms) => new Promise((resolve) => setTimeout(resolve, ms));

  async function run() {
    const mine = ++runs;
    running = true;
    renderControls();
    while (running && at < states.length - 1) {
      const shown = await go(at + 1, true);
      if (mine !== runs || !shown) return;
      await pause(HOLD_MS * tempo);
      if (mine !== runs) return;
    }
    stop();
  }

  function stop() {
    runs += 1;
    running = false;
    renderControls();
  }

  /** The tab for the step in view: the cache the step looks up, or the line
      it moves. The example's own tab opens the run and closes it. */
  function follow() {
    const s = states[at];
    if (at === 0 || at === states.length - 1) { panel = "About"; return; }
    const first = s.notes[0];
    if (TRANSLATING.has(first.kind) || first.desc != null || first.level != null) panel = "Translation";
    else if (["l1_hit", "l1_miss", "l1_victim", "fill"].includes(first.kind) && first.level == null) { panel = "L1"; cpu = first.master; }
    else if (["llc_hit", "llc_miss", "llc_victim", "way_waits"].includes(first.kind)) panel = "LLC";
    else panel = "Line";
    if (first.target != null && panel === "Line") cpu = first.target;
  }

  function pin(name, c) {
    panel = name;
    if (c !== undefined) cpu = c;
    pinned = true;
    renderState();
  }

  function unpin() {
    pinned = false;
    follow();
    renderState();
  }

  function renderControls() {
    const last = states.length - 1;
    off(stepButton, at === last);
    off(jumpButton, at === last);
    off(runButton, at === last && !running);
    runButton.textContent = running ? "Pause" : "Run";
    off(backButton, at === 0);
    slider.value = at;
    slider.setAttribute("aria-valuetext", at === 0 ? "start" : `${at} of ${last}`);
    const took = at > 0 ? states[at].now - states[at - 1].now : 0;
    count.textContent = `${at} of ${last}, tick ${states[at]?.now ?? 0}${took > 0 ? ` (+${took})` : ""}`;
    [...marks.children].forEach((mark) => mark.classList.toggle("sw-past", parseFloat(mark.style.left) <= (at / last) * 100 + 0.01));
  }

  function renderCaption() {
    const s = states[at];
    const last = at === states.length - 1;
    const broken = ["invalid", "broken", "stopped"].includes(s.status) || (last && states.length > MAX_STEPS);
    caption.className = `sw-caption${s.notes.some((n) => n.wrong) || broken ? " sw-fault" : ""}`;
    const said = at === 0
      ? (states.length === 1 && s.status !== "invalid" ? "Write a program below, or choose an example." : `${note && editor.value === original.source ? `${note.summary} ` : ""}Press Step to begin, or Guide to see how this works.`)
      : s.notes.map((n) => sentence(n, s)).join(" ");
    const end = s.status === "invalid" ? `Line ${s.line}: ${s.message}.` : broken && last ? `The run stops here: ${s.message || "it is longer than this page follows"}.` : "";
    caption.textContent = (s.status === "invalid" ? end : `${said} ${end}`).trim();
  }

  function renderProgram(state) {
    gutter.textContent = editor.value.split("\n").map((_, i) => i + 1).join("\n");
    if (!state) return;
    const wrong = state.status === "invalid" || state.status === "broken";
    marker.hidden = state.line === 0;
    marker.dataset.line = state.line;
    marker.classList.toggle("sw-fault", wrong);
    marker.dataset.says = "";
    problem.textContent = wrong ? `Line ${state.line}: ${state.message}.` : "";
    const height = parseFloat(getComputedStyle(editor).lineHeight);
    const top = (state.line - 1) * height;
    if (document.activeElement !== editor && state.line > 0 && (top < editor.scrollTop || top + 2 * height > editor.scrollTop + editor.clientHeight)) editor.scrollTop = top - editor.clientHeight / 2;
    placeMarker();
  }

  function placeMarker() {
    const height = parseFloat(getComputedStyle(editor).lineHeight);
    marker.style.transform = `translateY(${(marker.dataset.line - 1) * height - editor.scrollTop}px)`;
    gutter.style.transform = `translateY(${-editor.scrollTop}px)`;
  }

  /** The program run under each protocol, for the first tab; worked out
      only when that tab is drawn, and once per program text. */
  let compared = { text: null, runs: [] };
  function compare() {
    const text = editor.value;
    if (compared.text !== text) {
      const runs = states.at(-1).status === "invalid" ? [] : Object.keys(PROTOCOLS).map((protocol) => {
        const ran = engine.record(addStatement(text, `protocol ${protocol}`).text);
        return { protocol, status: ran.at(-1).status, results: results(ran) };
      });
      compared = { text, runs };
    }
    return compared.runs;
  }

  /** Switches the program to another protocol, from the comparison. */
  function useProtocol(protocol) {
    tell("sw_compare", { protocol }, `compare ${protocol}`);
    replace(addStatement(editor.value, `protocol ${protocol}`).text);
    changedBy = "compare";
    load();
  }

  function renderState() {
    const after = states[at];
    const before = states[Math.max(0, at - 1)];
    const cpus = after.config.cpus;
    if (cpu >= cpus) cpu = 0;
    // Which tabs this step changed.
    const touched = new Set();
    if (at > 0) for (const n of after.notes) {
      if (["l1_hit", "l1_miss", "l1_victim", "fill", "back_invalidate", "snoop"].includes(n.kind)) touched.add("L1");
      if (n.kind.startsWith("llc") || n.kind === "write_back_arrived" || n.kind === "memory_read" || n.kind === "llc_write") touched.add("LLC");
      if (["snoop", "back_invalidate", "upgrade_lost", "write_back_stale", "waits", "memory_write"].includes(n.kind)) touched.add("Line");
      if (TRANSLATING.has(n.kind) || n.desc != null) touched.add("Translation");
    }
    if (PANELS[panel].translate && !after.config.translate) panel = "About";
    names.forEach((name, i) => {
      tabs[i].className = `${touched.has(name) ? "sw-news" : ""}${touched.has(name) && after.notes.some((n) => n.wrong || n.stale) ? " sw-fault" : ""}`;
      tabs[i].setAttribute("aria-pressed", String(name === panel));
      tabs[i].hidden = Boolean(PANELS[name].translate) && !after.config.translate;
    });
    cpuChoice.hidden = !PANELS[panel].perCpu;
    refill(cpuChoice, ...[...Array(cpus).keys()].map((c) => el("button", { type: "button", "data-key": `cpu ${c}`, "aria-pressed": String(c === cpu), onclick: () => pin("L1", c) }, cpuName(c))));
    unpinButton.hidden = !pinned;
    const unit = parseFloat(getComputedStyle(document.documentElement).fontSize) / 16;
    const room = narrow.matches ? 400 : body.parentElement.clientHeight / unit - 110;
    const changed = editor.value !== original.source;
    const first = changed ? states.findIndex((s, i) => s.notes.map((n) => n.kind).join() !== original.texts[i]) : -1;
    refill(body, ...PANELS[panel].draw({
      note, links: note?.file === start ? links : [], original: changed ? original.results : null, onTry: attempt, onUndo: () => attempt(null), onDifference: first > 0 ? () => { stop(); go(first); } : null,
      states, before, after, h: cpu, rows: Math.max(4, Math.floor(room / 24)),
      compare: panel === "About" ? compare() : [], onProtocol: useProtocol,
    }).flat(2).filter(Boolean));
  }

  chooser.value = start;
  await choose(start, linked());
}
