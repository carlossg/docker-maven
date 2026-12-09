#!/usr/bin/env bats

setup() {
    # renovate: datasource=maven packageName=org.apache.maven.plugins:maven-dependency-plugin
    MAVEN_DEPENDENCY_PLUGIN_VERSION=3.8.1

    export RESOLVE_TEST_STATE="$BATS_TEST_TMPDIR"
    export RESOLVE_TEST_FAILURES=0
    export RESOLVE_TEST_ERROR='[ERROR] Could not transfer artifact from central: HTTP Status: 429'
    export RESOLVE_TEST_STATUS=42
    mkdir -p "$RESOLVE_TEST_STATE/bin"
    export PATH="$RESOLVE_TEST_STATE/bin:$PATH"

    cat > "$RESOLVE_TEST_STATE/bin/mvn" <<'EOF'
#!/bin/sh
set -eu
attempt=1
if [ -f "$RESOLVE_TEST_STATE/attempt" ]; then
    attempt=$(($(cat "$RESOLVE_TEST_STATE/attempt") + 1))
    test -f "$RESOLVE_TEST_STATE/downloaded-artifact" || exit 99
fi
printf '%s\n' "$attempt" > "$RESOLVE_TEST_STATE/attempt"
printf '%s\n' "$@" > "$RESOLVE_TEST_STATE/args-$attempt"
touch "$RESOLVE_TEST_STATE/downloaded-artifact"
if [ "$attempt" -le "$RESOLVE_TEST_FAILURES" ]; then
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

@test "dependency resolution succeeds without retrying or forcing updates" {
    run sh "$BATS_TEST_DIRNAME/resolve-dependencies.sh" -f 'fixture path/pom.xml' -s settings.xml
    [ "$status" -eq 0 ]
    [ "$(cat "$RESOLVE_TEST_STATE/attempt")" -eq 1 ]
    [ ! -e "$RESOLVE_TEST_STATE/delays" ]
    [ "$(cat "$RESOLVE_TEST_STATE/args-1")" = "$(printf '%s\n' \
        -B -f 'fixture path/pom.xml' -s settings.xml \
        "org.apache.maven.plugins:maven-dependency-plugin:${MAVEN_DEPENDENCY_PLUGIN_VERSION}:resolve")" ]
}

assert_throttling_recovery() {
    export RESOLVE_TEST_FAILURES=1
    run sh "$BATS_TEST_DIRNAME/resolve-dependencies.sh" -f pom.xml -s settings.xml
    [ "$status" -eq 0 ]
    [ "$(cat "$RESOLVE_TEST_STATE/attempt")" -eq 2 ]
    [ "$(cat "$RESOLVE_TEST_STATE/delays")" = 60 ]
    [ "$(cat "$RESOLVE_TEST_STATE/args-2")" = "$(printf '%s\n' \
        -B -U -f pom.xml -s settings.xml \
        "org.apache.maven.plugins:maven-dependency-plugin:${MAVEN_DEPENDENCY_PLUGIN_VERSION}:resolve")" ]
    [[ "$output" == *"$RESOLVE_TEST_ERROR"* ]]
    [[ "$output" == *'BUILD SUCCESS'* ]]
}

@test "dependency resolution retries status code 429 errors and preserves downloads" {
    export RESOLVE_TEST_ERROR='[ERROR] Could not transfer artifact from central: status code: 429, reason phrase: Too Many Requests (429)'
    assert_throttling_recovery
}

@test "dependency resolution retries HTTP Status 429 errors and preserves downloads" {
    assert_throttling_recovery
}

@test "dependency resolution surfaces the final failure after bounded backoff" {
    export RESOLVE_TEST_FAILURES=3
    run sh "$BATS_TEST_DIRNAME/resolve-dependencies.sh" -f pom.xml -s settings.xml
    [ "$status" -eq "$RESOLVE_TEST_STATUS" ]
    [ "$(cat "$RESOLVE_TEST_STATE/attempt")" -eq 3 ]
    [ "$(cat "$RESOLVE_TEST_STATE/delays")" = "$(printf '%s\n' 60 120)" ]
    [ "$(grep -cF "$RESOLVE_TEST_ERROR" <<< "$output")" -eq 3 ]
}

@test "dependency resolution fails immediately on non-429 errors despite earlier throttling warnings" {
    export RESOLVE_TEST_FAILURES=3
    export RESOLVE_TEST_STATUS=17
    export RESOLVE_TEST_ERROR
    RESOLVE_TEST_ERROR=$(printf '%s\n' \
        '[WARNING] GET request failed due to status 429. Retrying...' \
        '[ERROR] Could not transfer artifact from central: status code: 401, reason phrase: Unauthorized (401)')
    run sh "$BATS_TEST_DIRNAME/resolve-dependencies.sh" -f pom.xml -s settings.xml
    [ "$status" -eq 17 ]
    [ "$(cat "$RESOLVE_TEST_STATE/attempt")" -eq 1 ]
    [ ! -e "$RESOLVE_TEST_STATE/delays" ]
    [[ "$output" == *"$RESOLVE_TEST_ERROR"* ]]
}
