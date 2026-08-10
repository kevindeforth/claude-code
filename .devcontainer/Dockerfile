# trixie (Debian 13, glibc 2.41) rather than bookworm (2.36): the near-sandbox
# artifacts the e2e suites run need GLIBC_2.38/2.39, and bookworm cannot load them.
FROM node:20-trixie

ARG TZ
ENV TZ="$TZ"

ARG CLAUDE_CODE_VERSION=latest

# Install basic development tools and iptables/ipset
RUN apt-get update && apt-get install -y --no-install-recommends \
  less \
  git \
  procps \
  sudo \
  fzf \
  zsh \
  man-db \
  unzip \
  gnupg2 \
  gh \
  iptables \
  ipset \
  iproute2 \
  dnsutils \
  aggregate \
  jq \
  nano \
  vim \
  make \
  curl \
  libssl-dev \
  pkg-config \
  clang \
  llvm \
  libclang-dev \
  libudev-dev \
  libdbus-1-dev \
  liblz4-dev \
  libzstd-dev \
  libbz2-dev \
  libsnappy-dev \
  zlib1g-dev \
  binaryen \
  python3 \
  python3-pip \
  python3-keyring \
  postgresql \
  postgresql-client \
  && apt-get clean && rm -rf /var/lib/apt/lists/*

# Docker engine for docker-in-docker (container must run with --privileged;
# dockerd is started at runtime by init-docker.sh)
RUN install -m 0755 -d /etc/apt/keyrings && \
  curl -fsSL https://download.docker.com/linux/debian/gpg -o /etc/apt/keyrings/docker.asc && \
  echo "deb [arch=$(dpkg --print-architecture) signed-by=/etc/apt/keyrings/docker.asc] https://download.docker.com/linux/debian $(. /etc/os-release && echo $VERSION_CODENAME) stable" \
    > /etc/apt/sources.list.d/docker.list && \
  apt-get update && apt-get install -y --no-install-recommends \
  docker-ce \
  docker-ce-cli \
  containerd.io \
  docker-buildx-plugin \
  docker-compose-plugin \
  && apt-get clean && rm -rf /var/lib/apt/lists/* && \
  usermod -aG docker node

# uv/uvx (Python package manager)
COPY --from=ghcr.io/astral-sh/uv:0.8 /uv /uvx /usr/local/bin/

# Ensure default node user has access to /usr/local/share
RUN mkdir -p /usr/local/share/npm-global && \
  chown -R node:node /usr/local/share

ARG USERNAME=node

# Persist bash history.
RUN SNIPPET="export PROMPT_COMMAND='history -a' && export HISTFILE=/commandhistory/.bash_history" \
  && mkdir /commandhistory \
  && touch /commandhistory/.bash_history \
  && chown -R $USERNAME /commandhistory

# Set `DEVCONTAINER` environment variable to help with orientation
ENV DEVCONTAINER=true

# The image ships no en_US.UTF-8 locale; C.UTF-8 avoids setlocale warnings
# and initdb locale errors
ENV LANG=C.UTF-8 LC_ALL=C.UTF-8

# Create workspace and config directories and set permissions
RUN mkdir -p /workspace /home/node/.claude && \
  chown -R node:node /workspace /home/node/.claude

WORKDIR /workspace

ARG GIT_DELTA_VERSION=0.18.2
RUN ARCH=$(dpkg --print-architecture) && \
  wget "https://github.com/dandavison/delta/releases/download/${GIT_DELTA_VERSION}/git-delta_${GIT_DELTA_VERSION}_${ARCH}.deb" && \
  sudo dpkg -i "git-delta_${GIT_DELTA_VERSION}_${ARCH}.deb" && \
  rm "git-delta_${GIT_DELTA_VERSION}_${ARCH}.deb"

# --- Rust toolchain (global install) ---
ENV RUSTUP_HOME=/usr/local/rustup \
    CARGO_HOME=/usr/local/cargo \
    PATH=/usr/local/cargo/bin:$PATH

# 1.97.1 matches near/mpc rust-toolchain.toml; 1.87.0 kept for repos still
# pinned lower. Other pins download on demand via rustup — static.rust-lang.org
# is on the firewall allowlist.
RUN curl --proto '=https' --tlsv1.2 -sSf https://sh.rustup.rs | \
    sh -s -- -y --no-modify-path \
        --default-toolchain 1.97.1 \
        --component rustfmt,clippy,rust-analyzer,rust-src \
        --target wasm32-unknown-unknown && \
    /usr/local/cargo/bin/rustup toolchain install 1.87.0 \
        --component rustfmt,clippy,rust-analyzer,rust-src \
        --target wasm32-unknown-unknown && \
    chown -R node:node /usr/local/rustup /usr/local/cargo

# Bake NEAR/Rust build env vars into the image using detected clang paths.
# LIBCLANG_PATH must point at the dir holding libclang.so (bindgen/clang-sys
# search it while building RocksDB's zstd-sys); locate the .so directly instead
# of deriving it from clang -print-resource-dir, whose parent is .../lib/clang
# (one level too deep — libclang.so lives in .../lib).
RUN CLANG_RESOURCE_DIR=$(clang -print-resource-dir) && \
    LIBCLANG_PATH=$(dirname "$(find /usr/lib /usr/lib64 -name 'libclang.so*' 2>/dev/null | head -n1)") && \
    cat >> /etc/zsh/zshenv <<EOF
# NEAR/Rust build environment
export LIBCLANG_PATH=${LIBCLANG_PATH}
export CC_wasm32_unknown_unknown=/usr/bin/clang
export AR_wasm32_unknown_unknown=/usr/bin/llvm-ar
export CFLAGS_wasm32_unknown_unknown="-I${CLANG_RESOURCE_DIR}/include"
export BINDGEN_EXTRA_CLANG_ARGS="-I${CLANG_RESOURCE_DIR}/include -I/usr/include"
export OPENSSL_NO_VENDOR=1
export CXXFLAGS="-include cstdint -msse4.2 -mpclmul"
EOF

# Set up non-root user
USER node

# Install global packages
ENV NPM_CONFIG_PREFIX=/usr/local/share/npm-global
ENV PATH=$PATH:/usr/local/share/npm-global/bin

# Set the default shell to zsh rather than sh
ENV SHELL=/bin/zsh

# Set the default editor and visual
ENV EDITOR=nano
ENV VISUAL=nano

# Default powerline10k theme
ARG ZSH_IN_DOCKER_VERSION=1.2.0
RUN sh -c "$(wget -O- https://github.com/deluan/zsh-in-docker/releases/download/v${ZSH_IN_DOCKER_VERSION}/zsh-in-docker.sh)" -- \
  -p git \
  -p fzf \
  -a "source /usr/share/doc/fzf/examples/key-bindings.zsh" \
  -a "source /usr/share/doc/fzf/examples/completion.zsh" \
  -a "export PROMPT_COMMAND='history -a' && export HISTFILE=/commandhistory/.bash_history" \
  -x

# Install Claude via the native installer so the CLI lives at
# ~/.local/share/claude/versions/<v>/ with a symlink at ~/.local/bin/claude
# (already on PATH via the zsh-in-docker .zshrc). The native installer
# auto-updates in place at runtime — pair this with a volume mount on
# /home/node/.local in run-sandbox.sh so updates persist across containers.
# CLAUDE_CODE_VERSION is intentionally unused here; the installer always
# fetches the current stable build.
RUN curl -fsSL https://claude.ai/install.sh | bash

ENV PATH="/home/node/.local/bin:${PATH}"

# --- Cargo tools via cargo-binstall (pre-built binaries, falls back to source) ---
RUN curl -L --proto '=https' --tlsv1.2 -sSf \
    https://raw.githubusercontent.com/cargo-bins/cargo-binstall/main/install-from-binstall-release.sh | bash

# Version pins track near/mpc nix/cargo-tools.nix and nix/near-cli-rs.nix
RUN cargo binstall -y \
    cargo-nextest \
    cargo-insta \
    cargo-deny@0.19.8 \
    cargo-shear@1.13.0 \
    cargo-sort@2.1.4 \
    cargo-about@0.9.0 \
    git-cliff@2.13.1 \
    zizmor@1.25.2 \
    lychee@0.24.2 \
    near-cli-rs@0.25.1

# The musl build of cargo-make runs whatever the base image's glibc is; kept after
# the move to trixie, whose glibc the prebuilt gnu binary would now satisfy anyway.
RUN cargo binstall -y --targets "$(uname -m)-unknown-linux-musl" cargo-make@0.37.24

# Version tracks near/mpc nix/cargo-near.nix. Prebuilt binary from the GitHub
# release keeps the image build off cargo-near's own MSRV. Downloaded to a file
# rather than piped into tar, since RUN runs under sh and has no pipefail: a
# truncated transfer would otherwise extract a partial binary and still succeed.
# --version at the end is what actually proves the result runs.
ARG CARGO_NEAR_VERSION=0.22.0
RUN ARCH=$(uname -m) && \
    mkdir -p /tmp/cn && \
    curl -fL --proto '=https' --tlsv1.2 -sS \
      --retry 5 --retry-all-errors --retry-delay 5 \
      -o /tmp/cn/cargo-near.tar.gz \
      "https://github.com/near/cargo-near/releases/download/cargo-near-v${CARGO_NEAR_VERSION}/cargo-near-${ARCH}-unknown-linux-gnu.tar.gz" && \
    tar -xzf /tmp/cn/cargo-near.tar.gz -C /usr/local/cargo/bin --strip-components=1 \
      "cargo-near-${ARCH}-unknown-linux-gnu/cargo-near" && \
    rm -rf /tmp/cn && \
    cargo-near --version

# Pre-fetch the near-sandbox binaries that near-workspaces pulls from S3 the first
# time a sandbox test runs. The runtime firewall blocks S3, but `docker build` has
# open network, so fetch them here.
#
# One directory per version, rather than one binary: near-sandbox 0.3.14 caches a
# downloaded version under its own $OUT_DIR — inside the consuming workspace's
# target/, since near-workspaces does not enable the crate's global_install feature
# — so the image cannot pre-seed that cache. NEAR_SANDBOX_BIN_PATH is the only
# mechanism left, and it is returned in place of the version the tests request
# rather than checked against it (src/runner/mod.rs::check_for_version), so a
# single baked binary would silently run every suite against the wrong nearcore.
# The zshenv resolver below picks the directory matching the mounted repo instead.
#
# Versions track near/mpc DEFAULT_SANDBOX_VERSION (crates/test-utils/src/lib.rs),
# which its scripts/check-sandbox-image-version.sh holds equal to the workspace's
# nearcore tag. URL scheme mirrors near-sandbox-rs src/runner/mod.rs::bin_url.
ARG NEAR_SANDBOX_VERSIONS="2.13.2 2.13.3"
USER root
# curl writes to a file rather than piping into tar: RUN runs under sh, which has
# no pipefail, so a truncated transfer would otherwise go unnoticed. The retries
# cover the mid-stream drops this artifact is prone to. Running --version at the
# end of each iteration fails the build on a glibc too old to load the binary,
# instead of leaving that to surface as every e2e test dying in cluster startup.
RUN case "$(uname -m)" in \
      x86_64) NS_PLATFORM=Linux-x86_64 ;; \
      aarch64) NS_PLATFORM=Linux-aarch64 ;; \
      *) echo "unsupported arch $(uname -m) for near-sandbox" >&2; exit 1 ;; \
    esac && \
    for NS_VERSION in ${NEAR_SANDBOX_VERSIONS}; do \
      mkdir -p "/opt/near-sandbox/${NS_VERSION}" /tmp/ns && \
      curl -fL --proto '=https' --tlsv1.2 -sS \
        --retry 5 --retry-all-errors --retry-delay 5 \
        -o /tmp/ns/near-sandbox.tar.gz \
        "https://s3-us-west-1.amazonaws.com/build.nearprotocol.com/nearcore/${NS_PLATFORM}/${NS_VERSION}/near-sandbox.tar.gz" && \
      tar -xzf /tmp/ns/near-sandbox.tar.gz -C /tmp/ns && \
      find /tmp/ns -type f -name near-sandbox \
        -exec install -m 0755 {} "/opt/near-sandbox/${NS_VERSION}/near-sandbox" \; && \
      rm -rf /tmp/ns && \
      "/opt/near-sandbox/${NS_VERSION}/near-sandbox" --version || exit 1; \
    done

# Resolve NEAR_SANDBOX_BIN_PATH per shell from the mounted repo's own pin. No match
# leaves it unset, which sends the crate to its (firewall-blocked) S3 download and
# fails loudly — the point being that a wrong binary here passes for a right one.
# Quoted heredoc: this must reach zshenv unexpanded, unlike the block above.
RUN cat >> /etc/zsh/zshenv <<'EOF'

# near-sandbox binary matching the mounted repo's DEFAULT_SANDBOX_VERSION
if [ -r /workspace/crates/test-utils/src/lib.rs ]; then
  _ns_v=$(sed -n 's/^pub const DEFAULT_SANDBOX_VERSION[^"]*"\([^"]*\)".*/\1/p' \
            /workspace/crates/test-utils/src/lib.rs | head -1)
  if [ -n "$_ns_v" ] && [ -x "/opt/near-sandbox/$_ns_v/near-sandbox" ]; then
    export NEAR_SANDBOX_BIN_PATH="/opt/near-sandbox/$_ns_v/near-sandbox"
  elif [ -n "$_ns_v" ]; then
    print -u2 "WARN: repo wants near-sandbox $_ns_v, not baked into this image (have: $(ls /opt/near-sandbox | tr '\n' ' '))"
  fi
  unset _ns_v
