#!/usr/bin/env bats

setup() {
    docker() { :; }
    source "$BATS_TEST_DIRNAME/test_helpers.bash"
    sleep() { :; }
    export RETRY_RATE_LIMIT_ATTEMPTS=3
    export RETRY_RATE_LIMIT_DELAY=0
    export RETRY_TEST_FAILURES=1
    export RETRY_TEST_ERROR='HTTP Status: 429'
}

retry_test_command() {
    local call=1
    if [ -f "$BATS_TEST_TMPDIR/calls" ]; then
        call=$(($(cat "$BATS_TEST_TMPDIR/calls") + 1))
    fi
    printf '%s\n' "$call" > "$BATS_TEST_TMPDIR/calls"
    if [ "$call" -le "$RETRY_TEST_FAILURES" ]; then
        printf '%s\n' "$RETRY_TEST_ERROR" >&2
        return 42
    fi
    echo success
}

@test "invalid attempt limits fail before running the command" {
    local value
    for value in invalid -1 1.5; do
        export RETRY_RATE_LIMIT_ATTEMPTS="$value"
        run retry_on_rate_limit retry_test_command
        [ "$status" -eq 2 ]
        [[ "$output" == *"RETRY_RATE_LIMIT_ATTEMPTS must be a non-negative integer"* ]]
        [ ! -e "$BATS_TEST_TMPDIR/calls" ]
    done
}

@test "rate-limited command can succeed on retry" {
    run retry_on_rate_limit retry_test_command
    [ "$status" -eq 0 ]
    [ "$(cat "$BATS_TEST_TMPDIR/calls")" -eq 2 ]
    [[ "$output" == *success* ]]
}

@test "persistent rate limiting stops at the attempt limit" {
    export RETRY_TEST_FAILURES=10
    run retry_on_rate_limit retry_test_command
    [ "$status" -eq 42 ]
    [ "$(cat "$BATS_TEST_TMPDIR/calls")" -eq 3 ]
}

@test "unrelated failures are not retried" {
    export RETRY_TEST_ERROR='invalid configuration'
    run retry_on_rate_limit retry_test_command
    [ "$status" -eq 42 ]
    [ "$(cat "$BATS_TEST_TMPDIR/calls")" -eq 1 ]
}
