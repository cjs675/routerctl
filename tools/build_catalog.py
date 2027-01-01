#!/usr/bin/env python3
"""
build_catalog.py - fuse live provider data with the curated pool into catalog/models.json.

Sources:
  * OpenRouter  : live GET https://openrouter.ai/api/v1/models  (pricing + context)
  * Bedrock     : `aws bedrock list-foundation-models` (existence) + static fallback prices,
                  or live AWS Price List prices with --live-bedrock
  * Curated     : catalog/quality.json  (capability + task-class fit + static prices)
  * Registry    : catalog/buckets.json  (providers, budget buckets, bars, lambda overrides)

Only stdlib + the `aws` CLI are required.
"""
from __future__ import annotations
import argparse, json, subprocess, sys, urllib.request
from datetime import datetime, timezone
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
CAT = ROOT / "catalog"
BEDROCK_REGION = "us-east-2"

def load(p: Path) -> dict:
    return json.loads(p.read_text())

def fetch_openrouter() -> dict:
    req = urllib.request.Request(
        "https://openrouter.ai/api/v1/models",
        headers={"User-Agent": "routerctl-catalog/0.1"},
    )
    with urllib.request.urlopen(req, timeout=30) as r:
        return json.load(r)

def aws_json(*args: str):
    try:
        out = subprocess.run(["aws", *args, "--output", "json"],
                             capture_output=True, text=True, timeout=60)
        if out.returncode != 0:
            print(f"  ! aws {' '.join(args[:2])} failed: {out.stderr.strip()[:160]}", file=sys.stderr)
            return None
        return json.loads(out.stdout or "{}")
    except Exception as e:
        print(f"  ! aws error: {e}", file=sys.stderr)
        return None

def bedrock_existing() -> set[str] | None:
    d = aws_json("bedrock", "list-foundation-models", "--region", BEDROCK_REGION)
    if not d:
        return None
    return {m["modelId"] for m in d.get("modelSummaries", [])}

_PRICE_CACHE: dict = {}
_CACHE_PATH = CAT / ".bedrock-prices.json"


def _load_price_cache() -> None:
    global _PRICE_CACHE
    if _CACHE_PATH.exists():
        try:
            _PRICE_CACHE = json.loads(_CACHE_PATH.read_text())
            print(f"  price cache: {len(_PRICE_CACHE)} model(s) from {_CACHE_PATH.name}")
        except Exception:
            _PRICE_CACHE = {}


def _save_price_cache() -> None:
    try:
        _CACHE_PATH.write_text(json.dumps(_PRICE_CACHE, indent=1))
    except Exception as e:
        print(f"  ! could not write price cache: {e}", file=sys.stderr)


def bedrock_live_price(model_id: str) -> tuple[float, float] | None:
    """Per-1M-token input/output price for us-east-2, from the Price List API.

    Cached: one AWS call per model, reused across runs.
    """
    if model_id in _PRICE_CACHE:
        return tuple(_PRICE_CACHE[model_id])  # only successful lookups are cached

    d = aws_json("pricing", "get-products", "--service-code", "AmazonBedrock",
                 "--region", "us-east-1", "--max-results", "100",
                 "--filters", f'Field=model,Type=TERM_MATCH,Value={model_id}')
    price = None
    if d:
        inp = out = None
        for p in d.get("PriceList", []):
            item = json.loads(p) if isinstance(p, str) else p
            terms = item.get("terms", {}).get("OnDemand", {})
            for t in terms.values():
                for dim in t.get("priceDimensions", {}).values():
                    desc = (dim.get("description") or "").lower()
                    unit = dim.get("unit", "")
                    if "1k token" not in unit.lower():
                        continue
                    if "batch" in desc or "cache" in desc:
                        continue
                    usd = float(dim.get("pricePerUnit", {}).get("USD", "0") or 0)
                    if "input" in desc and inp is None:
                        inp = usd
                    elif "output" in desc and out is None:
                        out = usd
        if inp is not None and out is not None:
            price = (inp * 1000.0, out * 1000.0)  # per-1K -> per-1M
    if price:
        _PRICE_CACHE[model_id] = list(price)  # never cache a failure
    return price

# Fraction of the input price paid for tokens already in the provider's prompt
# cache. Tunable: 1.0 means "no caching" and disables the cache-aware comparison.
CACHE_READ = {"anthropic": 0.1, "openai": 0.5, "deepseek": 0.5}


def cache_read_for(provider: str, mid: str) -> float:
    if provider in ("bedrock", "openrouter"):
        for family, ratio in CACHE_READ.items():
            if mid.startswith(family + ".") or mid.startswith(family + "/"):
                return ratio
    return 1.0


