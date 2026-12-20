FROM mcr.microsoft.com/powershell:lts-7.4-ubuntu-22.04
ENV POWERSHELL_TELEMETRY_OPTOUT=1 DOTNET_CLI_TELEMETRY_OPTOUT=1
RUN apt-get update && apt-get install -y --no-install-recommends python3 git ca-certificates curl unzip && rm -rf /var/lib/apt/lists/*
RUN curl -fsSL https://www.powershellgallery.com/api/v2/package/PSScriptAnalyzer/1.25.0 -o /tmp/analyzer.zip && \
    echo "14e634c828eb98efb9f40b2918ba90f139ed5eccdf663a2a747736d996995d60  /tmp/analyzer.zip" | sha256sum -c - && \
    mkdir -p /usr/local/share/powershell/Modules/PSScriptAnalyzer && \
    unzip -q /tmp/analyzer.zip -d /usr/local/share/powershell/Modules/PSScriptAnalyzer && rm /tmp/analyzer.zip
# Use the actual, immutable previous release for the offline upgrade test.
RUN mkdir -p /release-fixtures && \
    curl -fsSL https://gitlab.com/shingokumon-group/sumi-guard/-/releases/v0.7.0-preview/downloads/sumi-guard-v0.7.0-preview.zip -o /release-fixtures/sumi-guard-v0.7.0-preview.zip && \
    echo "68a44be5735813d295aa337cc6e74e413ffdd87fe32e56fdcfdf472814de8e61  /release-fixtures/sumi-guard-v0.7.0-preview.zip" | sha256sum -c -
WORKDIR /repo
COPY . .
ENTRYPOINT ["python3", "/repo/docker/release-check/check.py"]
