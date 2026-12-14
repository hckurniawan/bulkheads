#!/bin/bash
# Tests for the argument parsers: args_parse's command and `--` rules, and the
# `--bulkhead-env` run option args_parse_run adds. Pure string handling, so no engine.
set -e

. "$(cd -P "$(dirname "$0")" && pwd)/lib.sh"

# Runs a parser in a subshell and prints what it set, one item per line as
# `command=<x>`, `forward=<x>` and `run=<x>`, so a case can compare the whole result.
# RESERVED, when set, is the wrapper's ARGS_ENV_RESERVED list.
parse() {
	(
		. "${REPO_DIR}/lib/args.sh"
		[ -z "${RESERVED}" ] || ARGS_ENV_RESERVED=(${RESERVED})
		"$@"
		printf 'command=%s\n' "${ARGS_COMMAND}"
		[ "${#FORWARD_ARGS[@]}" -eq 0 ] || printf 'forward=%s\n' "${FORWARD_ARGS[@]}"
		[ "${#ARGS_RUN_OPTS[@]}" -eq 0 ] || printf 'run=%s\n' "${ARGS_RUN_OPTS[@]}"
	)
}

# Asserts that `parse <args…>` exits 0 and prints exactly <expected>.
assert_parse() {
	local expected
	expected="$1"
	shift
	assert_status 0 parse "$@"
	[ "${OUT}" = "${expected}" ] || fail "'$*' gave:
${OUT}
expected:
${expected}"
}

test_command_and_forwarded_arguments() {
	assert_parse 'command=update' args_parse update update
	assert_parse $'command=\nforward=plan\nforward=-out=x' args_parse update plan -out=x
	assert_parse $'command=update\nforward=-v' args_parse_run update -v update
}

test_double_dash_forwards_verbatim() {
	assert_parse $'command=\nforward=update\nforward=--' args_parse update -- update --
	assert_parse $'command=\nforward=--bulkhead-env\nforward=A=1' \
		args_parse_run update -- --bulkhead-env A=1
}

test_command_twice_is_an_error() {
	assert_status 1 parse args_parse update update update
	assert_out_contains "given twice"
	assert_status 1 parse args_parse_run update update update
}

test_no_command_name_is_an_error() {
	assert_status 1 parse args_parse ""
	assert_status 1 parse args_parse_run ""
}

test_env_with_a_value() {
	assert_parse $'command=\nforward=plan\nrun=-e\nrun=A=1' \
		args_parse_run update --bulkhead-env A=1 plan
	# The value is kept as it is: spaces, further `=` and an empty value.
	assert_parse $'command=\nrun=-e\nrun=A=x y=z\nrun=-e\nrun=B=' \
		args_parse_run update --bulkhead-env 'A=x y=z' --bulkhead-env B=
}

test_env_repeats_in_order_anywhere_before_double_dash() {
	assert_parse $'command=\nforward=plan\nforward=-v\nrun=-e\nrun=A=1\nrun=-e\nrun=B=2' \
		args_parse_run update plan --bulkhead-env A=1 -v --bulkhead-env B=2
}

test_env_inherits_by_name_only() {
	export BULKHEAD_TEST_SECRET=hunter2
	assert_parse $'command=\nrun=-e\nrun=BULKHEAD_TEST_SECRET' \
		args_parse_run update --bulkhead-env BULKHEAD_TEST_SECRET
	# Set but empty still counts as set.
	export BULKHEAD_TEST_EMPTY=
	assert_parse $'command=\nrun=-e\nrun=BULKHEAD_TEST_EMPTY' \
		args_parse_run update --bulkhead-env BULKHEAD_TEST_EMPTY
}

test_env_inherit_of_an_unset_name_is_an_error() {
	unset BULKHEAD_TEST_UNSET
	assert_status 1 parse args_parse_run update --bulkhead-env BULKHEAD_TEST_UNSET
	assert_out_contains "BULKHEAD_TEST_UNSET is not set in your environment"
	# A shell variable that isn't exported wouldn't reach the container either.
	BULKHEAD_TEST_LOCAL=x
	assert_status 1 parse args_parse_run update --bulkhead-env BULKHEAD_TEST_LOCAL
}

test_env_invalid_name_is_an_error() {
	local spec
	for spec in 1A=x 'A B=x' A-B=x =x '' 'A;B'; do
		assert_status 1 parse args_parse_run update --bulkhead-env "${spec}"
		assert_out_contains "not a valid variable name"
	done
}

test_env_without_a_variable_is_an_error() {
	assert_status 1 parse args_parse_run update plan --bulkhead-env
	assert_out_contains "needs a variable after it"
	assert_status 1 parse args_parse_run update --bulkhead-env -- plan
	assert_out_contains "needs a variable after it"
}

test_env_reserved_name_is_refused() {
	RESERVED="HOME TZ"
	assert_status 1 parse args_parse_run update --bulkhead-env HOME=/x
	assert_out_contains "HOME is set by the"
	assert_status 1 parse args_parse_run update --bulkhead-env TZ
	assert_parse $'command=\nrun=-e\nrun=HOMER=1' args_parse_run update --bulkhead-env HOMER=1
}

test_env_equals_form_and_unknown_options_are_errors() {
	assert_status 1 parse args_parse_run update --bulkhead-env=A=1
	assert_out_contains "as two arguments"
	assert_status 1 parse args_parse_run update --bulkhead-mount /x
	assert_out_contains "Unknown option '--bulkhead-mount'"
}

test_env_is_accepted_beside_the_command() {
	assert_parse $'command=update\nrun=-e\nrun=A=1' args_parse_run update --bulkhead-env A=1 update
}

test_args_parse_leaves_the_flag_to_the_tool() {
	# args_parse is unchanged: it has no run options, so the flag is an ordinary argument.
	assert_parse $'command=\nforward=--bulkhead-env\nforward=A=1' \
		args_parse update --bulkhead-env A=1
}

run_tests
