#!/bin/sh
set -eu

# renovate: datasource=maven packageName=org.apache.maven.plugins:maven-dependency-plugin
MAVEN_DEPENDENCY_PLUGIN_VERSION=3.8.1

goal="org.apache.maven.plugins:maven-dependency-plugin:${MAVEN_DEPENDENCY_PLUGIN_VERSION}:resolve"

maven_goals() {
    mvn "$@" "$goal" install archetype:generate \
        -DgroupId=bats-testing \
        -DartifactId=bats-test-project \
        -DarchetypeArtifactId=maven-archetype-quickstart \
        -DoutputDirectory=/tmp \
        -DinteractiveMode=false
}

if output=$(maven_goals -o -B "$@" 2>&1); then
    printf '%s\n' "$output"
    exit 0
else
    status=$?
fi
printf '%s\n' "$output"

# Only a diagnosed missing local artifact permits an online retry.
if ! printf '%s\n' "$output" |
    grep -Eq 'Cannot access .* in offline mode and the artifact .+ has not been downloaded from it before\.?'; then
    exit "$status"
fi

printf 'Maven fixture repository is incomplete; resolving dependencies online.\n' >&2

attempt=1
while :; do
    if output=$(maven_goals -B "$@" 2>&1); then
        printf '%s\n' "$output"
        exit 0
    else
        status=$?
    fi
    printf '%s\n' "$output"

    # A recovered 429 warning must not turn a different failure into a retry.
    if [ "$attempt" -ge 3 ] || ! printf '%s\n' "$output" |
        grep -Eq '\[ERROR\].*[Ss]tatus( code)?:?[[:space:]]+429([^0-9]|$)'; then
        exit "$status"
    fi

    delay=$((attempt * 60))
    printf 'Maven Central throttled dependency resolution; retrying in %s seconds.\n' "$delay" >&2
    sleep "$delay"
    if [ "$attempt" -eq 1 ]; then
        # Bypass negatively cached transfers without discarding successful downloads.
        set -- -U "$@"
    fi
    attempt=$((attempt + 1))
done
