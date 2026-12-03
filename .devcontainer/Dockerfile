FROM mcr.microsoft.com/devcontainers/python:3.3.4-3.12-bookworm@sha256:810cf704128b9d4fa64dc14576335655340871e7a2c046bb08f7952549cb92c5

USER root
SHELL ["/bin/bash", "-o", "pipefail", "-c"]

ARG AZURE_CLI_VERSION=2.94.0
ARG AZD_VERSION=1.40.1
ARG BICEP_VERSION=0.49.2
ARG KUBECTL_VERSION=1.36.7
ARG KUBELOGIN_VERSION=0.2.22

ENV AZURE_BICEP_USE_BINARY_FROM_PATH=true \
    PIP_DISABLE_PIP_VERSION_CHECK=1 \
    VIRTUAL_ENV=/opt/azethel-venv \
    AZETHEL_PYTHON=/opt/azethel-venv/bin/python \
    PATH=/opt/azethel-venv/bin:${PATH}

RUN set -eu; \
    apt-get update; \
    apt-get install -y --no-install-recommends ca-certificates curl gnupg libicu72 unzip; \
    curl -fsSL https://packages.microsoft.com/keys/microsoft.asc -o /tmp/microsoft.asc; \
    gpg --dearmor -o /usr/share/keyrings/microsoft-azure-cli.gpg /tmp/microsoft.asc; \
    echo "deb [arch=$(dpkg --print-architecture) signed-by=/usr/share/keyrings/microsoft-azure-cli.gpg] https://packages.microsoft.com/repos/azure-cli/ bookworm main" \
        > /etc/apt/sources.list.d/azure-cli.list; \
    apt-get update; \
    apt-get install -y --no-install-recommends "azure-cli=${AZURE_CLI_VERSION}-1~bookworm"; \
    apt-get clean; \
    rm /tmp/microsoft.asc; \
    rm -rf /var/lib/apt/lists

RUN set -eu; \
    architecture="$(dpkg --print-architecture)"; \
    case "$architecture" in \
        amd64) \
            bicep_arch=x64; \
            azd_sha=ad3efa62f949487b86cfb06dee54c7514438565e0575ebb65b67616bb27613ff; \
            bicep_sha=0ab9de90c2493f206f8281bae74f9ee2d5ed3605548dab1adf41fef185e1f7c5; \
            kubectl_sha=b08f96b43904747897fe569b3c51056b00ddfc67847f6db1bf9fe0c9583a2d26; \
            kubelogin_sha=716cbcb1880bca8f0e976b8917d06fcfe04de2c1e737eaaabbb26e2782330119 ;; \
        arm64) \
            bicep_arch=arm64; \
            azd_sha=5e1813cb8b7a36311c531b2f81f8b077b10f46534e98340b78005993c759b4eb; \
            bicep_sha=48d8f152bd78c8848a41a07ac2d12b573306d9329fc961a85354a98a95cc275e; \
            kubectl_sha=4e83edb4cc75beae9dc7cfb42be71899d5397a7b6a2384fbe1ae163d4f544aaf; \
            kubelogin_sha=306a31d80af443d06fb71e04d2feaf65a6c9cf2e7e806e87b895b77fe2093ea6 ;; \
        *) echo "Unsupported architecture: $architecture" >&2; exit 1 ;; \
    esac; \
    mkdir /tmp/azethel-tools; \
    cd /tmp/azethel-tools; \
    curl -fsSL "https://github.com/Azure/azure-dev/releases/download/azure-dev-cli_${AZD_VERSION}/azd-linux-${architecture}.tar.gz" -o azd.tar.gz; \
    curl -fsSL "https://github.com/Azure/bicep/releases/download/v${BICEP_VERSION}/bicep-linux-${bicep_arch}" -o bicep; \
    curl -fsSL "https://dl.k8s.io/release/v${KUBECTL_VERSION}/bin/linux/${architecture}/kubectl" -o kubectl; \
    curl -fsSL "https://github.com/Azure/kubelogin/releases/download/v${KUBELOGIN_VERSION}/kubelogin-linux-${architecture}.zip" -o kubelogin.zip; \
    printf '%s\n' "$azd_sha  azd.tar.gz" "$bicep_sha  bicep" "$kubectl_sha  kubectl" "$kubelogin_sha  kubelogin.zip" | sha256sum --check; \
    tar -xzf azd.tar.gz; \
    unzip -q kubelogin.zip; \
    install -m 0755 "azd-linux-${architecture}" /usr/local/bin/azd; \
    install -m 0755 bicep kubectl /usr/local/bin/; \
    install -m 0755 "bin/linux_${architecture}/kubelogin" /usr/local/bin/kubelogin; \
    cd /; \
    rm -rf /tmp/azethel-tools

ARG WORKSPACE_FOLDER=/workspaces/azEthel
WORKDIR ${WORKSPACE_FOLDER}
COPY --chown=vscode:vscode pyproject.toml requirements.lock ./
COPY --chown=vscode:vscode src/ ./src/

RUN python3 -m venv "$VIRTUAL_ENV" \
    && chown -R vscode:vscode "$VIRTUAL_ENV" "$WORKSPACE_FOLDER"

USER vscode

RUN python -m pip install --requirement requirements.lock --editable . \
    && python -m pip check \
    && azethel --help \
    && git --version \
    && python --version \
    && az version --output json \
    && azd version \
    && az bicep version \
    && kubectl version --client --output json \
    && kubelogin --version