fi
EOF
USER node

# Python linter
RUN pip3 install --break-system-packages ruff

# --- Nix (single-user) ---
# near/mpc CI runs every job through `nix develop`, so nix is required for CI
# parity (check-all-fast, nextest groups, `nix build .#mpc-contract`, ...).
# Single-user install: /nix is owned by node, no daemon to manage in the
# container. The nix build sandbox needs root, hence sandbox = false; runtime
# downloads (cache.nixos.org, static.crates.io, static.rust-lang.org) are on
# the firewall allowlist. Pair with a volume mount on /nix in run-sandbox.sh
# so store paths built at runtime persist across containers.
USER root
RUN mkdir -m 0755 /nix && chown node:node /nix
USER node
RUN curl -fsSL https://nixos.org/nix/install -o /tmp/install-nix && \
    USER=node sh /tmp/install-nix --no-daemon && \
    rm /tmp/install-nix && \
    mkdir -p /home/node/.config/nix && \
    printf 'experimental-features = nix-command flakes\nsandbox = false\n' \
      > /home/node/.config/nix/nix.conf
USER root
RUN echo '[ -e /home/node/.nix-profile/etc/profile.d/nix.sh ] && . /home/node/.nix-profile/etc/profile.d/nix.sh' >> /etc/zsh/zshenv
USER node

