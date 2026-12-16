FROM mcr.microsoft.com/devcontainers/base:2.2.7-bookworm@sha256:06701e75787b0b948709e803f95b42cabf37607b1c308c57471d6f0252149d87

USER root

ARG KUBELOGIN_VERSION=0.2.22
ARG GUM_VERSION=2.0.2

ENV AZURE_BICEP_USE_BINARY_FROM_PATH=true

RUN set -eu; \
    apt-get update; \
    apt-get install -y --no-install-recommends unzip jq shellcheck bats curl coreutils util-linux gettext-base python3; \
    rm -rf /var/lib/apt/lists; \
    architecture="$(dpkg --print-architecture)"; \
    case "$architecture" in \
        amd64) kubelogin_sha=716cbcb1880bca8f0e976b8917d06fcfe04de2c1e737eaaabbb26e2782330119 ;; \
        arm64) kubelogin_sha=306a31d80af443d06fb71e04d2feaf65a6c9cf2e7e806e87b895b77fe2093ea6 ;; \
        *) echo "Unsupported architecture: $architecture" >&2; exit 1 ;; \
    esac; \
    mkdir /tmp/azethel-kubelogin; \
    cd /tmp/azethel-kubelogin; \
    curl -fsSL "https://github.com/Azure/kubelogin/releases/download/v${KUBELOGIN_VERSION}/kubelogin-linux-${architecture}.zip" -o kubelogin.zip; \
    printf '%s\n' "$kubelogin_sha  kubelogin.zip" | sha256sum --check; \
    unzip -q kubelogin.zip; \
    install -m 0755 "bin/linux_${architecture}/kubelogin" /usr/local/bin/kubelogin; \
    cd /; \
    rm -rf /tmp/azethel-kubelogin

RUN set -eu; \
    case "$(dpkg --print-architecture)" in \
        amd64) architecture=x86_64; gum_sha=d842e06d93dbed90af48cb8dd10698db6f22e331fc40346bb37bbc753109edc2 ;; \
        arm64) architecture=arm64; gum_sha=8ebf8b54ec1e8c81f2bb58b59ff9b70998186a4d11375f0cf357b80e0ccfa1d5 ;; \
        *) echo "Unsupported Gum architecture" >&2; exit 1 ;; \
    esac; \
    mkdir /tmp/azethel-gum; \
    cd /tmp/azethel-gum; \
    curl -fsSL "https://github.com/charmbracelet/gum/releases/download/v${GUM_VERSION}/gum_${GUM_VERSION}_Linux_${architecture}.tar.gz" -o gum.tar.gz; \
    printf '%s\n' "$gum_sha  gum.tar.gz" | sha256sum --check; \
    tar -xzf gum.tar.gz; \
    install -m 0755 "gum_${GUM_VERSION}_Linux_${architecture}/gum" /usr/local/bin/gum; \
    cd /; \
    rm -rf /tmp/azethel-gum

RUN install -d -m 0700 -o vscode -g vscode /home/vscode/.azure /home/vscode/.azd

USER vscode
