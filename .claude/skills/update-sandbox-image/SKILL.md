---
name: Sandbox Image Changes
description: This skill should be used when the user asks to "update the Dockerfile", "add a package to the sandbox", "install X in the container", "bump the base image", "add a tool to the sandbox image", "pin a version in the image", or reports that a tool is missing from the sandbox. Covers .devcontainer/Dockerfile in this repo, what can be verified without a rebuild, and the sh-not-bash pitfalls in RUN.
version: 0.1.0
---

# Changing the sandbox image

`.devcontainer/Dockerfile` builds the image this sandbox runs. An edit does nothing until the
image is rebuilt on the host and a new container is launched.

## Before editing: what a rebuild costs and who runs it

The rebuild cannot run inside the sandbox. `docker build` needs open network, and the runtime
firewall blocks nearly everything the build fetches — `download.docker.com`, `nixos.org`,
`claude.ai`, `static.rust-lang.org`, the near-sandbox S3 bucket. Only the host can build:

```bash
./run-sandbox.sh --build            # add the opt-in flags the launch needs
```

`run-sandbox.sh` builds from `~/personal-repositories/claude-code/.devcontainer`, **not** from
whatever is mounted at `/workspace`. Confirm the edits exist at that host path, or the build
silently uses the old file.

Two consequences worth stating to the user up front:

- **Cost.** A change to `FROM` or to any early layer invalidates everything after it. The long
  pole is the `nix develop github:near/mpc` prime near the end; `--build-arg PRIME_MPC_NIX=false`
  skips it for a fast iteration.
- **Ordering.** Put volatile, cheap, frequently-edited steps late so a routine change does not
  invalidate the Rust toolchain and cargo tool layers.

## Verify as much as possible without a rebuild

Do these before asking for a rebuild — each one has caught a real defect:

```bash
# 1. Parse and lint every instruction, no execution
docker build --check -f .devcontainer/Dockerfile --build-arg TZ=Asia/Dubai .devcontainer

# 2. Confirm a base image tag exists, without pulling it
docker manifest inspect node:20-trixie >/dev/null && echo exists

# 3. Interrogate a candidate base directly - glibc, codename, package versions
docker run --rm node:20-trixie sh -c '. /etc/os-release && echo $VERSION_CODENAME'
docker run --rm node:20-trixie ldd --version | head -1

# 4. Prove a prebuilt binary will actually load on the new base
docker run --rm -v /opt/near-sandbox:/opt/near-sandbox:ro node:20-trixie \
  /opt/near-sandbox/near-sandbox --version
```

Run `scripts/check-dockerfile.sh` for the linting and the static pitfall checks together.

Shell logic inside a `RUN` can also be tested standalone in this container before committing
to a rebuild — extract the loop or the heredoc body, parameterize the paths it references, and
run it. That is how to check failure propagation and `sed` extraction, not by reasoning about
it.

## Pitfalls specific to this Dockerfile

### RUN executes under `sh`, not bash

- **No `pipefail`.** `curl ... | tar -xz` reports only tar's status, so a truncated download
  passes silently. Download to a file, then extract as a separate command.
- **A `for` loop swallows failures.** With `&&`-chained bodies, a failing iteration just moves
  to the next one and the instruction can still exit 0. End each iteration with `|| exit 1`.
- **Keep comments above the instruction.** A `#` line inside a continuation depends on the
  parser stripping it before the shell sees one joined line.

### Root and user bracketing

The file alternates between `USER root` and `USER node`. Any step needing root must be
bracketed and must return to `USER node`, and the file must end as `node`. Adding a root step
and forgetting to switch back changes the user for every later layer and for the container.

### Heredocs are deliberately both quoted and unquoted

`cat >> /etc/zsh/zshenv <<EOF` expands at build time — used to bake values discovered during
the build, such as `LIBCLANG_PATH` from a `find`. `<<'EOF'` reaches the file verbatim — used
for logic that must evaluate per shell at runtime. Choosing the wrong one either freezes
runtime logic or mangles build-time values. Check which is intended.

### Getting environment to interactive shells

`ENV` covers static values. Values derived during the build, or logic that must run per shell,
go into `/etc/zsh/zshenv` (root-owned, so write it in a root-bracketed step).

### Prebuilt binaries and glibc

A prebuilt `-gnu` binary may need a newer glibc than the base provides; a `musl` target runs
anywhere, which is why `cargo-make` is installed that way. After downloading any binary in the
build, run it (`--version`) in the same instruction so a mismatch fails the build instead of
surfacing later as a confusing runtime error.

### Version pins cite their source

Pins in this file track upstream files — mpc's `rust-toolchain.toml`, `nix/cargo-tools.nix`,
`nix/cargo-near.nix`, `crates/test-utils/src/lib.rs`. Keep the comment naming where a pin comes
from, so the next bump is a lookup rather than an investigation.

### New ARGs are not settable by the host until wired up

Adding `ARG FOO=default` lets the Dockerfile use it, but the host cannot override it until
`--build-arg FOO=...` is added to the `docker build` invocation in `run-sandbox.sh`. Without
that, only the default is ever used.

### Content under a volume-mounted path can be invisible

`run-sandbox.sh` mounts named volumes over `/home/node/.local`, `/nix`, `/home/node/.claude`,
`/var/lib/docker` and `/commandhistory`. Docker populates a named volume from the image only on
its **first** mount, so files a new Dockerfile step adds under those paths stay hidden on
existing volumes. Adding image content there requires a seeding guard in `run-sandbox.sh` —
copy the pattern already used for `.local` and `/nix`.

### Runtime needs either baking or an allowlist entry

The build has open network; the container does not. Anything required at runtime must be baked
into the image or added to the firewall allowlist. For the allowlist route, use the
`allowlist-domain` skill — new hosts there belong behind an opt-in flag.

## Verifying after the rebuild

State the acceptance check as a command whose output distinguishes success from failure, and
have it target the specific change:

```bash
ldd --version | head -1                 # base image bump
<tool> --version                        # a newly installed tool
echo "$SOME_VAR"                        # a new ENV or zshenv value
```

Preserved build artifacts under `/workspace/target` survive a base bump — glibc is forward
compatible, so binaries built on an older base still run on a newer one.

## Reference

Anchors in `.devcontainer/Dockerfile` (grep rather than trusting line numbers):

- `FROM ` — base image, with the reason for the current choice
- `apt-get install` — system packages; Debian release determines their versions
- `--default-toolchain` — Rust pins
- `cargo binstall` — cargo tool pins tracking mpc's nix files
- `/etc/zsh/zshenv` — both heredoc styles, build-time and runtime
- `NEAR_SANDBOX_VERSIONS` — per-version binary bake plus its `--version` smoke test
- `PRIME_MPC_NIX` — the expensive layer, and how to skip it
- `COPY init-firewall.sh` — scripts baked in, hence the rebuild requirement

### Scripts

- **`scripts/check-dockerfile.sh`** — runs `docker build --check`, confirms the `FROM` tag
  exists, and flags the `sh`-semantics and `USER`-bracketing pitfalls above. Run before
  requesting a rebuild.

### Related

- **`allowlist-domain`** skill — for the firewall side, when a change needs runtime network.
