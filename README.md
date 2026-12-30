# Snoopwalk

A step-by-step model of an SoC memory system, written in Zig and compiled to
WebAssembly: CPUs and DMA engines sharing a last-level cache, the coherence
protocol that keeps their copies in step, and the address translation in
front of it. It is the companion to [chipdv.io](https://chipdv.io).

Up to four CPUs with L1s running MSI, MESI, MOESI or MESIF and up to seven
DMA engines share an LLC with a snoop filter. With translation on, each CPU
has an MMU and the DMA engines share an SMMU, walking page tables that live
in the same memory, so a walk's reads go through the same caches as data.
[docs/design.md](docs/design.md) says what it models, what comes next, and
what it leaves out.

## Build and test

You need [Zig](https://ziglang.org/download/) at the version in
[pins.json](pins.json), and Node for the WebAssembly check.

```sh
zig build test     # the model
zig build story    # every example, through the page's own code
zig build web      # the page, in zig-out/web
python3 -m http.server -d zig-out/web 8795
```

Then open http://localhost:8795. Add `#step=14` to the address to open an
example at its 14th step.

## Usage events

The simulator sends nothing anywhere. A page that embeds it passes an
`onEvent` callback to `mount`, which is called with an event name and its
details, and forwards them to its analytics. Every event carries `example`.
Each is sent once per example per page view, except where noted, so the
counts are of readers rather than clicks.

| Event | When | Details |
|---|---|---|
| `sw_open` | an example opens | `via`: `link` (from a `#step` address) or `page` |
| `sw_play` | the reader first steps, jumps, runs or drags, each counted once | `how` |
| `sw_finish` | the last step is reached, as written and changed | `changed`, `status` |
| `sw_tab` | a state tab is chosen | `tab` |
| `sw_block` | a block in the drawing is pressed | `block` |
| `sw_guide` | a guide page opens | `tab` |
| `sw_try` | a suggestion is applied | `index` |
| `sw_compare` | another protocol is chosen from the comparison | `protocol` |
| `sw_add_statement` | a statement is added from the guide; every time | `statement` |
| `sw_custom_run` | a changed program has run, once per distinct program, at most 20 | `status`, `statements`, `settings`, `protocol`, `lines`, `how` |
| `sw_broken` | the model's own check stopped a run: a bug in Snoopwalk | `message`, `custom` |

`statements` and `settings` name the statements a program used, never its
addresses, values or comments. The page in `web/index.html` also sends
`sw_error`, with `reason`, when the simulator fails to start. For the details
to show in Google Analytics reports, each must be registered there as a
custom dimension.

## License

[MIT](LICENSE).
