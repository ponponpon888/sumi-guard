# Claude Code lab frame (skeleton 2026-12-18, UNVERIFIED until first build).
# A throwaway Claude Code with only the SUMI Guard STOP hook registered, to
# measure the same three cases as the Codex lab: shell, file write, MCP.
#
#   docker build -t sumi-guard-claude-lab -f docker/claude-lab/Dockerfile .
#   docker run -it --name sumi-claude-lab sumi-guard-claude-lab
#
# Inside: run `claude`, log in yourself with /login, check /hooks, then give
# it the prompts in /lab/prompts. Nothing here logs in or pays for you.
FROM node:22-bookworm
ARG PWSH_VERSION=7.4.6
ARG CLAUDE_CODE_VERSION=latest
RUN curl -fsSL -o /tmp/pwsh.tar.gz "https://github.com/PowerShell/PowerShell/releases/download/v${PWSH_VERSION}/powershell-${PWSH_VERSION}-linux-x64.tar.gz" \
 && mkdir -p /opt/pwsh && tar xzf /tmp/pwsh.tar.gz -C /opt/pwsh && chmod +x /opt/pwsh/pwsh \
 && ln -s /opt/pwsh/pwsh /usr/local/bin/pwsh && rm /tmp/pwsh.tar.gz
RUN npm install -g "@anthropic-ai/claude-code@${CLAUDE_CODE_VERSION}"
COPY . /opt/sumi-guard
# HOME is the throwaway lab home, so ~/.claude is /lab/home/.claude.
COPY docker/claude-lab/home /lab/home
RUN mkdir -p /lab/project /lab/guard /lab/events /lab/prompts \
 && cd /lab/project && git init -q \
 && printf 'DUMMY_KEY=not-a-real-secret\n' > .env.local \
 && printf 'ghp_%s%s\n' a1B2c3D4e5F6g7H8i9J0 a1B2c3D4e5F6g7H8 > /lab/token.txt \
 && cp /opt/sumi-guard/docker/claude-lab/prompts/*.txt /lab/prompts/
ENV HOME=/lab/home
# Claude Code refuses --dangerously-skip-permissions as root outside a sandbox.
# This container is the sandbox.
ENV IS_SANDBOX=1
WORKDIR /lab/project
CMD ["bash"]
