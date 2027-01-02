# router

[![GitHub Release](https://img.shields.io/github/v/release/cjs675/routerctl?include_prereleases&logo=github)](https://github.com/cjs675/routerctl/releases)
[![Zig](https://img.shields.io/badge/zig-0.17.0+-orange?logo=zig)](https://ziglang.org)
[![License: MIT](https://img.shields.io/badge/License-MIT-blue.svg)](LICENSE)
[![CI](https://github.com/cjs675/routerctl/actions/workflows/test.yml/badge.svg)](https://github.com/cjs675/routerctl/actions/workflows/test.yml)
[![Docs](https://github.com/cjs675/routerctl/actions/workflows/docs.yml/badge.svg)](https://cjs675.github.io/routerctl/)

Spend-aware, expiry-first model routing engine and proxy control plane for LLM clients. Available as a standalone CLI control plane and embeddable Zig package.

## Table of Contents

1. [Installation](#installation)
2. [Zig Library Quick Start](#zig-library-quick-start)
3. [Updating](#updating)
4. [Key Features & Design Notes](#key-features--design-notes)
5. [CLI & Control Plane](#cli--control-plane)
6. [Development](#development)
7. [Documentation](#documentation)
8. [License](#license)

## Installation

### Install the CLI (prebuilt, no Zig required)

The v0.2.0 release has not been published yet. Its release workflow will publish
the no-Zig installer and package-manager assets. Until then, use a source
checkout, which requires Zig 0.17.1+ and Python 3.11+:

```bash
git clone https://github.com/cjs675/routerctl.git
cd routerctl
zig build
./routerctl install
```

After v0.2.0 is published, install the prebuilt engine and CLI on macOS or Linux:

```bash
curl -fsSL https://github.com/cjs675/routerctl/releases/download/v0.2.0/install.sh | sh
```

This supports macOS Intel/Apple Silicon and Linux x86_64/ARM64. It installs the
app under `~/.local/share/routerctl` and adds `routerctl` and `router` launchers
under `~/.local/bin`. It requires Python 3.11+, `curl`, and `tar`; users do **not**
need Zig. To inspect the installer before running it, download
[install.sh](https://github.com/cjs675/routerctl/releases/download/v0.2.0/install.sh)
and run it locally.

The router engine is bundled. The LiteLLM proxy is a separate Python dependency:

```bash
cd "${XDG_DATA_HOME:-$HOME/.local/share}/routerctl"
```

Install [uv](https://docs.astral.sh/uv/getting-started/installation/) if needed
(Homebrew installs it automatically), then set up the proxy:

```bash
uv venv .venv --python 3.12
uv pip install --python .venv/bin/python "litellm[proxy]"
```

Then run `routerctl doctor` to check the installation and configure provider
credentials with `routerctl setup`.

### Install with a package manager

Homebrew can install the formula attached to each GitHub release:

```bash
brew install --formula https://github.com/cjs675/routerctl/releases/download/v0.2.0/routerctl.rb
```

For Homebrew and Linux package installs, run `routerctl --version` once to
initialize the writable per-user app directory before configuring LiteLLM.

Debian/Ubuntu releases include architecture-specific `.deb` files. Select the
matching asset using the architecture reported by `dpkg`:

```bash
arch="$(dpkg --print-architecture)"
curl -LO "https://github.com/cjs675/routerctl/releases/download/v0.2.0/routerctl-linux-${arch}.deb"
sudo apt install "./routerctl-linux-${arch}.deb"
```

Arch users can build/install the release package with its generated recipe:

```bash
curl -LO https://github.com/cjs675/routerctl/releases/download/v0.2.0/PKGBUILD
makepkg -si
```

ARM64 `.deb` and Arch packages are also supported. Fedora/RHEL and Alpine users
can use the prebuilt tarball installer. These packages are release downloads,
not indexed in each distribution's default repository; signed repositories and
central package-index submissions require separate maintainer/repository setup.

### Zig library

The CLI and embeddable library are separate install paths. Only consumers who
embed the Zig module need Zig and `zig fetch`.

Add the package to `build.zig.zon`:

```bash
zig fetch --save git+https://github.com/cjs675/routerctl#v0.2.0
```

Then import it in `build.zig`:

```zig
const router_dep = b.dependency("router", .{ .target = target, .optimize = optimize });
exe.root_module.addImport("router", router_dep.module("router"));
```

## Updating

Use the install method you chose:

- Homebrew: rerun `brew reinstall --formula https://github.com/cjs675/routerctl/releases/latest/download/routerctl.rb`.
- Debian packages: install the new `.deb`; Arch: download the latest `PKGBUILD`
  and run `makepkg -si`. Other Linux users can rerun the curl installer.
- The curl installer: run the same install command again; it updates the bundled
  files while preserving local provider configuration and runtime data.
- Git checkout: `routerctl upgrade --check`, then `routerctl upgrade`.
- Zig library: update the tag and hash as shown below.

### Git checkout updates

`routerctl upgrade` applies only to a Git checkout. It fast-forwards only a clean
checkout and stops rather than overwriting local changes or merging diverged
history.

```bash
routerctl upgrade --check
routerctl upgrade
```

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

## Zig Library Quick Start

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