def main() -> int:
    ap = argparse.ArgumentParser()
    ap.add_argument("--live-bedrock", action="store_true",
                    help="query the AWS Price List API for Bedrock prices (slow; ~1 call/model)")
    args = ap.parse_args()

    if args.live_bedrock:
        _load_price_cache()

    quality = load(CAT / "quality.json")
    buckets_cfg = load(CAT / "buckets.json")
    pool = quality["pool"]
    static = quality.get("_static_prices_usd_per_mtok", {})
    bucket_of_provider = {b["provider"]: b["id"] for b in buckets_cfg["buckets"]
                          if b["kind"] not in ("free_quota",) and b["id"] != "bedrock_spend"}
    free_bucket = next((b["id"] for b in buckets_cfg["buckets"] if b["kind"] == "free_quota"), None)

    def pick_bucket(provider: str, mid: str, default: str) -> str:
        for rule in buckets_cfg.get("bucket_rules", []):
            if rule.get("provider") == provider and mid.startswith(rule.get("id_prefix", "")):
                return rule["bucket"]
        return default

    print("Fetching OpenRouter catalog ...")
    or_models = {m["id"]: m for m in fetch_openrouter().get("data", [])}
    print(f"  {len(or_models)} models")

    print(f"Checking Bedrock model availability in {BEDROCK_REGION} ...")
    bd_existing = bedrock_existing()
    if bd_existing is None:
        print("  (skipped - no AWS credentials; prices come from static table)")

    models: list[dict] = []
    skipped: list[str] = []

    for ref, meta in pool.items():
        provider, _, mid = ref.partition("/")
        default_bucket = bucket_of_provider.get(provider, provider + "_unknown")
        entry = {
            "ref": ref, "provider": provider, "id": mid,
            "in": 0.0, "out": 0.0, "ctx": 0,
            "cap": meta["cap"], "classes": meta["classes"],
            "bucket": pick_bucket(provider, mid, default_bucket),
            "price_known": False, "source": "",
            "cache_read": cache_read_for(provider, mid),
        }
        if provider == "openrouter":
            m = or_models.get(mid)
            if not m:
                skipped.append(f"{ref} (not in live OpenRouter catalog)")
                continue
            entry["in"] = float(m["pricing"]["prompt"]) * 1e6
            entry["out"] = float(m["pricing"]["completion"]) * 1e6
            entry["ctx"] = int(m.get("context_length") or 0)
            entry["price_known"] = True
            entry["source"] = "live:openrouter"
        elif provider == "bedrock":
            if bd_existing is not None and mid not in bd_existing:
                skipped.append(f"{ref} (not available in {BEDROCK_REGION})")
                continue
            price = bedrock_live_price(mid) if args.live_bedrock else None
            if price:
                entry["in"], entry["out"] = price
                entry["price_known"] = True
                entry["source"] = "live:aws-pricelist"
            elif ref in static:
                entry["in"] = static[ref]["in"]
                entry["out"] = static[ref]["out"]
                entry["price_known"] = False
                entry["source"] = "static:estimated"
            else:
                skipped.append(f"{ref} (no price)")
                continue
        elif ref in static:
            entry["in"] = static[ref]["in"]
            entry["out"] = static[ref]["out"]
            entry["price_known"] = False
            entry["source"] = "static:estimated"
        else:
            skipped.append(f"{ref} (no price)")
            continue
        models.append(entry)

    # OpenRouter ':free' models as a free_quota tier (cap kept deliberately modest).
    if free_bucket:
        n_free = 0
        for mid, m in or_models.items():
            if not mid.endswith(":free"):
                continue
            models.append({
                "ref": f"openrouter/{mid}", "provider": "openrouter", "id": mid,
                "in": 0.0, "out": 0.0, "ctx": int(m.get("context_length") or 0),
                "cap": 60, "classes": ["trivial"],
                "bucket": free_bucket, "price_known": True, "source": "live:openrouter", "free": True,
            })
            n_free += 1
        print(f"  + {n_free} OpenRouter ':free' models -> {free_bucket}")

    # User-defined models that aren't in any provider catalog (Azure deployments,
    # Copilot, ...). Written by `routerctl pick` when you enter one by hand.
    manual_path = CAT / "manual.json"
    if manual_path.exists():
        try:
            manual = json.loads(manual_path.read_text()).get("models", [])
            for m in manual:
                m.setdefault("price_known", False)
                m.setdefault("source", "manual")
                models.append(m)
            if manual:
                print(f"  + {len(manual)} manual model(s) from catalog/manual.json")
        except Exception as e:
            print(f"  ! catalog/manual.json unreadable: {e}", file=sys.stderr)

    src: dict[str, int] = {}
    for m in models:
        src[m["source"]] = src.get(m["source"], 0) + 1

    out = {
        "generated_at": datetime.now(timezone.utc).isoformat(timespec="seconds"),
        "bedrock_region": BEDROCK_REGION,
        "counts": {
            "total": len(models),
            "live_priced": sum(1 for m in models if m["price_known"]),
            "static_priced": sum(1 for m in models if not m["price_known"]),
            "skipped": len(skipped),
        },
        "sources": dict(sorted(src.items())),
        "skipped": skipped,
        "models": sorted(models, key=lambda m: (m["provider"], m["cap"], m["in"])),
    }
    (CAT / "models.json").write_text(json.dumps(out, indent=1))
    if args.live_bedrock:
        _save_price_cache()

    # NOTE: buckets.json is hand-authored input - never rewritten here.

    print(f"\nWrote catalog/models.json: {out['counts']}")
    print(f"  price sources: {out['sources']}")
    if skipped:
        print("Skipped:")
        for s in skipped:
            print("  -", s)
    return 0

if __name__ == "__main__":
    raise SystemExit(main())
