// SPDX-License-Identifier: MIT

// The guide: how to use the page, every statement with a button that adds it
// to the program, the meaning of the picture, and what the model leaves out.

import { el, svg } from "./elements.js";
import { STATEMENTS, WRITING } from "./language.js";
import { LEFT_OUT, TERMS } from "./words.js";

const START = [
  ["This example", "The first tab says what to watch and what to try. Apply makes a change for you, and the tab then compares the two runs."],
  ["Choose or write a program", "The list at the top left holds examples. The program itself is at the bottom left, and you can type in it: the run follows as you type."],
  ["Add a statement", "Press Add a line above the program, and then Add beside a statement."],
  ["Step", "One thing happens at one place, and the sentence at the top says what. The right and left arrow keys step too."],
  ["Jump", "On to the next thing of note: a snoop that changes a copy, a back-invalidation, a race, a wait at the LLC, a TLB miss, a fault or an invalidate."],
  ["Run", "Plays the steps."],
  ["The slider", "Goes to any step. Its tall marks are the steps of note."],
  ["See inside", "Click a block for its state in the tabs below. The tabs follow the steps until you choose one yourself; Pinned × lets them follow again."],
];
const TRY = [
  ["Count the snoops", "In Four CPUs, one line, apply filter off and compare the snoops in the first tab."],
  ["Compare the protocols", "In any example, the first tab's last column runs the program under MSI, MESI, MOESI and MESIF. Or change the protocol line yourself and watch which states appear."],
  ["Change the policy", "In Streaming evicts a neighbour, change lru to fifo or plru on the llc line."],
  ["Follow a walk", "In A first walk, open the Translation tab and step: the entry each read finds is marked, and the L1 and LLC fill with table lines."],
];

const way = (className, letter) => svg("g", { class: `sw-way ${className}` }, svg("rect", { x: 26, y: 6, width: 28, height: 24, rx: 3 }), svg("text", { x: 40, y: 22, class: "sw-letter", "text-anchor": "middle" }, letter));
const block = (className) => svg("g", { class: `sw-block sw-state ${className}` },
  svg("rect", { x: 3, y: 5, width: 74, height: 26, rx: 5, class: "sw-box" }), svg("path", { d: "M6 10V26", class: "sw-edge" }), svg("text", { x: 14, y: 22, class: "sw-name" }, "Block"));
const KEY = [
  ["Blocks", [
    [block(""), "Not part of this step. Its grey text is its state."],
    [block("sw-lit"), "Part of this step, lit in the order the step reaches it. Indigo for CPUs, amber for caches, blue for memory and DMA."],
    [block("sw-lit sw-peak"), "The block to look at in this step."],
  ]],
  ["A copy in an L1", [
    [way("sw-modified", "M"), "Modified: the only copy, newer than memory."],
    [way("sw-exclusive", "E"), "Exclusive: the only copy, clean. A store turns it Modified with no message."],
    [way("sw-shared", "S"), "Shared: clean, and other L1s may hold it too."],
    [way("sw-owned", "O"), "Owned, in MOESI: dirty, and other L1s may hold it Shared. It answers reads with its data and writes the line back when it leaves."],
    [way("sw-forward", "F"), "Forward, in MESIF: clean and shared, and the one copy that answers reads with its data."],
    [way("sw-invalid", "I"), "Invalid: an empty way."],
    [way("sw-shared sw-focus", "S"), "The line this step is about."],
  ]],
  ["A line in the LLC", [
    [way("sw-dirty", ""), "Dirty: newer than memory."],
    [way("sw-clean", ""), "Clean."],
    [svg("g", {}, [0, 1, 2, 3].map((n) => svg("rect", { x: 30 + n * 6, y: 8, width: 4, height: 20, class: `sw-dot ${n === 1 ? "sw-dirty" : n === 2 ? "sw-invalid" : "sw-clean"}` }))), "Below the set in view, every set of the LLC: a column each, a mark a way. The framed column is the set this step is about."],
  ]],
];

const terms = (list) => el("dl", {}, list.map(([term, ...text]) => [el("dt", {}, term), el("dd", {}, text.join(" "))]));

/** "config" holds the defaults, and "add" takes the line a reader chose. */
export function guide(config, add) {
  const root = el("dialog", { class: "sw-dialog", "aria-label": "Guide" });
  const entry = (s) => el("div", { class: "sw-entry" },
    el("button", { type: "button", "aria-label": `Add ${s.add}`, onclick: () => { root.close(); add(s.add); } }, "Add"),
    el("code", {}, s.form),
    el("span", {}, s.says, s.initial && el("small", {}, `default ${s.initial(config)}`)));
  const pages = {
    start: ["How to use it", [el("section", {}, terms(START)), el("section", {}, el("h4", {}, "Try this"), terms(TRY))]],
    statements: ["Statements", [el("p", {}, WRITING), STATEMENTS.map(([name, note, list]) => el("section", {}, el("h4", {}, name), el("p", {}, note), list.map(entry)))]],
    terms: ["Terms", [el("section", {}, terms(TERMS))]],
    key: ["Reading the picture", [el("div", { class: "sw-key-list sw-still" }, KEY.map(([name, list]) => el("section", {}, el("h4", {}, name),
      list.map(([sample, says]) => el("div", { class: "sw-sample" }, svg("svg", { viewBox: "0 0 80 36", width: 80, height: 36, "aria-hidden": "true" }, sample), el("span", {}, says))))))]],
    limits: ["What is left out", [el("section", {}, terms(LEFT_OUT))]],
  };
  const tabs = Object.entries(pages).map(([id, [name]]) => el("button", { type: "button", onclick: () => show(id) }, name));
  const body = el("div", { class: "sw-guide", tabindex: 0 });
  root.append(el("div", { class: "sw-guide-head" }, el("div", { class: "sw-tabs", role: "group", "aria-label": "Guide pages" }, tabs), el("button", { type: "button", onclick: () => root.close() }, "Close")), body);
  root.addEventListener("click", (e) => { if (e.target === root) root.close(); });
  function show(id) {
    Object.keys(pages).forEach((name, i) => tabs[i].setAttribute("aria-pressed", String(name === id)));
    body.replaceChildren(...pages[id][1].flat(2));
    body.scrollTop = 0;
  }
  return { root, open: (id) => { show(id); if (!root.open) root.showModal(); } };
}
