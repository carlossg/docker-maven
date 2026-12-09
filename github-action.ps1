param(
    [Parameter(Mandatory)]
    [string] $Directory
)

$ErrorActionPreference = 'Stop'
Install-Module -Name Pester -Force -RequiredVersion 5.6.0

$publishImages = $env:DOCKER_PUSH -ceq 'true' -and
    $env:GITHUB_EVENT_NAME -ceq 'push' -and
    $env:GITHUB_REF -ceq 'refs/heads/main'
Write-Host "Running on ref $env:GITHUB_REF (event: $env:GITHUB_EVENT_NAME)"
Write-Host "Image: $Directory"

$dockerfile = Get-Content -LiteralPath (Join-Path $PSScriptRoot "$Directory/Dockerfile") -Raw
$mavenVersion = [regex]::Match($dockerfile, '(?m)^ARG MAVEN_VERSION=(\S+)').Groups[1].Value
$windowsDockerTag = [regex]::Match($dockerfile, '(?m)^FROM \S+:(\S+)').Groups[1].Value
if (!$mavenVersion -or !$windowsDockerTag) {
    throw "Cannot determine Maven version or Windows base tag for $Directory"
}

$versions = @($mavenVersion)
# Prereleases publish only their full version, matching common.sh.
if ($mavenVersion -match '^(\d+)\.(\d+)\.\d+$') {
    $versions += "$($Matches[1]).$($Matches[2])"
    $versions += $Matches[1]
}
$variant = $Directory -replace '-maven-4$', ''

$previousTag = $env:TAG
Push-Location $PSScriptRoot
try {
    Write-Host "Running tests: $Directory"
    $env:TAG = $Directory
    $result = Invoke-Pester -Path tests -CI -PassThru
    if ($result.FailedCount -gt 0) {
        throw "Tests failed for $Directory"
    }

    Push-Location $Directory
    try {
        foreach ($version in $versions) {
            $tag = "csanchez/maven:${version}-${variant}-${windowsDockerTag}"
            Write-Host "Building: $tag"
            docker build --tag $tag .
            if ($LASTEXITCODE -ne 0) {
                throw "Docker build failed for $tag with exit code $LASTEXITCODE"
            }

            if ($publishImages) {
                Write-Host "Pushing $tag"
                docker push $tag
                if ($LASTEXITCODE -ne 0) {
                    throw "Docker push failed for $tag with exit code $LASTEXITCODE"
                }
            }
        }
    } finally {
        Pop-Location
    }
} finally {
    $env:TAG = $previousTag
    Pop-Location
}
