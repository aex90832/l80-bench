# Third-Party Notices

This repository is **aggregation tooling**: it builds a Docker image that
*installs* the tools listed below from their upstream sources. It is not a
derivative work of any of them. The files in this repository that are
original work (Dockerfile, docker-compose.yml, versions.env, scripts/,
README.md) are licensed under the MIT License — see `LICENSE`.

The bundled tools retain their own upstream licenses and terms. This repo
does **not** grant any rights to them.

---

## L80-CLI

- **Upstream:** https://github.com/launch80/L80-CLI
- **License:** ⚠️ **None / all rights reserved.** As of the pinned release
  (v1.4.1), the repository ships no LICENSE file (only
  `THIRD_PARTY_NOTICES.md`). Under default copyright law this means all
  rights are reserved by the authors.
- **How it's used here:** the build downloads the official release tarball
  and verifies it against the published `checksums.txt`. No rights are
  granted to L80-CLI by this repository.
- **Your responsibility:** review upstream terms before any redistribution
  of an image containing L80-CLI. For private/internal use this is
  generally unproblematic; for public redistribution, confirm with the
  authors.

## BetterBench

- **Upstream:** https://github.com/GGZ14/BetterBench
- **License:** Apache License 2.0
- **How it's used here:** installed via `uv tool install` at the exact
  commit pinned in `versions.env` (`BB_REF`).
- Apache-2.0 requires preservation of the license and notice files in any
  redistributed copy. The image installs the upstream package unmodified;
  the Apache-2.0 license text ships with the installed package.

## QualityBench

- **Upstream:** https://github.com/launch80/QualityBench
- **License:** Apache License 2.0
- **How it's used here:** installed via `uv tool install` at the exact
  commit pinned in `versions.env` (`QB_REF`).
- Same Apache-2.0 notice requirements as BetterBench.

---

## Note on pin provenance

Tool commits are taken from the pinned L80-CLI release's own
`internal/pytool/manifest.json`, not from upstream's newest tags — see the
README ("Version pins") for rationale. The manifest is the authoritative
record of which tool commits a given L80 release was tested with.