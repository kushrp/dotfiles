#!/usr/bin/env zsh

set -u

zmodload zsh/datetime
guard=${GUARD_UNDER_TEST:-${0:A:h}/ask-rogo-validate}
test_dir=$(mktemp -d "${TMPDIR:-/tmp}/ask-rogo-validate-test.XXXXXX")

cleanup() {
  rm -rf -- "$test_dir"
}

trap cleanup EXIT

fail() {
  print -u2 -- "FAIL: $1"
  exit 1
}

run_guard() {
  ASK_ROGO_VALIDATION_LOCK="$test_dir/validation.lock" \
    ASK_ROGO_VALIDATION_TIMEOUT="${ASK_ROGO_VALIDATION_TIMEOUT:-5s}" \
    "$guard" "$@"
}

[[ -x "$guard" ]] || fail "guard is not executable: $guard"

set +e
no_command_output=$(run_guard 2>&1)
no_command_status=$?
set -e

[[ $no_command_status -eq 64 ]] || fail "missing command returned $no_command_status"
[[ $no_command_output == *"Usage:"* ]] || fail "missing command did not show usage"

concurrency=$(run_guard zsh -c 'print -r -- "$TURBO_CONCURRENCY"') || fail "command forwarding failed"
[[ $concurrency == "1" ]] || fail "expected TURBO_CONCURRENCY=1, got $concurrency"
[[ ! -e "$test_dir/validation.lock" ]] || fail "successful run left the lock behind"

separator_output=$(run_guard -- /usr/bin/printf '%s\n' "separator works") || fail "separator invocation failed"
[[ $separator_output == "separator works" ]] || fail "separator invocation changed the command"

concurrency=$(TURBO_CONCURRENCY=8 run_guard zsh -c 'print -r -- "$TURBO_CONCURRENCY"') || fail "concurrency override check failed"
[[ $concurrency == "1" ]] || fail "inherited concurrency bypassed the guard: $concurrency"

wait_for_file() {
  for _ in {1..60}; do
    [[ -e $1 ]] && return 0
    sleep 0.05
  done
  fail "$2"
}

# A second run takes the free slot instead of waiting behind the first.
run_guard zsh -c 'touch "$1"; sleep 2' zsh "$test_dir/ready" &
holder_pid=$!
wait_for_file "$test_dir/ready" "slot 1 holder did not start"
second_started=$EPOCHREALTIME
run_guard true || fail "second slot run failed"
(( EPOCHREALTIME - second_started < 1 )) || fail "second run waited although slot 2 was free"
wait "$holder_pid" || fail "slot 1 holder failed"
[[ ! -e "$test_dir/validation.lock" && ! -e "$test_dir/validation.lock.2" ]] || fail "finished runs left a slot behind"

# With one slot, waiters run in arrival order.
order_file="$test_dir/order"
ASK_ROGO_VALIDATION_SLOTS=1 run_guard zsh -c 'touch "$1"; sleep 1.5' zsh "$test_dir/ready1" &
holder_pid=$!
wait_for_file "$test_dir/ready1" "queue holder did not start"
ASK_ROGO_VALIDATION_SLOTS=1 run_guard zsh -c 'print first >> "$1"' zsh "$order_file" 2>/dev/null &
first_pid=$!
sleep 0.3
ASK_ROGO_VALIDATION_SLOTS=1 run_guard zsh -c 'print second >> "$1"' zsh "$order_file" 2>/dev/null &
second_pid=$!
wait "$holder_pid" "$first_pid" "$second_pid" || fail "queued runs failed"
[[ $(<"$order_file") == $'first\nsecond' ]] || fail "queue ran out of order: $(<"$order_file")"
[[ -z $(print -r -- "$test_dir"/validation.lock.queue/*(N)) ]] || fail "queue left tickets behind"

# A waiter gives up with exit 75 after the maximum wait.
ASK_ROGO_VALIDATION_SLOTS=1 run_guard zsh -c 'touch "$1"; sleep 3' zsh "$test_dir/ready2" &
holder_pid=$!
wait_for_file "$test_dir/ready2" "wait-cap holder did not start"
set +e
gave_up_output=$(ASK_ROGO_VALIDATION_SLOTS=1 ASK_ROGO_VALIDATION_MAX_WAIT=1 run_guard true 2>&1)
gave_up_status=$?
set -e
[[ $gave_up_status -eq 75 ]] || fail "wait cap returned $gave_up_status"
[[ $gave_up_output == *"gave up"* ]] || fail "wait cap message is unclear"
wait "$holder_pid" || fail "wait-cap holder failed"

set +e
nested_output=$(run_guard "$guard" true 2>&1)
nested_status=$?
set -e

[[ $nested_status -eq 64 ]] || fail "nested run returned $nested_status"
[[ $nested_output == *"nested inside"* ]] || fail "nested run message is unclear"
[[ ! -e "$test_dir/validation.lock" ]] || fail "nested run left the lock behind"

timeout_pid_file="$test_dir/timeout-child.pid"
set +e
ASK_ROGO_VALIDATION_TIMEOUT=0.2s run_guard sh -c 'echo $$ > "$1"; sleep 10' sh "$timeout_pid_file" >/dev/null 2>&1
timeout_status=$?
set -e

[[ $timeout_status -eq 124 ]] || fail "timeout returned $timeout_status"
timeout_child_pid=$(<"$timeout_pid_file")
! kill -0 "$timeout_child_pid" 2>/dev/null || fail "timeout left child PID $timeout_child_pid running"
[[ ! -e "$test_dir/validation.lock" ]] || fail "timed-out run left the lock behind"

set +e
child_124_output=$(run_guard zsh -c 'exit 124' 2>&1)
child_124_status=$?
set -e

[[ $child_124_status -eq 124 ]] || fail "child exit 124 returned $child_124_status"
[[ $child_124_output != *"sending signal due to timeout"* ]] || fail "child exit 124 was mislabeled as a timeout"

child_pid_file="$test_dir/child.pid"
ASK_ROGO_VALIDATION_LOCK="$test_dir/validation.lock" \
  ASK_ROGO_VALIDATION_TIMEOUT=5s \
  "$guard" sh -c 'echo $$ > "$1"; sleep 30' sh "$child_pid_file" &
wrapper_pid=$!

for _ in {1..40}; do
  [[ -e "$child_pid_file" ]] && break
  sleep 0.05
done

[[ -e "$child_pid_file" ]] || fail "signal test child did not start"
child_pid=$(<"$child_pid_file")
kill -TERM "$wrapper_pid"
set +e
wait "$wrapper_pid"
signal_status=$?
set -e

[[ $signal_status -eq 143 ]] || fail "terminated wrapper returned $signal_status"
for _ in {1..40}; do
  ! kill -0 "$child_pid" 2>/dev/null && break
  sleep 0.05
done
! kill -0 "$child_pid" 2>/dev/null || fail "terminated wrapper left child PID $child_pid running"
[[ ! -e "$test_dir/validation.lock" ]] || fail "terminated wrapper left the lock behind"

print -r -- "999999" > "$test_dir/validation.lock"
set +e
stale_output=$(run_guard true 2>&1)
stale_status=$?
set -e
# macOS shlock reclaims a dead PID's lock in about 1 of 10 attempts, so 0 is also correct here.
if (( stale_status != 0 )); then
  [[ $stale_status -eq 69 ]] || fail "stale lock returned $stale_status"
  [[ $stale_output == *"stale lock"* ]] || fail "stale lock message is unclear"
  [[ -e "$test_dir/validation.lock" ]] || fail "guard removed a stale lock automatically"
fi

print -- "PASS: ask-rogo validation guard"
