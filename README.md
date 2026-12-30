# Snoopwalk

A step-by-step model of an SoC memory system, written in Zig and compiled to
WebAssembly: CPUs and DMA engines sharing a last-level cache, the coherence
protocol that keeps their copies in step, and the address translation in
front of it. It is the companion to [chipdv.io](https://chipdv.io).

Its first stage, caches and coherence, is in place: up to four CPUs with
L1s running MSI, MESI, MOESI or MESIF and up to seven DMA engines, sharing
an LLC with a snoop filter.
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

Then open http://localhost:8795.

## License

[MIT](LICENSE).
