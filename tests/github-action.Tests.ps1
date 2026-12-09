BeforeAll {
    $script:publisher = Join-Path $PSScriptRoot '../github-action.ps1'
    $workflow = Get-Content (Join-Path $PSScriptRoot '../.github/workflows/_template_windows.yml') -Raw
    $login = [regex]::Match($workflow, '(?m)^      run: \|\r?\n(?<body>(?:        [^\r\n]*\r?\n)+)')
    if (!$login.Success) {
        throw 'Cannot find the Docker login step'
    }
    $script:loginScript = [scriptblock]::Create($login.Groups['body'].Value)

    function docker {
        [CmdletBinding(PositionalBinding = $false)]
        param(
            [Parameter(Position = 0, ValueFromRemainingArguments)] [string[]] $Arguments,
            [Parameter(ValueFromPipeline)] [string] $InputObject
        )
        process {
            $state = $global:WindowsPublishingTestState
            $state.DockerCalls.Add([pscustomobject]@{ Arguments = @($Arguments) })
            $global:LASTEXITCODE = 0
            if ($Arguments[0] -eq $state.FailureCommand -and
                ($state.FailureTag -eq '*' -or $Arguments -contains $state.FailureTag)) {
                $global:LASTEXITCODE = 17
            }
        }
    }
}

