FROM mcr.microsoft.com/devcontainers/go:2.3.7-1.27-bookworm@sha256:57d71ff964ee9ece1e8158b7379a5a0922f9a709a5aa2109115f7546be430bd7

USER root

ARG KUBELOGIN_VERSION=0.2.22

ENV AZURE_BICEP_USE_BINARY_FROM_PATH=true \
    PIP_DISABLE_PIP_VERSION_CHECK=1 \
    AZETHEL_PYTHON=/opt/azethel-venv/bin/python

RUN set -eu; \
    apt-get update; \
    apt-get install -y --no-install-recommends unzip; \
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
    rm -rf /tmp/azethel-kubelogin; \
    install -d -o vscode -g vscode /opt/azethel-venv

USER vscode
