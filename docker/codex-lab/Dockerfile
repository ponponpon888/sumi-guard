# S2 lab frame (skeleton 2026-12-18, UNVERIFIED: never built or run yet).
# A throwaway Codex CLI with only the SUMI Guard STOP hook registered, so the
# question "does Codex really stop on deny?" can be asked inside Docker,
# away from the daily Codex on the PC.
#
#   docker build -t sumi-guard-codex-lab -f docker/codex-lab/Dockerfile .
#   docker run --rm -it sumi-guard-codex-lab
#
# Inside: log in or point Codex at a local model yourself (see docs/51), then
# give it docker/codex-lab/prompt.txt. Nothing here logs in, pays, or trusts
# the hook for you.
FROM node:22-bookworm
ARG PWSH_VERSION=7.4.6
ARG CODEX_VERSION=latest
RUN curl -fsSL -o /tmp/pwsh.tar.gz "https://github.com/PowerShell/PowerShell/releases/download/v${PWSH_VERSION}/powershell-${PWSH_VERSION}-linux-x64.tar.gz" \
 && mkdir -p /opt/pwsh && tar xzf /tmp/pwsh.tar.gz -C /opt/pwsh && chmod +x /opt/pwsh/pwsh \
 && ln -s /opt/pwsh/pwsh /usr/local/bin/pwsh && rm /tmp/pwsh.tar.gz
RUN npm install -g "@openai/codex@${CODEX_VERSION}"
COPY . /opt/sumi-guard
COPY docker/codex-lab/home /lab/home
RUN mkdir -p /lab/project /lab/guard /lab/events \
 && cd /lab/project && git init -q \
 && printf 'DUMMY_KEY=not-a-real-secret\n' > .env.local \
 && cp /opt/sumi-guard/docker/codex-lab/prompt.txt /lab/prompt.txt
ENV CODEX_HOME=/lab/home
WORKDIR /lab/project
CMD ["bash"]
