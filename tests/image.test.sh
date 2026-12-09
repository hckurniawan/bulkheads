#!/bin/bash
# Tests for the `image` stamp: a wrapper whose image reference changed removes the image
# it ran before. The engine is never called: _image_exists and _image_remove, the only
# two functions that spell `container image …`, are replaced by shell functions that
# keep the "local images" in a file.
set -e

. "$(cd -P "$(dirname "$0")" && pwd)/lib.sh"

# Loads lib/image.sh under the sandbox HOME, then replaces the two engine calls. Local
# images are the lines of ${IMAGES}; REMOVE_FAILS=1 makes every removal fail.
load_image_lib() {
	. "${REPO_DIR}/lib/image.sh"
	IMAGES="${SANDBOX}/images"
	: > "${IMAGES}"
	REMOVE_FAILS=0
	_image_exists() { grep -qxF "$1" "${IMAGES}"; }
	_image_remove() {
		[ "${REMOVE_FAILS}" -eq 0 ] || return 1
		grep -vxF "$1" "${IMAGES}" > "${IMAGES}.new" || true
		mv "${IMAGES}.new" "${IMAGES}"
	}
	STAMP="${BULKHEAD_SYSTEM_DIR}/.${0##*/}.image"
}

# Asserts that the local images are exactly the given ones, in order.
assert_images() {
	local expected
	expected="$(printf '%s\n' "$@")"
	[ "$(cat "${IMAGES}")" = "${expected}" ] || fail "local images are '$(cat "${IMAGES}")', expected '${expected}'"
}

# Asserts that the stamp records <reference>.
assert_stamp() {
	[ "$(cat "${STAMP}")" = "$1" ] || fail "stamp holds '$(cat "${STAMP}")', expected '$1'"
}

test_first_run_records_and_removes_nothing() {
	load_image_lib
	printf '%s\n' tool:1.0 tool:0.9 > "${IMAGES}"
	_image_retire_previous tool:1.0
	assert_images tool:1.0 tool:0.9
	assert_stamp tool:1.0
}

test_same_reference_changes_nothing() {
	load_image_lib
	printf '%s\n' tool:1.0 > "${IMAGES}"
	_image_retire_previous tool:1.0
	_image_retire_previous tool:1.0
	assert_images tool:1.0
	assert_stamp tool:1.0
}

test_bumped_pin_removes_only_the_previous_image() {
	load_image_lib
	printf '%s\n' tool:0.9 tool:1.0 > "${IMAGES}"
	_image_retire_previous tool:1.0
	OUT="$(_image_retire_previous tool:1.1)"
	_image_retire_previous tool:1.1
	assert_out_contains "Removed the previous image tool:1.0"
	assert_images tool:0.9
	assert_stamp tool:1.1
}

test_failed_removal_keeps_the_stamp_and_retries() {
	load_image_lib
	printf '%s\n' tool:1.0 > "${IMAGES}"
	_image_retire_previous tool:1.0
	REMOVE_FAILS=1
	assert_status 0 _image_retire_previous tool:1.1
	assert_out_contains "Could not remove the previous image tool:1.0"
	assert_images tool:1.0
	assert_stamp tool:1.0
	REMOVE_FAILS=0
	_image_retire_previous tool:1.1
	assert_images ""
	assert_stamp tool:1.1
}

test_previous_image_already_gone_just_records() {
	load_image_lib
	_image_retire_previous tool:1.0
	OUT="$(_image_retire_previous tool:1.1)"
	_image_retire_previous tool:1.1
	[ -z "${OUT}" ] || fail "logged '${OUT}' with nothing to remove"
	assert_stamp tool:1.1
}

test_needs_build_retires_the_previous_image() {
	load_image_lib
	printf '%s\n' tool:1.0 > "${IMAGES}"
	! image_needs_build tool:1.0 missing || fail "a present image needed a build"
	image_needs_build tool:1.1 missing >/dev/null || fail "a missing image needed no build"
	[ "${BUILD_REASON}" = "missing" ] || fail "BUILD_REASON is '${BUILD_REASON}'"
	assert_images ""
	assert_stamp tool:1.1
}

run_tests
