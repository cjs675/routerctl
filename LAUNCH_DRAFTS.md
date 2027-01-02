# Historical Launch & Indexing Drafts: router (routerctl)

Archived launch copy for the initial `v0.1.0` release. It is not current
installation guidance; use the [README](README.md) and
[CLI installation guide](docs/cli.md#installation) for supported install paths.

---

## 1. GitHub Metadata & Registry Indexing Checklist

### GitHub "About" Description (<160 characters)
Spend-aware, expiry-first model routing engine in Zig. Linear programming dual solver to burn expiring credits before cash.

*(Character count: 122 characters)*

### GitHub Repository Topics (for Zigistry & ZigPkg automatic indexing)
Add the following topics to your GitHub repository settings under "About" -> "Topics":
```text
zig, zig-package, zig-library, llm, ai-router, linear-programming, optimization, developer-tools, cli
```

> **Note on Indexing:** Both [Zigistry](https://zigistry.dev) and [ZigPkg](https://zigpkg.org) discover packages automatically by crawling GitHub repositories tagged with `zig-package` and `zig-library` that contain a valid `build.zig.zon`.

### Suggested Release Tag & Commands
Once local review is complete:

```bash
git tag -a v0.1.0 -m "Release v0.1.0: Initial Zig package release"
git push origin v0.1.0
```

### GitHub Release Notes (v0.1.0)

**Title:** `v0.1.0: Spend-Aware, Expiry-First Model Routing Engine`

```markdown
### What is router?

`router` is a spend-aware, **expiry-first** model routing engine written in pure Zig 0.17. It models model routing as a min-cost allocation linear program (LP) with budget constraints and solves the dual shadow prices ($\lambda$) to guarantee that expiring trial credits burn before touching real money.

### Highlights in v0.1.0

- **Embeddable Zig Package:** Exposes `@import("router")` with `.name = .router` in `build.zig.zon` and `build.zig`.
- **Zero-Allocation Classifier:** `router.classify` runs purely on stack memory to categorize tasks (`trivial`, `code`, `hard`, `plan`) in sub-microseconds.
- **LP Dual Shadow Price Solver:** Subgradient ascent solver computes marginal credit value $\lambda_j = \mathbb{1}[\text{cash}] + \pi_j$.
- **Provider-Aware Tier Multipliers:** Discounts for `flex` and `batch` tiers are scoped per-provider, preventing global scale distortion.
- **Local Control Plane (`routerctl`):** Truecolor terminal UI dashboard, OpenAI-compatible proxy bridge, and JSON control protocol.

### Package Consumption

```bash
zig fetch --save git+https://github.com/cjs675/routerctl#v0.1.0
```

Wire into `build.zig`:

```zig
const router_dep = b.dependency("router", .{
    .target = target,
    .optimize = optimize,
});
exe.root_module.addImport("router", router_dep.module("router"));
```
```

---

## 2. Ziggit (ziggit.dev) Showcase Post

**Title:**
> Showcase: router – Spend-aware, expiry-first model routing engine in Zig

**Body:**

```markdown
Hi everyone,

I'd like to share **[router](https://github.com/cjs675/routerctl)**, a native Zig engine and package for intelligent LLM routing.

### The Problem

A naive `min($/token)` model selector burns your hard cash while expiring trial credits (e.g. $90 expiring Alibaba credits, $100 Bedrock credits, Vertex trials) sit idle and rot.

To solve this, routing shouldn't just pick the cheapest model in absolute dollar terms—it should pick the cheapest model **given which dollars you would otherwise waste**.

### The Mathematical Formulation & Zig Implementation

`router` models this as a min-cost allocation linear program:

$$\min_{x \ge 0} \sum_k \sum_{m \in \mathcal{C}} x_{k,m} p_m \quad \text{s.t.} \quad \sum_m x_{k,m} = D_k, \quad \sum_k \sum_{m: b(m)=j} x_{k,m} p_m \le B_j$$

Taking the dual yields shadow prices $\pi_j = \frac{\partial}{\partial B_j}(\min \text{cash spend})$. By complementary slackness, any unexhausted expiring credit has $\pi_j = 0 \implies \lambda_j = 0$, mathematically guaranteeing that expiring credits are treated as free until they face scarcity.

### Architectural & Allocator Highlights

- **Zero-Allocation Hot Path:** The heuristic classifier (`core.classify`) runs purely on stack buffers with zero heap allocations, ensuring routing lookups add virtually zero overhead (<0.5ms).
- **Arena-Backed Configuration:** The model catalog and ledger load through an arena allocator, keeping allocations deterministic and cleanup instantaneous.
- **Dual Ascent Solver:** `policy.rebalance` implements subgradient ascent directly in Zig to solve for shadow prices across multi-provider demand profiles.
- **Clean Module Export:** Packaged for Zig 0.17 via `build.zig.zon` and `b.addModule("router", ...)`.

### Quick Code Example

```zig
const std = @import("std");
const router = @import("router");

pub fn main() !void {
    // 1. Allocation-free task classification
    const task = "add a sort option to the toolbar";
    const class = router.classify(task); // .code

    // 2. Compute effective cost with dual shadow price
    const est = router.Est.forPrompt(task);
    const model = router.Model{
        .ref = "bedrock/anthropic.claude-sonnet-4",
        .provider = "bedrock",
        .id = "anthropic.claude-sonnet-4",
        .in = 3.0,
        .out = 15.0,
        .cap = 85,
        .bucket = "bedrock_credit",
    };

    // Unexhausted credits have lambda = 0.0 (mathematically free)
    const cost = router.effectiveCost(model, 0.0, est, 1.0);
    std.debug.print("Effective cost: ${d:.6}\n", .{cost.v}); // $0.000000
}
```

### Questions for the Community

1. **Module Hierarchy:** Currently `root.zig` re-exports both namespaces (`core`, `catalog`, `policy`) and top-level helpers (`classify`, `effectiveCost`, `Model`). Does this match the ergonomics you expect when importing third-party Zig libraries?
2. **Zig 0.17 Package Manager:** Any tips on package version pinning and cross-platform artifact caching as Zig 0.17 approaches 1.0?

Repository: https://github.com/cjs675/routerctl  
Docs & Proofs: https://cjs675.github.io/routerctl/

Feedback, issues, and code reviews are very welcome!
```

---

## 3. Reddit r/Zig Post

**Title:**
> [Showcase] router: Spend-aware, expiry-first LLM routing engine with LP dual shadow price solver in Zig

**Body:**

```markdown
Hey r/Zig,

I just tagged and prepared **[router](https://github.com/cjs675/routerctl)** for decentralized package consumption via `zig fetch`.

### Why?
Most LLM routers do naive `min($/token)` sorting. If you have $90 in Alibaba credit expiring in 30 days and $4 in real cash on OpenRouter, a naive router spends your cash on cheap models and lets your expiring credits rot.

`router` solves this by formulating routing as a min-cost allocation linear program (LP). It computes the **shadow price** ($\lambda$) of each funding bucket using subgradient dual ascent in Zig. If a credit has slack (would not be exhausted before expiry), complementary slackness sets $\lambda = 0$—mathematically forcing the router to burn expiring credits first.

### Key Zig Details
- **Zero-Allocation Classifier:** Prompt classification (`router.classify`) uses stack-only buffers with zero allocations.
- **Embedded or Standalone:** Consumable as a native Zig package via `@import("router")` or as a standalone CLI / local proxy control plane.
- **Tested on Zig 0.17.1:** Includes unit tests, cross-compilation verification (Linux/macOS), and `zig build docs` generation.

### Using it in your `build.zig.zon`

```bash
zig fetch --save git+https://github.com/cjs675/routerctl#v0.1.0
```

```zig
const router_dep = b.dependency("router", .{
    .target = target,
    .optimize = optimize,
});
exe.root_module.addImport("router", router_dep.module("router"));
```

GitHub: https://github.com/cjs675/routerctl  
Documentation & Math: https://cjs675.github.io/routerctl/

Would love any feedback on the API ergonomics or allocator usage!
```
