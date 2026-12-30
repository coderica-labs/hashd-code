# Example Dockerfile for running hashd-server in Kubernetes.
# Your team owns and maintains this file and the image it builds -- it is an
# example, not a hashd release artifact. See docs/KUBERNETES.md.

FROM debian:trixie-slim

# Pin a published hashd release tag (v0.11.7 or newer, which adds
# --without-start) so image rebuilds upgrade one release at a time and fetch
# that release's installer.
ARG HASHD_VERSION=v0.11.7

# Omit --without-browser (pass --build-arg HASHD_BROWSER_FLAG="") only when your
# image installs Chromium's shared libraries and your build and pod environments
# allow unprivileged user namespaces for Chromium's sandbox.
ARG HASHD_BROWSER_FLAG=--without-browser

# Optional: pin the AI coding agent CLI version installed below.
ARG CLAUDE_CODE_VERSION=

ENV DEBIAN_FRONTEND=noninteractive

# Debian trixie provides git 2.47+ (hashd requires git 2.46+) and Node.js 20+
# (prerequisite for npm-packaged AI agent CLIs, not for hashd itself).
# Add project build/test toolchains here if the built-in runner runs them.
RUN apt-get update && apt-get install -y --no-install-recommends \
      bash \
      ca-certificates \
      curl \
      git \
      nodejs \
      npm \
      openssh-client \
      procps \
      tini \
      unzip \
      xz-utils \
    && rm -rf /var/lib/apt/lists/*

RUN groupadd --gid 1000 hashd \
    && useradd --uid 1000 --gid 1000 --create-home --shell /bin/bash hashd \
    && install -d -o 1000 -g 1000 -m 0700 /var/lib/hashd /run/hashd

USER 1000:1000
ENV HOME=/home/hashd \
    XDG_RUNTIME_DIR=/run/hashd \
    NPM_CONFIG_PREFIX=/home/hashd/.local \
    PATH=/home/hashd/.local/bin:/home/hashd/.hashd/tools/bin:/usr/local/bin:/usr/bin:/bin

# Install the AI coding agent CLI used by the built-in runner. Remove or swap
# this if you use another agent or run all work on remote runners.
RUN npm install -g "@anthropic-ai/claude-code${CLAUDE_CODE_VERSION:+@${CLAUDE_CODE_VERSION}}" \
    && npm cache clean --force

# Install hashd from the published installer without starting the server or
# registering a user service. Because the server never starts during the build,
# no secret.key, tls/ca.key or tls/server.key is created in any image layer.
# --without-browser is enabled by default via HASHD_BROWSER_FLAG above; clear it
# if browser validation is wanted and its runtime prerequisites are met.
# External tools stay in the image under /home/hashd/.hashd/tools/bin.
# The build-time ops root (/home/hashd/.hashd) is never used at runtime because
# HASHD_OPS_ROOT below points at the mounted volume.
RUN installer="$(mktemp)" \
    && curl -fsSL "https://raw.githubusercontent.com/coderica-labs/hashd-code/${HASHD_VERSION:?HASHD_VERSION must be set to a published release tag}/install.sh" -o "$installer" \
    && bash "$installer" \
      --version "$HASHD_VERSION" \
      --without-start \
      --without-service \
      ${HASHD_BROWSER_FLAG} \
      --yes \
    && rm -f "$installer"

# Mount the persistent volume at /var/lib/hashd and set HASHD_OPS_ROOT to a
# subdirectory so the built-in runner's sibling storage (/var/lib/hashd/ops-runner)
# persists on the same volume.
ENV HASHD_OPS_ROOT=/var/lib/hashd/ops \
    HASHD_TOOLS_DIR=/home/hashd/.hashd/tools/bin

WORKDIR /var/lib/hashd
VOLUME ["/var/lib/hashd"]
EXPOSE 1337

ENTRYPOINT ["/usr/bin/tini", "--"]
# Stream daemon logs from $XDG_RUNTIME_DIR/hashd to container stdout so
# `kubectl logs` shows hashd-server, hashd-web, and temporald output and pod
# replacement does not lose them.
CMD ["sh", "-eu", "-c", "mkdir -p \"$HASHD_OPS_ROOT\" \"$XDG_RUNTIME_DIR/hashd\"; hashd internal migrate-dbs; set -- \"$XDG_RUNTIME_DIR/hashd/hashd-server.log\" \"$XDG_RUNTIME_DIR/hashd/hashd-web.log\" \"$XDG_RUNTIME_DIR/hashd/temporald.log\"; touch \"$@\"; tail -n +1 -F \"$@\" & exec hashd start --foreground"]
