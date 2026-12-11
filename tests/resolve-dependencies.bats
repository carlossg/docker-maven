#!/usr/bin/env bats

setup() {
    # renovate: datasource=maven packageName=org.apache.maven.plugins:maven-dependency-plugin
    MAVEN_DEPENDENCY_PLUGIN_VERSION=3.8.1

    export RESOLVE_TEST_STATE="$BATS_TEST_TMPDIR"
    export RESOLVE_TEST_OFFLINE_MODE=success
    export RESOLVE_TEST_OFFLINE_STATUS=44
    export RESOLVE_TEST_OFFLINE_ERROR='[ERROR] Invalid Maven settings'
    export RESOLVE_TEST_FAILURES=0
    export RESOLVE_TEST_ERROR='[ERROR] Could not transfer artifact from central: HTTP Status: 429'
    export RESOLVE_TEST_STATUS=42
    export RESOLVE_TEST_PARTIAL_CACHE=0
    mkdir -p "$RESOLVE_TEST_STATE/bin"
    export PATH="$RESOLVE_TEST_STATE/bin:$PATH"

    cat > "$RESOLVE_TEST_STATE/bin/mvn" <<'EOF'
#!/bin/sh
set -eu
call=1
if [ -f "$RESOLVE_TEST_STATE/call" ]; then
    call=$(($(cat "$RESOLVE_TEST_STATE/call") + 1))
fi
printf '%s\n' "$call" > "$RESOLVE_TEST_STATE/call"
printf '%s\n' "$@" > "$RESOLVE_TEST_STATE/args-$call"
offline=false
for arg do
    if [ "$arg" = -o ]; then
        offline=true
    fi
done

if [ "$offline" = true ]; then
    if [ "$RESOLVE_TEST_PARTIAL_CACHE" -eq 1 ] &&
        [ ! -f "$RESOLVE_TEST_STATE/partial-artifact" ]; then
        exit 98
    fi
    case "$RESOLVE_TEST_OFFLINE_MODE" in
        success)
            echo '[INFO] BUILD SUCCESS'
            exit 0
            ;;
        missing)
            echo '[ERROR] Cannot access central (https://repo.maven.apache.org/maven2) in offline mode and the artifact junit:junit:jar:4.13.1 has not been downloaded from it before.'
            exit "$RESOLVE_TEST_OFFLINE_STATUS"
            ;;
        error)
            printf '%s\n' "$RESOLVE_TEST_OFFLINE_ERROR" >&2
            exit "$RESOLVE_TEST_OFFLINE_STATUS"
            ;;
    esac
    exit 97
fi

online_attempt=1
if [ -f "$RESOLVE_TEST_STATE/online-attempt" ]; then
    online_attempt=$(($(cat "$RESOLVE_TEST_STATE/online-attempt") + 1))
fi
printf '%s\n' "$online_attempt" > "$RESOLVE_TEST_STATE/online-attempt"
if [ "$RESOLVE_TEST_PARTIAL_CACHE" -eq 1 ] &&
    [ ! -f "$RESOLVE_TEST_STATE/partial-artifact" ]; then
    exit 98
fi
touch "$RESOLVE_TEST_STATE/downloaded-artifact"
if [ "$online_attempt" -le "$RESOLVE_TEST_FAILURES" ]; then
    printf '%s\n' "$RESOLVE_TEST_ERROR" >&2
    exit "$RESOLVE_TEST_STATUS"
fi
echo '[INFO] BUILD SUCCESS'
EOF
    cat > "$RESOLVE_TEST_STATE/bin/sleep" <<'EOF'
#!/bin/sh
printf '%s\n' "$1" >> "$RESOLVE_TEST_STATE/delays"
EOF
    chmod +x "$RESOLVE_TEST_STATE/bin/mvn" "$RESOLVE_TEST_STATE/bin/sleep"
}

@test "complete cache resolves offline without a network attempt" {
    run sh "$BATS_TEST_DIRNAME/resolve-dependencies.sh" -f 'fixture path/pom.xml' -s settings.xml
    [ "$status" -eq 0 ]
    [ "$(cat "$RESOLVE_TEST_STATE/call")" -eq 1 ]
    [ "$(cat "$RESOLVE_TEST_STATE/args-1")" = "$(printf '%s\n' \
        -o -B -f 'fixture path/pom.xml' -s settings.xml \
        "org.apache.maven.plugins:maven-dependency-plugin:${MAVEN_DEPENDENCY_PLUGIN_VERSION}:resolve" \
        install archetype:generate \
        -DgroupId=bats-testing \
        -DartifactId=bats-test-project \
        -DarchetypeArtifactId=maven-archetype-quickstart \
        -DoutputDirectory=/tmp \
        -DinteractiveMode=false)" ]
    [ ! -e "$RESOLVE_TEST_STATE/online-attempt" ]
    [ ! -e "$RESOLVE_TEST_STATE/delays" ]
}

@test "cold cache falls back online only for a diagnosed missing artifact" {
    export RESOLVE_TEST_OFFLINE_MODE=missing
    run sh "$BATS_TEST_DIRNAME/resolve-dependencies.sh" -f pom.xml -s settings.xml
    [ "$status" -eq 0 ]
    [ "$(cat "$RESOLVE_TEST_STATE/call")" -eq 2 ]
    [ "$(cat "$RESOLVE_TEST_STATE/args-1" | head -1)" = -o ]
    [ "$(cat "$RESOLVE_TEST_STATE/args-2" | head -1)" = -B ]
    [ "$(cat "$RESOLVE_TEST_STATE/online-attempt")" -eq 1 ]
    [ -e "$RESOLVE_TEST_STATE/downloaded-artifact" ]
    [ ! -e "$RESOLVE_TEST_STATE/delays" ]
}

