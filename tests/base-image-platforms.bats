#!/usr/bin/env bats

@test "select publish platforms from upstream base manifests" {
    run python3 -B -m unittest discover -s "$BATS_TEST_DIRNAME" -p test_base_image_platforms.py
    printf '%s\n' "$output"
    [ "$status" -eq 0 ]
}
