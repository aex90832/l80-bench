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
    && rm -rf /var/lib/apt/lists/*

# --- uv (pinned) -------------------------------------------------------------
# The installer defaults to ~/.local/bin and only PATH-patches via shell
# profiles, which don't apply to later build layers — pin the install dir
# to /usr/local/bin (already on PATH) so `uv` is found by every RUN below.
ARG UV_VERSION=0.5.11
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