@test "incomplete cache is preserved while missing artifacts are populated online" {
    export RESOLVE_TEST_OFFLINE_MODE=missing
    export RESOLVE_TEST_PARTIAL_CACHE=1
    touch "$RESOLVE_TEST_STATE/partial-artifact"
    run sh "$BATS_TEST_DIRNAME/resolve-dependencies.sh" -f pom.xml -s settings.xml
    [ "$status" -eq 0 ]
    [ "$(cat "$RESOLVE_TEST_STATE/call")" -eq 2 ]
    [ -e "$RESOLVE_TEST_STATE/partial-artifact" ]
    [ -e "$RESOLVE_TEST_STATE/downloaded-artifact" ]
}

assert_throttling_recovery() {
    export RESOLVE_TEST_OFFLINE_MODE=missing
    export RESOLVE_TEST_FAILURES=1
    run sh "$BATS_TEST_DIRNAME/resolve-dependencies.sh" -f pom.xml -s settings.xml
    [ "$status" -eq 0 ]
    [ "$(cat "$RESOLVE_TEST_STATE/call")" -eq 3 ]
    [ "$(cat "$RESOLVE_TEST_STATE/online-attempt")" -eq 2 ]
    [ "$(cat "$RESOLVE_TEST_STATE/delays")" = 60 ]
    [ "$(cat "$RESOLVE_TEST_STATE/args-3")" = "$(printf '%s\n' \
        -B -U -f pom.xml -s settings.xml \
        "org.apache.maven.plugins:maven-dependency-plugin:${MAVEN_DEPENDENCY_PLUGIN_VERSION}:resolve" \
        install archetype:generate \
        -DgroupId=bats-testing \
        -DartifactId=bats-test-project \
        -DarchetypeArtifactId=maven-archetype-quickstart \
        -DoutputDirectory=/tmp \
        -DinteractiveMode=false)" ]
    [[ "$output" == *"$RESOLVE_TEST_ERROR"* ]]
    [[ "$output" == *'BUILD SUCCESS'* ]]
}

@test "online dependency resolution retries status code 429 errors" {
    export RESOLVE_TEST_ERROR='[ERROR] Could not transfer artifact from central: status code: 429, reason phrase: Too Many Requests (429)'
    assert_throttling_recovery
}

@test "online dependency resolution retries HTTP Status 429 errors" {
    assert_throttling_recovery
}

@test "dependency resolution surfaces the final failure after bounded backoff" {
    export RESOLVE_TEST_OFFLINE_MODE=missing
    export RESOLVE_TEST_FAILURES=3
    run sh "$BATS_TEST_DIRNAME/resolve-dependencies.sh" -f pom.xml -s settings.xml
    [ "$status" -eq "$RESOLVE_TEST_STATUS" ]
    [ "$(cat "$RESOLVE_TEST_STATE/online-attempt")" -eq 3 ]
    [ "$(cat "$RESOLVE_TEST_STATE/delays")" = "$(printf '%s\n' 60 120)" ]
    [ "$(grep -cF "$RESOLVE_TEST_ERROR" <<< "$output")" -eq 3 ]
}

@test "offline configuration errors are surfaced without online fallback" {
    export RESOLVE_TEST_OFFLINE_MODE=error
    export RESOLVE_TEST_OFFLINE_ERROR='[ERROR] Unknown lifecycle phase broken'
    run sh "$BATS_TEST_DIRNAME/resolve-dependencies.sh" -f pom.xml -s settings.xml
    [ "$status" -eq "$RESOLVE_TEST_OFFLINE_STATUS" ]
    [ "$(cat "$RESOLVE_TEST_STATE/call")" -eq 1 ]
    [ ! -e "$RESOLVE_TEST_STATE/online-attempt" ]
    [[ "$output" == *"$RESOLVE_TEST_OFFLINE_ERROR"* ]]
}

@test "online authentication errors are surfaced unchanged after cache miss" {
    export RESOLVE_TEST_OFFLINE_MODE=missing
    export RESOLVE_TEST_FAILURES=3
    export RESOLVE_TEST_STATUS=17
    export RESOLVE_TEST_ERROR='[ERROR] Could not transfer artifact from central: status code: 401, reason phrase: Unauthorized (401)'
    run sh "$BATS_TEST_DIRNAME/resolve-dependencies.sh" -f pom.xml -s settings.xml
    [ "$status" -eq 17 ]
    [ "$(cat "$RESOLVE_TEST_STATE/online-attempt")" -eq 1 ]
    [ ! -e "$RESOLVE_TEST_STATE/delays" ]
    [[ "$output" == *"$RESOLVE_TEST_ERROR"* ]]
}

@test "offline warnings about throttling do not trigger online fallback" {
    export RESOLVE_TEST_OFFLINE_MODE=error
    export RESOLVE_TEST_OFFLINE_ERROR='[WARNING] GET request failed due to status 429. Retrying...
[ERROR] Invalid Maven settings'
    run sh "$BATS_TEST_DIRNAME/resolve-dependencies.sh" -f pom.xml -s settings.xml
    [ "$status" -eq "$RESOLVE_TEST_OFFLINE_STATUS" ]
    [ "$(cat "$RESOLVE_TEST_STATE/call")" -eq 1 ]
    [ ! -e "$RESOLVE_TEST_STATE/online-attempt" ]
    [[ "$output" == *"$RESOLVE_TEST_OFFLINE_ERROR"* ]]
}
