# Pinned multi-arch manifest list (amd64/arm64). Update this digest deliberately
# when taking a new Node base image; the tag alone is not reproducible.
ARG NODE_IMAGE=node:26-trixie-slim@sha256:d1bc497dd8ceb2b022365a924f667bca16d1cfe64079911ede70f426a8346818

FROM ${NODE_IMAGE} AS auth-relay-build

WORKDIR /build

# Node 26 больше не включает corepack, поэтому pnpm ставится через npm.
RUN npm install --global --no-fund --no-audit pnpm@11.29.1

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
        libicu76 \
        libssl3t64 \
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
    && npm install --global --no-fund --no-audit pnpm@11.29.1

# DSH is resolved at build time. `latest` is re-resolved only when this layer
# is rebuilt without cache; use an exact version in .env for a stable image.
ARG DSH_CONTAINER_DSH_VERSION=latest

# Пины overrides закрывают известные уязвимости транзитивных зависимостей и при
# этом укладываются в диапазоны, которые объявляет сам DSH:
#   @opentelemetry/api 1.9.1 — пакеты @opentelemetry/* требуют версию <1.10.0;
#   @modelcontextprotocol/client 2.3.0 — минимальная версия без GHSA-6prh-2h8m-c8cw,
#     сам DSH объявляет уязвимую 2.2.0;
#   @modelcontextprotocol/server 2.3.0 — минимальная версия без GHSA-jm63-cq47-j5jp,
#     GHSA-46jr-4wx8-v453 и GHSA-rvq5-wwqv-78pq, DSH объявляет 2.2.0 в dsh-cua-mcp;
#   fflate 0.8.3 — минимальная версия без GHSA-px8p-9vwx-vf98; без пина в дереве
#     остаются две копии: 0.8.2 у libreoffice-kit и 0.8.4 у session-log-export;
#   zod 4.6.6 — минимальная версия без GHSA-mrhx-c7xc-m3w5; без пина MCP-пакеты
#     тянут 4.6.7 и в дереве оказываются две копии zod.
# Побочный эффект: client и server 2.3.0 требуют @modelcontextprotocol/core ровно
# 2.3.0, а DSH — ровно 2.2.0, поэтому в дереве лежат две копии core. Пин на core
# убрал бы дублирование, но отклонил бы mcp-пакеты DSH от объявленной ими версии.
# undici намеренно не пинится: DSH 0.3.0-rc.* уже требует ровно 8.12.4, а жёсткий
# пин при следующем обновлении DSH занизил бы версию.
# При обновлении DSH эти пины нужно пересматривать: любой из них может устареть
# или начать занижать версию, которую уже требует сам DSH.
# React и react-dom нужны на верхнем уровне, потому что браузерная половина
# плагина dsh-container подключает их через require("react"). Версия обязана
# совпадать с той, на которой собран клиент DSH 0.3.0-rc.*, — 19.3.1.
RUN mkdir -p /opt/dsh \
    && cd /opt/dsh \
    && pnpm init --bare --no-init-package-manager \
    && pnpm config set node-linker hoisted --location=project \
    && printf 'overrides:\n  "@opentelemetry/api": "1.9.1"\n  "@modelcontextprotocol/client": "2.3.0"\n  "@modelcontextprotocol/server": "2.3.0"\n  "fflate": "0.8.3"\n  "zod": "4.6.6"\n' >> pnpm-workspace.yaml \
    && dsh_resolved_version="$(pnpm view "@deepseek-ai/dsh@${DSH_CONTAINER_DSH_VERSION}" version --json \
        | jq -er 'if type == "string" then . else error("expected one resolved DSH version") end')" \
    && pnpm add --save-exact \
        --allow-build=@deepseek-ai/dsh-subprocess-local \
        --allow-build=koffi \
        --allow-build=node-pty \
        --allow-build=@google/genai \
        --allow-build=protobufjs \
        "react@19.3.1" \
        "react-dom@19.3.1" \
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

# Официальный tarball .NET SDK; SHA512 берётся из
# https://dotnetcli.blob.core.windows.net/dotnet/release-metadata/10.0/releases.json
# (релиз 10.0.16, SDK 10.0.405). При смене DOTNET_SDK_VERSION обновите оба
# значения SHA512 из этого файла. SDK по-прежнему распаковывается в
# /usr/share/dotnet, а симлинк /usr/local/bin/dotnet сохраняется, поэтому
# существующие пути и skills не меняются.
ARG DOTNET_SDK_VERSION=10.0.405
ARG TARGETARCH

RUN case "${TARGETARCH}" in \
        amd64) dotnet_rid="linux-x64"; dotnet_sha512="04194d97c08e371b9a91fa0617ad23dc6b228d3f7c776201c01af1433d569f95f3f30c88c6617c3bbc70f54eb8b4c4333a8b02bdb3ec80fb684dce54e2a37da5" ;; \
        arm64) dotnet_rid="linux-arm64"; dotnet_sha512="edd11c67120c01ca567547f5eaf018fbff6dad7f3bf09b2528b81f4e52c99aec931be3a486552578b988937ef3fabf7a097e9d9fdc91473c79503ae3cee8d7bb" ;; \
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
