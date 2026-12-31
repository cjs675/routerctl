# zigRoute

A blazing fast, spend-aware, head-first model routing engine written in **Zig 0.17**.

`zigRoute` ensures there is **always** a smartest-best-cheapest head model available for your AI agents and coding sessions, falling back gracefully through a prioritized chain when budgets run low.

## Features

- **Head-First Policy**: Automatically picks the cheapest high-performance model (starting with DeepSeek V4.1 Flash, Claude Haiku 5.5, etc.) so you don't burn expensive frontier tokens on simple tasks.
- **Task Classification**: Intelligently classifies prompts into `trivial`, `code`, `hard`, or `plan` to apply appropriate routing heuristics.
- **Zero Runtime Dependencies**: Compiled to a single native binary with Zig.
- **Native Test Suite**: Rigorous validation of routing logic and classification rules.

## Installation

```bash
git clone https://github.com/cjs675/zigRoute.git
cd zigRoute
zig build -Doptimize=ReleaseSafe
cp zig-out/bin/router ~/.local/bin/router
```

## Usage

```bash
# Print current smartest-best-cheapest head model
router head

# List the HEAD chain and fallback tiers
router pool

# Classify a task and view the optimal model pick
router pick "refactor the caching layer in zig"

# Show help & version
router --help
router --version
```

## Development & Testing

```bash
# Run unit tests
zig build test

# Build debug binary
zig build
```

## License

MIT
