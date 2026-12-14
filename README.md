# l80-bench

A single Docker image bundling **[L80-CLI](https://github.com/launch80/L80-CLI)**,
**[BetterBench](https://github.com/GGZ14/BetterBench)** and
**[QualityBench](https://github.com/launch80/QualityBench)** for benchmarking
OpenAI-compatible inference endpoints (vLLM, radiance, llama.cpp server, etc.).

One image, deterministic pins, one-command updates. Designed to run as a
compose app on a homelab NAS or any Docker host.

---

## What's inside

| Component | Role |
|---|---|
| **L80-CLI** | Orchestrator: resolves, runs and (optionally) publishes benchmark tools |
| **BetterBench** | Performance benchmark — throughput, latency, TTFT against an endpoint |
| **QualityBench** | Quality benchmark — accuracy tasks (gsm8k, ifeval, code tasks, …) with paired-delta comparison between runs |

Base image: `debian:trixie-slim` + [uv](https://docs.astral.sh/uv/) (pinned) + Python 3.12.
All benchmark artifacts are written under `/results` (bind-mount it to keep them).
The image also carries GPU telemetry tools (`rocm-smi`, `rocminfo`, `pciutils`)
so BetterBench ≥ v26.12.1.1 can capture host hardware in its reports — see
[GPU reporting](#gpu-reporting).

## Repository layout

```
l80-bench/
├── versions.env                  # single source of truth for all version pins
├── Dockerfile                    # builds the toolbox image
├── docker-compose.yml            # compose app definition (app + debug shell)
├── scripts/
│   └── update-l80-bench.sh       # update workflow (dry-run / --apply)
├── results/                      # benchmark artifacts (bind mount target)
└── config/                       # L80 config / tokens (bind mount target)
```

## Quick start

### 1. Build

```bash
docker compose build
```

The build is deterministic: every tool is pinned to an exact git commit
(see **Version pins** below) and the L80 release tarball is verified against
its published `checksums.txt`.

### 2. Verify

```bash
docker compose run --rm l80-bench L80 version
docker compose run --rm l80-bench L80 tools check
```

`tools check` should show BetterBench and QualityBench satisfied by the
pre-installed console scripts — **not** by a runtime `uvx` bootstrap. If it
bootstraps, the pre-installed tools didn't satisfy the manifest and something
is off; investigate before trusting runs.

### 3. Benchmark

Point it at your endpoint (the container needs network reachability to it —
see [Networking](#networking)):

```bash
# Performance (BetterBench)
docker compose run --rm l80-bench L80 betterbench \
  --endpoint http://<host>:<port>/v1 \
  --model <model-id> \
  --note server_gpu=amd --note quant=<quant> --note engine=vllm --note tp=2

# Quality (QualityBench) — one-time setup first
docker compose run --rm l80-bench L80 qualitybench setup
docker compose run --rm l80-bench L80 qualitybench run \
  --endpoint http://<host>:<port>/v1 \
  --model <model-id> \
  --out results/run-1.json --yes
```

Interactive shell with the same tools and mounts:

```bash
docker compose run --rm l80-shell
```

## Version pins

**All pins live in [`versions.env`](versions.env)** — the single source of
truth. The Dockerfile copies it into the build, so editing a pin invalidates
exactly the tool-install layers.

| Key | Meaning |
|---|---|
| `L80_VERSION` | L80-CLI release tag (tracks the newest release) |
| `BB_REF` / `BB_TAG` | BetterBench commit SHA / tag |
| `QB_REF` / `QB_TAG` | QualityBench commit SHA / tag |

### Pin policy

Tool commits are taken from **the pinned L80 release's own manifest**
(`internal/pytool/manifest.json`), *not* from upstream's newest tags.
Rationale (L80-CLI `docs/tools.md`): a tool newer than the manifest pin may
emit a `results.json` the older renderer can't parse; the manifest pin is the
tool combination that L80 release was built and tested with.

Corollary: **a newer upstream tool tag alone is never a reason to rebuild.**
Only a new L80-CLI release moves the pins. (If you really want a newer tool
for one run, L80 supports runtime overrides — see below.)

### Deliberate exceptions

`BB_REF`/`BB_TAG` currently sit **deliberately ahead** of L80 v1.4.1's manifest
pin (v0.6.1): bumped to **v26.12.1.1** for the report redesign + host hardware
capture. Compatibility was verified before bumping — `RESULTS_SCHEMA` is
unchanged (=2), so results.json stays parseable by L80 v1.4.1's renderer, and
the manifest's `min_version` 0.6.1 is satisfied. If a future bump changes the
results schema, wait for an L80 release that pins it (or force per-run via
`L80_BETTERBENCH`). The full rationale lives in `versions.env` comments.

## Updating

```bash
./scripts/update-l80-bench.sh           # dry-run: show current vs available pins
./scripts/update-l80-bench.sh --apply   # rewrite versions.env + rebuild + smoke-check
```

What the script does:

1. Checks the newest L80-CLI release via the GitHub API.
2. If there's a new release, reads its manifest and shows a
   current → new diff for every pin.
3. `--apply`: backs up `versions.env` to `.bak`, rewrites the pins,
   rebuilds with `--no-cache`, then smoke-checks with
   `L80 version` + `L80 tools check` inside the fresh image.

Environment overrides:

| Var | Effect |
|---|---|
| `REPO_ROOT` | Directory holding `versions.env` + `docker-compose.yml` (default: parent of `scripts/`) |
| `GH_TOKEN` | GitHub token to lift API rate limits (60 req/hr unauthenticated) |
| `DRY_RUN=1` | Force dry-run even with `--apply` |

Manual updates work too: edit `versions.env`, then `docker compose build`.

## Runtime tool overrides

L80 resolves each tool in this order:

1. Override env var used as a command line verbatim: `L80_BETTERBENCH`,
   `L80_QUALITYBENCH`, `L80_PWDET`, `L80_DASHBOARD`
2. Console script on `PATH`, if `<exe> <version_cmd>` meets the manifest's
   `min_version`
3. `uvx` bootstrap of the manifest-pinned commit (requires network at run time)

To force a specific tool build for one run without rebuilding the image:

```bash
L80_QUALITYBENCH="uvx --from 'qualitybench @ git+https://github.com/launch80/QualityBench@<sha>' qualitybench" \
  docker compose run --rm l80-bench L80 qualitybench ...
```

## API keys

Benchmark tools talk to OpenAI-compatible endpoints and may need a bearer
key. **Keys go via environment variables, never on the command line:**

| Tool | Env var |
|---|---|
| BetterBench | `BETTERBENCH_API_KEY` (or `OPENAI_API_KEY`) |
| QualityBench | `QUALITYBENCH_API_KEY` |
| L80 publish | `L80_TOKEN` |

Set them in the compose `environment:` block (or pass with `-e` for a
one-off):

```yaml
    environment:
      BETTERBENCH_API_KEY: "sk-..."
      QUALITYBENCH_API_KEY: "sk-..."
```

## Networking

The default compose app runs on the **bridge network** with no published
ports (it's a CLI, not a service). It reaches your endpoint over the bridge.

If your inference server binds **localhost only** (e.g. `127.0.0.1:8078`),
the bridge cannot reach it via the host's LAN IP. Use host networking:

```yaml
    network_mode: host
```

…then point `--endpoint` at `http://127.0.0.1:<port>/v1`.

## GPU reporting

BetterBench ≥ v26.12.1.1 captures host hardware (CPU, RAM, GPU) at run time and
embeds it in the report header. For AMD GPUs the capture shells out to
`rocm-smi` (plus `nvidia-smi`/`lspci` fallbacks), so the image ships
`rocm-smi`, `rocminfo` and `pciutils` in its base layer.

To make the GPU visible to benchmarks, the container needs the AMD device
nodes and group access — in the compose app:

```yaml
    devices:
      - /dev/kfd
      - /dev/dri
    group_add:
      - video
      - render
```

Verify passthrough inside the container:

```bash
docker compose run --rm l80-bench rocm-smi --showproductname --csv
```

This should print one row per GPU. If it errors or prints nothing, the device
nodes/GIDs aren't reaching the container — fix that before trusting GPU fields
in reports (missing tools or device nodes only degrade the report; they never
fail a benchmark run).

> [!NOTE]
> **GPU names come from `pci.ids`, not rocm-smi.** rocm-smi has no built-in
> name table — it resolves the "Card Series" name by looking the PCI ID up in
> `/usr/share/misc/pci.ids` (Debian's `hwdata` package). When the ID is missing
> from that database it falls back to the raw ID, and BetterBench reports e.g.
> `2 × 0x7551` instead of `2 × Navi 48 [Radeon AI PRO R9700]`. Debian's hwdata
> snapshot predates recent GPUs (the R9700 / `1002:7551` is absent even from
> current sid), which is why this happens on fresh distro packages.
> **This image fixes it at build time:** `scripts/merge-pciids.py` merges the
> missing entries from the upstream [pciids](https://github.com/pciutils/pciids)
> database into the image's `pci.ids` (idempotent; verified against trixie's
> hwdata 0.394). Names resolve at run time with no network access. If you rebuild
> on a base whose hwdata already knows your GPU, the merge is a no-op.

## QualityBench code tasks

QualityBench's code tasks (humaneval, mbpp, lcb) execute model-generated code
inside nested containers, which requires a Docker/Podman socket:

```yaml
    # Trusted-network risk: the socket grants the container root on the host
    # docker daemon. Mount only if you need code tasks and trust the setup.
    # - /var/run/docker.sock:/var/run/docker.sock
```

Alternatives:

- Skip code tasks with `--tasks gsm8k,ifeval,...`
- `--sandbox native` runs model code directly on the machine — **only on a
  disposable box**, never a NAS or anything you care about.

Some QualityBench tasks also need server-side capabilities enabled on your
inference server (logprobs for logprob tasks, tool-choice parsing for bfcl,
long context for needle, a reasoning parser for `--thinking on`). A task
erroring usually means a missing server flag, not a model failure — check
the `run.log` under the output directory.

## Outputs

Everything the tools write lives under `/results` (bind-mounted to `./results`):

- BetterBench: run summaries and reports per invocation
- QualityBench `run`: `<out>.json` (summary, `bench.qualitybench.v1`),
  `<out>.html` (self-contained offline report), `<out>.qb/` (per-item
  records, raw harness output, logprobs, `run.log`)
- Compare two runs (paired deltas + verdicts):

```bash
docker compose run --rm l80-bench L80 qualitybench compare results/run-1.json results/run-2.json
```

`--quick` runs a fixed tenth of each task's items; quick runs only compare
with quick runs.

## Troubleshooting

| Symptom | Fix |
|---|---|
| `uv: not found` during build | uv installer defaults to `~/.local/bin`, which isn't on later layers' PATH — ensure the Dockerfile passes `UV_INSTALL_DIR=/usr/local/bin` |
| `sha256sum: ... No such file or directory` | Tarball downloaded under a different name than `checksums.txt` lists — download under the release filename |
| `tools check` bootstraps via uvx | Pre-installed console scripts didn't meet `min_version` — check the tool-install build steps |
| Connection refused/timeout to endpoint | Bridge can't reach a localhost-only server — use `network_mode: host` |
| GitHub API rate limit during update | Set `GH_TOKEN` |
| `--apply` build fails after pins rewritten | Pins are already updated; fix the Dockerfile, rebuild, or restore `versions.env.bak` |
| `WARN: rocm-smi not functional` at build | The binary installed but can't talk to a GPU in the build container — expected without passthrough; verify with `rocm-smi --showproductname --csv` in a run container that has `devices:`/`group_add:` |
| GPU shows as `0x7551`-style IDs instead of a name | The ID is missing from the image's `pci.ids` (rocm-smi's name source) — rebuild to re-run the upstream pciids merge, or check [GPU reporting](#gpu-reporting) |

## License

This repository's **own files** (Dockerfile, docker-compose.yml,
versions.env, scripts/, docs) are licensed under the
[MIT License](LICENSE).

The **bundled tools retain their upstream licenses** and this repo grants no
rights to them — see [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md). Notably,
L80-CLI currently ships without a license (all rights reserved); review
upstream terms before any redistribution of an image containing it.
BetterBench and QualityBench are Apache-2.0.