Describe 'Windows image publishing' {
    BeforeEach {
        $script:environment = @{}
        foreach ($name in 'DOCKER_PUSH', 'GITHUB_EVENT_NAME', 'GITHUB_REF', 'TAG', 'DOCKERHUB_TOKEN') {
            $script:environment[$name] = [Environment]::GetEnvironmentVariable($name)
        }
        $script:previousExitCode = $global:LASTEXITCODE
        $script:previousLocation = Get-Location
        $script:state = [pscustomobject]@{
            DockerCalls = [System.Collections.Generic.List[object]]::new()
            FailureCommand = ''
            FailureTag = '*'
            TestFailures = 0
            MavenVersion = '3.10.2'
        }
        # Mocks called from the publisher run in that script's scope.
        $global:WindowsPublishingTestState = $script:state
        $env:DOCKER_PUSH = 'true'
        $env:GITHUB_EVENT_NAME = 'push'
        $env:GITHUB_REF = 'refs/heads/main'

        Mock Install-Module {}
        Mock Invoke-Pester { [pscustomobject]@{ FailedCount = $global:WindowsPublishingTestState.TestFailures } }
        Mock Get-Content {
            "FROM mcr.microsoft.com/windows/servercore:ltsc2025`nARG MAVEN_VERSION=$($global:WindowsPublishingTestState.MavenVersion)`n"
        } -ParameterFilter { $LiteralPath -match '[\\/]Dockerfile$' }
    }

    AfterEach {
        foreach ($name in $script:environment.Keys) {
            [Environment]::SetEnvironmentVariable($name, $script:environment[$name])
        }
        Remove-Variable WindowsPublishingTestState -Scope Global
        $global:LASTEXITCODE = $script:previousExitCode
        (Get-Location).Path | Should -Be $script:previousLocation.Path
    }

    It '<Event> on <Ref> with DOCKER_PUSH=<Push> publishes=<Publish>' -ForEach @(
        @{ Event = 'push'; Ref = 'refs/heads/main'; Push = 'true'; Publish = $true }
        @{ Event = 'push'; Ref = 'refs/heads/MAIN'; Push = 'true'; Publish = $false }
        @{ Event = 'push'; Ref = 'refs/heads/feature'; Push = 'true'; Publish = $false }
        @{ Event = 'push'; Ref = 'refs/heads/feature/main'; Push = 'true'; Publish = $false }
        @{ Event = 'push'; Ref = 'refs/tags/main'; Push = 'true'; Publish = $false }
        @{ Event = 'pull_request'; Ref = 'refs/pull/42/merge'; Push = 'true'; Publish = $false }
        @{ Event = 'pull_request'; Ref = 'refs/heads/main'; Push = 'true'; Publish = $false }
        @{ Event = 'workflow_dispatch'; Ref = 'refs/heads/main'; Push = 'true'; Publish = $false }
        @{ Event = 'push'; Ref = 'refs/heads/main'; Push = ''; Publish = $false }
    ) {
        $env:GITHUB_EVENT_NAME = $Event
        $env:GITHUB_REF = $Ref
        $env:DOCKER_PUSH = $Push

        & $script:publisher amazoncorretto-17-windowsservercore

        @($script:state.DockerCalls | Where-Object { $_.Arguments[0] -eq 'build' }).Count | Should -Be 3
        $expectedPushes = if ($Publish) { 3 } else { 0 }
        @($script:state.DockerCalls | Where-Object { $_.Arguments[0] -eq 'push' }).Count | Should -Be $expectedPushes
    }

    It 'uses the actual <Version> version and supported aliases for <Directory>' -ForEach @(
        @{
            Version = '3.10.2'
            Directory = 'amazoncorretto-17-windowsservercore'
            Aliases = @('3.10.2', '3.10', '3')
        }
        @{
            Version = '4.0.0-rc-7'
            Directory = 'amazoncorretto-17-windowsservercore-maven-4'
            Aliases = @('4.0.0-rc-7')
        }
        @{
            Version = '4.0.0-rc-7'
            Directory = 'azulzulu-17-windowsservercore-maven-4'
            Aliases = @('4.0.0-rc-7')
        }
    ) {
        $script:state.MavenVersion = $Version
        & $script:publisher $Directory

        $variant = $Directory -replace '-maven-4$', ''
        $expected = $Aliases | ForEach-Object { "csanchez/maven:${_}-${variant}-ltsc2025" }
        $built = $script:state.DockerCalls | Where-Object { $_.Arguments[0] -eq 'build' } |
            ForEach-Object { $_.Arguments[2] }
        $pushed = $script:state.DockerCalls | Where-Object { $_.Arguments[0] -eq 'push' } |
            ForEach-Object { $_.Arguments[1] }
        ($built -join ',') | Should -Be ($expected -join ',')
        ($pushed -join ',') | Should -Be ($expected -join ',')
    }

    It 'stops after <Command> fails for alias <Alias>, before a later success can hide it' -ForEach @(
        @{ Command = 'build'; Alias = '3.10.2'; Calls = 1 }
        @{ Command = 'push'; Alias = '3.10.2'; Calls = 2 }
        @{ Command = 'build'; Alias = '3.10'; Calls = 3 }
        @{ Command = 'push'; Alias = '3.10'; Calls = 4 }
    ) {
        $script:state.FailureCommand = $Command
        $script:state.FailureTag = "csanchez/maven:${Alias}-amazoncorretto-17-windowsservercore-ltsc2025"

        { & $script:publisher amazoncorretto-17-windowsservercore } |
            Should -Throw "*Docker $Command failed*exit code 17*"

        $script:state.DockerCalls.Count | Should -Be $Calls
    }

    It 'does not build or push after image tests fail' {
        $script:state.TestFailures = 1

        { & $script:publisher amazoncorretto-17-windowsservercore } | Should -Throw '*Tests failed*'

        $script:state.DockerCalls.Count | Should -Be 0
    }

    It 'rejects Dockerfiles without publishing metadata' {
        $script:state.MavenVersion = ''

        { & $script:publisher amazoncorretto-17-windowsservercore } |
            Should -Throw '*Cannot determine Maven version or Windows base tag*'

        $script:state.DockerCalls.Count | Should -Be 0
    }

    It 'allows a successful Docker login' {
        $env:DOCKERHUB_TOKEN = 'test-token'

        { & $script:loginScript } | Should -Not -Throw

        ($script:state.DockerCalls[0].Arguments -join ' ') |
            Should -Be 'login --username csanchez --password-stdin'
    }

    It 'fails the login step immediately when Docker login fails' {
        $env:DOCKERHUB_TOKEN = 'test-token'
        $script:state.FailureCommand = 'login'

        { & $script:loginScript } | Should -Throw '*Docker login failed with exit code 17*'

        $script:state.DockerCalls.Count | Should -Be 1
    }
}
