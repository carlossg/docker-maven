#!/usr/bin/env bats

@test "matching Maven versions share cache version across image variants" {
    run sh "$BATS_TEST_DIRNAME/maven-version.sh" "$BATS_TEST_DIRNAME/../sapmachine-21/Dockerfile"
    [ "$status" -eq 0 ]
    local version="$output"
    run sh "$BATS_TEST_DIRNAME/maven-version.sh" "$BATS_TEST_DIRNAME/../amazoncorretto-11/Dockerfile"
    [ "$status" -eq 0 ]
    [ "$output" = "$version" ]
}

@test "source-built Maven and upstream image versions match" {
    run sh "$BATS_TEST_DIRNAME/maven-version.sh" "$BATS_TEST_DIRNAME/../eclipse-temurin-17-noble-maven-4/Dockerfile"
    [ "$status" -eq 0 ]
    local version="$output"
    run sh "$BATS_TEST_DIRNAME/maven-version.sh" "$BATS_TEST_DIRNAME/../sapmachine-21-maven-4/Dockerfile"
    [ "$status" -eq 0 ]
    [ "$output" = "$version" ]
}

@test "unknown and ambiguous Maven versions fail" {
    printf 'FROM example:latest\n' > "$BATS_TEST_TMPDIR/Dockerfile"
    run sh "$BATS_TEST_DIRNAME/maven-version.sh" "$BATS_TEST_TMPDIR/Dockerfile"
    [ "$status" -ne 0 ]
    [[ "$output" == *"Cannot determine a unique Maven version"* ]]

    printf '%s\n' 'ARG MAVEN_VERSION=3.9.9' 'ARG MAVEN_VERSION=4.0.0-rc-7' > "$BATS_TEST_TMPDIR/Dockerfile"
    run sh "$BATS_TEST_DIRNAME/maven-version.sh" "$BATS_TEST_TMPDIR/Dockerfile"
    [ "$status" -ne 0 ]
    [[ "$output" == *"Cannot determine a unique Maven version"* ]]
}
