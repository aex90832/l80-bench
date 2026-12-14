# syntax=docker/dockerfile:1
# =============================================================================
# L80 Benchmark Toolbox — L80-CLI + BetterBench + QualityBench in one image
#
# Build on the NAS:        docker compose build
# Verify:                  docker compose run --rm l80-bench L80 tools check
# Run a benchmark:         docker compose run --rm l80-bench \
#                            L80 betterbench --endpoint http://192.168.2.2:8078/v1 \
#                              --model Qwen4-35B-A3B --quick
#
# Pin policy (L80-CLI docs/tools.md): each L80 release pins every Python tool
# to one git commit; uvx bootstraps the pinned code only when the tool is not
# already on PATH. We pre-install the pinned versions at build time so runs are
# deterministic and work without network.
#
# ALL PINS LIVE IN versions.env (single source of truth). Update workflow:
#   ./scripts/update-l80-bench.sh           # dry-run: show pinned vs latest
#   ./scripts/update-l80-bench.sh --apply   # rewrite pins + rebuild + smoke-check
# or edit versions.env by hand, then: docker compose build
# =============================================================================
FROM debian:trixie-slim

ARG DEBIAN_FRONTEND=noninteractive
RUN apt-get update && apt-get install -y --no-install-recommends \
        ca-certificates \
        curl \
        git \
        bash \
        python3 \
        rocm-smi \
        rocminfo \
        pciutils \
    && rm -rf /var/lib/apt/lists/*

# --- GPU telemetry tools -------------------------------------------------------
# BetterBench's gpu_info() shells out to rocm-smi / nvidia-smi / lspci to fill
# the report's GPU fields; without these binaries the report silently shows no
# GPU info. Package names verified against Debian trixie repos: the CLI lives
# in binary package `rocm-smi` (source rocm-smi-lib 6.1.2-1 — the lib package
# `rocm-smi-lib` alone ships only the librocm_smi64 shared library, not the
# binary); rocminfo 6.1.2-2; pciutils. Guard warns at build time but does not
# fail: absence only degrades the report, it doesn't break benchmarks.
#
# rocm-smi resolves GPU names by reading /usr/share/misc/pci.ids (with
# /usr/share/hwdata and /usr/share/pci.ids as fallbacks). Debian's hwdata
# snapshot predates recent GPUs, so e.g. the R9700 (1002:7551) is unknown and
# rocm-smi falls back to printing the raw device ID — BetterBench then reports
# "2 × 0x7551" instead of the product name. Fix: at build time, merge the
# missing entries from the upstream pciids database into the local pci.ids
# (scripts/merge-pciids.py; idempotent, validated against trixie's hwdata).
# Run-time is network-free; the merge only affects name resolution.
COPY scripts/merge-pciids.py /tmp/merge-pciids.py
RUN set -eux; \
    ids=/usr/share/misc/pci.ids; \
    [ -f "$ids" ] || ids=/usr/share/hwdata/pci.ids; \
    curl -fsSL https://raw.githubusercontent.com/pciutils/pciids/master/pci.ids -o /tmp/pci.ids.upstream; \
    python3 /tmp/merge-pciids.py "$ids" /tmp/pci.ids.upstream; \
    rm -f /tmp/pci.ids.upstream /tmp/merge-pciids.py
RUN rocm-smi --version || echo "WARN: rocm-smi not functional at build time — GPU reporting needs /dev/kfd+GPU passthrough at run time"

# --- uv (pinned) -------------------------------------------------------------
# The installer defaults to ~/.local/bin and only PATH-patches via shell
# profiles, which don't apply to later build layers — pin the install dir
# to /usr/local/bin (already on PATH) so `uv` is found by every RUN below.
# Bumped 0.5.11 -> 0.13.15 (2026-12-13): installer URL scheme unchanged
# (https://astral.sh/uv/<version>/install.sh); verified both pinned tools
# still build with Python 3.12 under this uv before bumping.
ARG UV_VERSION=0.13.15
RUN curl -LsSf https://astral.sh/uv/${UV_VERSION}/install.sh | \
        env UV_INSTALL_DIR=/usr/local/bin INSTALLER_NO_MODIFY_PATH=1 sh
ENV UV_PYTHON_INSTALL_DIR=/opt/uv-python \
    UV_TOOL_BIN_DIR=/usr/local/bin \
    UV_LINK_MODE=copy

# --- Python toolchains used by the pinned tools ------------------------------
# qualitybench/betterbench: >=3.10 (3.12 satisfies all); pwdet: ==3.12.
RUN uv python install 3.12

# --- Pins (versions.env) -------------------------------------------------------
# Copied in so every build step reads the same source of truth. The COPY key
# makes Docker invalidate these layers whenever versions.env changes.
# Format: KEY=VALUE shell assignments (see versions.env for the keys).
COPY versions.env /tmp/versions.env

# --- Python tools, pinned to exact commits -----------------------------------
RUN set -eux; . /tmp/versions.env; \
    uv tool install --python 3.12 "betterbench @ git+https://github.com/GGZ14/BetterBench@${BB_REF}"; \
    uv tool install --python 3.12 "qualitybench @ git+https://github.com/launch80/QualityBench@${QB_REF}"; \
    uv cache clean

# --- L80 CLI (verified release tarball) --------------------------------------
RUN set -eux; . /tmp/versions.env; \
    curl -fsSL "https://github.com/launch80/L80-CLI/releases/download/${L80_VERSION}/L80_linux_amd64.tar.gz" \
        -o /tmp/L80_linux_amd64.tar.gz && \
    curl -fsSL "https://github.com/launch80/L80-CLI/releases/download/${L80_VERSION}/checksums.txt" \
        -o /tmp/checksums.txt && \
    grep " L80_linux_amd64.tar.gz$" /tmp/checksums.txt > /tmp/expected.sha256 && \
    cd /tmp && sha256sum -c /tmp/expected.sha256 && \
    tar xzf L80_linux_amd64.tar.gz && \
    install -m 0755 L80 /usr/local/bin/L80 && \
    ln -s /usr/local/bin/L80 /usr/local/bin/l80 && \
    rm -f /tmp/L80_linux_amd64.tar.gz /tmp/checksums.txt /tmp/expected.sha256 /tmp/L80 /tmp/versions.env

# --- Results layout -----------------------------------------------------------
# Everything the tools write lives under /results so one bind mount captures
# all benchmark artifacts and keeps them on the NAS.
ENV L80_HOME=/results \
    QUALITYBENCH_HOME=/results/qualitybench \
    BETTERBENCH_HOME=/results/betterbench \
    BETTERBENCH_NO_UPDATE_CHECK=1

# Smoke check at build time: L80 must accept the pre-installed tools
# (resolution order: override env -> console script on PATH -> uvx bootstrap).
RUN L80 version && L80 tools check || echo "WARN: 'L80 tools check' reported issues — inspect before relying on this image"

VOLUME /results
WORKDIR /results
CMD ["L80", "--help"]