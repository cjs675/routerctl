# router

[![GitHub Release](https://img.shields.io/github/v/release/cjs675/routerctl?include_prereleases&logo=github)](https://github.com/cjs675/routerctl/releases)
[![Zig](https://img.shields.io/badge/zig-0.17.0+-orange?logo=zig)](https://ziglang.org)
[![License: MIT](https://img.shields.io/badge/License-MIT-blue.svg)](LICENSE)
[![CI](https://github.com/cjs675/routerctl/actions/workflows/test.yml/badge.svg)](https://github.com/cjs675/routerctl/actions/workflows/test.yml)
[![Docs](https://github.com/cjs675/routerctl/actions/workflows/docs.yml/badge.svg)](https://cjs675.github.io/routerctl/)

Spend-aware, expiry-first model routing engine and proxy control plane for LLM clients. Available as a standalone CLI control plane and embeddable Zig package.

## Table of Contents

1. [Installation](#installation)
2. [Quick Start (Zig Package)](#quick-start-zig-package)
3. [Updating](#updating)
4. [Key Features & Design Notes](#key-features--design-notes)
5. [CLI & Control Plane](#cli--control-plane)
6. [Development](#development)
7. [Documentation](#documentation)
8. [License](#license)

## Installation

### Add to `build.zig.zon`

Add the package directly with `zig fetch`:

```bash
zig fetch --save git+https://github.com/cjs675/routerctl#v0.1.0
```

Or add it manually to `build.zig.zon`:

```zig
.{
    .name = .my_app,
    .version = "0.1.0",
    .dependencies = .{
        .router = .{
            .url = "git+https://github.com/cjs675/routerctl#v0.1.0",
            .hash = "...", // populated automatically by zig build
        },
    },
    .paths = .{ "" },
}
```

### Import into `build.zig`

Wire the module into your compilation target:

```zig
const router_dep = b.dependency("router", .{
    .target = target,
    .optimize = optimize,
});

exe.root_module.addImport("router", router_dep.module("router"));
```

### Install CLI & Proxy

```bash
uv pip install "litellm[proxy]"     # transport proxy
./routerctl install                 # install CLI wrapper on PATH
routerctl                           # start proxy + fullscreen dashboard
```

## Updating

### CLI and proxy

If you installed the CLI from a Git checkout, check for updates and fast-forward
with:

```bash
routerctl upgrade --check
routerctl upgrade
```

Upgrade only fast-forwards a clean checkout; it will stop rather than overwrite
local changes or merge diverged history. If you manage the checkout yourself,
run `git -C <repo> pull --ff-only`, then rebuild with `routerctl --build`.

### Zig package

From your application directory, update the dependency to the release tag you
want:

```bash
zig fetch --save git+https://github.com/cjs675/routerctl#v0.2.0
zig build
```

Replace `v0.2.0` with the desired release. `zig fetch --save` updates the URL and
hash in `build.zig.zon`; the existing module import in `build.zig` does not need
to change. Prefer a version tag so builds stay reproducible.

## Quick Start (Zig Package)

Import `router` directly in your application code:

```zig
const std = @import("std");
const router = @import("router");

pub fn main() !void {
    // 1. Deliberately cheap, zero-allocation task classification
    const task = "add a sort option to the toolbar";
    const class = router.classify(task);
    std.debug.print("Task class: {s}\n", .{@tagName(class)}); // .code

    // 2. Compute effective cost with LP dual shadow price (lambda) and flex tier multiplier
    const est = router.Est.forPrompt(task);
    const model = router.Model{
        .ref = "bedrock/anthropic.claude-sonnet-4",
        .provider = "bedrock",
        .id = "anthropic.claude-sonnet-4",
        .in = 3.0,   // $3.00 / 1M input tokens
        .out = 15.0, // $15.00 / 1M output tokens
        .cap = 85,
        .bucket = "bedrock_credit",
    };

    // Unexhausted credits have lambda = 0.0 (mathematically free via complementary slackness)
    const lambda_credit = 0.0;
    const cost = router.effectiveCost(model, lambda_credit, est, 1.0);
    std.debug.print("Effective cost: ${d:.6}\n", .{cost.v}); // $0.000000
}
```

## Key Features & Design Notes

- **Zero-Allocation Classification**: `router.classify` runs entirely on stack buffers with zero heap allocations, mapping prompts to capability bars ($b_k$) in sub-microseconds.
- **LP Dual Shadow Price Solver**: `router.rebalance` computes marginal dollar valuations ($\pi_j$) and effective weights ($\lambda_j$) via subgradient ascent in pure Zig.
- **Mathematical Expiry-First Derivation**: Complementary slackness guarantees unexhausted credits have $\pi_j = 0 \implies \lambda_j = 0$, mathematically ensuring expiring credits burn before touching real cash.
- **Provider-Aware Tier Multipliers**: Flexible and batch tier multipliers ($\tau_{p(m)}$) are applied per provider, so flex-capable models can overtake rigid competitors.
- **Sub-Millisecond Native Execution**: Standalone Zig binary with zero external runtime dependencies.
- **C & Python Interop**: Ships a Python control plane (`routerctl`) and truecolor terminal dashboard while exposing native Zig modules for embedding.

## CLI & Control Plane

```bash
routerctl status --json                 # machine-readable proxy/daemon state
routerctl doctor --json                 # preflight readiness & credential checks
routerctl ensure --json                 # idempotent start/ready
routerctl models --available            # models visible to selected provider credentials
routerctl pick --select <ref> --json    # pin a model
routerctl unpin --json                  # clear pin
routerctl ledger --json                 # spend & budget state
```

Point any OpenAI-compatible client at the local proxy:

```bash
export OPENAI_BASE_URL="http://127.0.0.1:4000/v1"
export OPENAI_API_KEY="${LITELLM_MASTER_KEY}"   # see routerctl clients
```

## Development

```bash
zig build                                # build router binary
zig build test                           # run all 52 engine tests
zig build docs                           # emit API docs to zig-out/doc
python3 -m unittest discover -s tests -v # run control plane tests
```

## Documentation

Full documentation, including the routing LP derivation, benchmarks, and CLI contracts:
- **Site**: [https://cjs675.github.io/routerctl/](https://cjs675.github.io/routerctl/)
- **Local**: `uv run --with-requirements requirements-docs.txt mkdocs serve`

## License

This project is licensed under the [MIT License](LICENSE).