# Pre-build the near/mpc dev shell into the image so the first `nix develop`
# in the sandbox doesn't spend ~30+ min compiling the pinned cargo tools from
# source. Tracks mpc main as of image build time; if the lock drifts later the
# runtime cost is an incremental rebuild, not a failure. Disable with
# --build-arg PRIME_MPC_NIX=false for a faster image build.
ARG PRIME_MPC_NIX=true
RUN if [ "$PRIME_MPC_NIX" = "true" ]; then \
      . /home/node/.nix-profile/etc/profile.d/nix.sh && \
      nix develop github:near/mpc --command true \
        || echo "WARNING: priming the mpc dev shell failed; the first nix develop will build it instead"; \
    fi

# Copy and set up firewall, docker init, and postgres helper scripts
COPY init-firewall.sh init-docker.sh pg-dev /usr/local/bin/
USER root
RUN chmod +x /usr/local/bin/init-firewall.sh /usr/local/bin/init-docker.sh /usr/local/bin/pg-dev && \
  { echo "node ALL=(root) NOPASSWD: /usr/local/bin/init-firewall.sh"; \
    echo "node ALL=(root) NOPASSWD: /usr/local/bin/init-docker.sh"; } > /etc/sudoers.d/node-firewall && \
  chmod 0440 /etc/sudoers.d/node-firewall && \
  git config --system credential.helper '!gh auth git-credential' && \
  # Mounted repos keep their SSH remotes (the host pushes over SSH); the
  # container has no SSH keys, so rewrite to HTTPS + GH_TOKEN instead of
  # editing the shared .git/config
  git config --system url."https://github.com/".insteadOf "git@github.com:" && \
  git config --system --add url."https://github.com/".insteadOf "ssh://git@github.com/" && \
  git config --system user.name "kdeforth-bot" && \
  git config --system user.email "304075123+kdeforth-bot@users.noreply.github.com"
USER node
