# SUMI Guard check container (skeleton 2026-12-18).
# Linux PowerShell 7 only. It does NOT replace the Windows PowerShell 5.1
# check that plan v2 asks for before an MR is merged; it is the quick,
# repeatable place to run the synthetic tests while the outline grows.
#
#   docker build -t sumi-guard-check -f docker/Dockerfile .
#   docker run --rm sumi-guard-check            # stop pipeline + syntax + analyzer
#   docker run --rm sumi-guard-check -All       # also the whole synthetic CI suite
FROM mcr.microsoft.com/powershell:lts-ubuntu-22.04
RUN pwsh -NoLogo -NoProfile -Command "Set-PSRepository PSGallery -InstallationPolicy Trusted; Install-Module PSScriptAnalyzer -Scope AllUsers -Force"
WORKDIR /repo
COPY . /repo
ENTRYPOINT ["pwsh", "-NoLogo", "-NoProfile", "-File", "/repo/docker/Invoke-SumiGuardDockerCheck.ps1"]
