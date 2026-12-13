# Pinned multi-arch manifest list (amd64/arm64). Update this digest deliberately
# when taking a new Node base image; the tag alone is not reproducible.
ARG NODE_IMAGE=node:24-bookworm-slim@sha256:873f586f3794f52281bd039bf02c048a0be08fde619338f9941bad1eb6b34530

FROM ${NODE_IMAGE} AS auth-relay-build

WORKDIR /build

RUN corepack enable \
    && corepack install --global pnpm@11.7.0

COPY docker/auth-relay/package.json docker/auth-relay/pnpm-lock.yaml ./

RUN pnpm install --frozen-lockfile

COPY docker/auth-relay/launch-token.mjs docker/auth-relay/lib.mjs docker/auth-relay/server.mjs docker/auth-relay/session.mjs ./
COPY docker/auth-relay/test ./test

RUN pnpm test \
    && pnpm prune --prod

FROM ${NODE_IMAGE}

ENV DSH_HOME=/home/node/.dsh \
    DSH_PERMISSION_MODE=danger-full-access \
    DSH_TELEMETRY_DISABLED=1 \
    NODE_USE_ENV_PROXY=1 \
    PATH=/opt/dsh/node_modules/.bin:$PATH

RUN apt-get update \
    && apt-get install -y --no-install-recommends \
        bash \
        ca-certificates \
        curl \
        fd-find \
        file \
        g++ \
        git \
        jq \
        less \
        libgssapi-krb5-2 \
        libicu72 \
        lsof \
        make \
        netcat-openbsd \
        openssh-client \
        procps \
        python3 \
        ripgrep \
        shellcheck \
        tzdata \
        unzip \
        zip \
    && rm -rf /var/lib/apt/lists/* \
    && ln -s /usr/bin/fdfind /usr/local/bin/fd \
    && corepack enable \
    && corepack install --global pnpm@11.7.0

# DSH is resolved at build time. `latest` is re-resolved only when this layer
# is rebuilt without cache; use an exact version in .env for a stable image.
ARG DSH_CONTAINER_DSH_VERSION=latest

RUN mkdir -p /opt/dsh \
    && cd /opt/dsh \
    && pnpm init --bare --no-init-package-manager \
    && pnpm config set node-linker hoisted --location=project \
    && printf 'overrides:\n  "@opentelemetry/api": "1.9.1"\n  "@modelcontextprotocol/client": "2.3.0"\n  "fflate": "0.8.3"\n  "undici": "8.12.2"\n  "zod": "4.6.6"\n' >> pnpm-workspace.yaml \
    && dsh_resolved_version="$(pnpm view "@deepseek-ai/dsh@${DSH_CONTAINER_DSH_VERSION}" version --json \
        | jq -er 'if type == "string" then . else error("expected one resolved DSH version") end')" \
    && pnpm add --save-exact \
        --allow-build=@deepseek-ai/dsh-subprocess-local \
        --allow-build=koffi \
        --allow-build=node-pty \
        --allow-build=@google/genai \
        --allow-build=protobufjs \
        "react@18.3.1" \
        "react-dom@18.3.1" \
        "@deepseek-ai/dsh@${dsh_resolved_version}" \
    && pnpm peers check \
    && pnpm store prune \
    && mkdir -p /home/node/.dsh /workspace \
    && chown -R node:node /home/node /workspace

COPY --chown=root:root docker/dsh-container-plugin /tmp/dsh-container-plugin

COPY --from=auth-relay-build --chown=root:root /build/node_modules /opt/dsh-container/auth-relay/node_modules
COPY --chown=root:root \
    docker/auth-relay/package.json \
    docker/auth-relay/index.mjs \
    docker/auth-relay/launch-token.mjs \
    docker/auth-relay/lib.mjs \
    docker/auth-relay/server.mjs \
    docker/auth-relay/session.mjs \
    docker/auth-relay/validate-key.mjs \
    docker/auth-relay/validate-public-url.mjs \
    /opt/dsh-container/auth-relay/

COPY --chown=root:root \
    docker/auth-bootstrap.js \
    docker/patch-dsh.mjs \
    /tmp/

RUN node /tmp/patch-dsh.mjs /opt/dsh/node_modules \
    && rm -rf \
        /tmp/dsh-container-plugin \
        /tmp/auth-bootstrap.js \
        /tmp/patch-dsh.mjs

COPY --chown=root:root \
    docker/entrypoint.sh \
    docker/healthcheck.mjs \
    /usr/local/lib/dsh-container/

RUN ln -s /usr/local/lib/dsh-container/entrypoint.sh /usr/local/bin/dsh-container-entrypoint \
    && chmod 0755 /usr/local/lib/dsh-container/entrypoint.sh

# Official .NET SDK tarball, verified against the SHA512 from
# https://dotnetcli.blob.core.windows.net/dotnet/release-metadata/10.0/releases.json
# (release 10.0.13, SDK 10.0.402). If you bump DOTNET_SDK_VERSION, update both
# SHA512 values from that file. The SDK still lands in /usr/share/dotnet and keeps
# the /usr/local/bin/dotnet symlink, so existing paths and skills do not change.
ARG DOTNET_SDK_VERSION=10.0.402
ARG TARGETARCH

RUN case "${TARGETARCH}" in \
        amd64) dotnet_rid="linux-x64"; dotnet_sha512="1904a98dda2db34ba78ba3c4fb1b224455329af91c341d83547843c1839e112b04ae699ee92fa2449a8f62249196a938723078c0c60b9f65c88539d5687729c2" ;; \
        arm64) dotnet_rid="linux-arm64"; dotnet_sha512="db85ae85527251fbb1290720ac3bf324bb1d9eea74516ef291ed4bb1f8ff6ec63a17593367f49b456115e8b24ead6d0c2ece2801e501f36a6cd4444ed01a498f" ;; \
        *) printf 'dsh-container: unsupported TARGETARCH %s\n' "${TARGETARCH}" >&2; exit 1 ;; \
    esac \
    && curl -fsSL "https://builds.dotnet.microsoft.com/dotnet/Sdk/${DOTNET_SDK_VERSION}/dotnet-sdk-${DOTNET_SDK_VERSION}-${dotnet_rid}.tar.gz" \
        -o /tmp/dotnet-sdk.tar.gz \
    && printf '%s  %s\n' "$dotnet_sha512" /tmp/dotnet-sdk.tar.gz | sha512sum -c - \
    && mkdir -p /usr/share/dotnet \
    && tar -xzf /tmp/dotnet-sdk.tar.gz -C /usr/share/dotnet \
    && rm -f /tmp/dotnet-sdk.tar.gz \
    && ln -sfn /usr/share/dotnet/dotnet /usr/local/bin/dotnet \
    && DOTNET_CLI_TELEMETRY_OPTOUT=1 DOTNET_NOLOGO=1 dotnet --version

ENV DOTNET_ROOT=/usr/share/dotnet \
    PATH=/usr/share/dotnet:$PATH \
    DOTNET_CLI_TELEMETRY_OPTOUT=1 \
    DOTNET_NOLOGO=1 \
    DOTNET_SKIP_FIRST_TIME_EXPERIENCE=1 \
    TESTINGPLATFORM_TELEMETRY_OPTOUT=1

USER node
WORKDIR /home/node

EXPOSE 3080

HEALTHCHECK --interval=10s --timeout=5s --start-period=30s --retries=12 \
    CMD ["node", "/usr/local/lib/dsh-container/healthcheck.mjs"]

ENTRYPOINT ["/usr/local/bin/dsh-container-entrypoint"]
