# Snoopwalk

A step-by-step model of an SoC memory system, written in Zig and compiled to
WebAssembly: CPUs and DMA engines sharing a last-level cache, the coherence
protocol that keeps their copies in step, and the address translation in
front of it. It is the companion to [chipdv.io](https://chipdv.io).

It is at an early stage. [docs/design.md](docs/design.md) says what it will
model and what it leaves out.

## Build and test

You need [Zig](https://ziglang.org/download/) at the version in
[pins.json](pins.json), and Node for the WebAssembly check.

```sh
zig build test
zig build smoke
```

## License

[MIT](LICENSE).
