#!/bin/sh
set -eu

dockerfile=$1
versions=$(sed -nE \
    -e 's/^FROM maven:([^ ]+)-eclipse-temurin[^ ]*( .*)?$/\1/p' \
    -e 's/^ARG MAVEN_VERSION=([^[:space:]]+).*$/\1/p' \
    "$dockerfile")
version=$(printf '%s\n' "$versions" | sort -u)

if [ "$(printf '%s\n' "$version" | wc -l | tr -d ' ')" -ne 1 ] ||
    ! printf '%s\n' "$version" | grep -Eq '^[0-9]+(\.[0-9]+)+([.-][A-Za-z0-9]+)*$'; then
    printf 'Cannot determine a unique Maven version from %s\n' "$dockerfile" >&2
    exit 1
fi

printf '%s\n' "$version"
