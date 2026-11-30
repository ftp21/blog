# Ambiente di sviluppo Hugo (extended) per hugo-blog-awesome
FROM mcr.microsoft.com/devcontainers/base:debian

# Il tema richiede Hugo extended >= 0.160.0
ARG HUGO_VERSION=0.160.0
ARG TARGETARCH

RUN set -eux; \
    case "${TARGETARCH:-amd64}" in \
      amd64) HUGO_ARCH=amd64 ;; \
      arm64) HUGO_ARCH=arm64 ;; \
      *) echo "Architettura non supportata: ${TARGETARCH}" >&2; exit 1 ;; \
    esac; \
    curl -fsSL "https://github.com/gohugoio/hugo/releases/download/v${HUGO_VERSION}/hugo_extended_${HUGO_VERSION}_linux-${HUGO_ARCH}.tar.gz" \
      | tar -xz -C /usr/local/bin hugo; \
    hugo version

EXPOSE 1313

# Cartella di config di Claude Code: deve esistere (con owner vscode) prima che
# ci venga montato sopra il volume, così il volume eredita i permessi giusti.
RUN mkdir -p /home/vscode/.claude /home/vscode/.config/gh \
    && chown -R vscode:vscode /home/vscode/.claude /home/vscode/.config
