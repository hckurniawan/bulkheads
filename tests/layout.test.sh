#!/bin/bash
# Tests that pin bulkhead's on-disk layout. Existing installs already have data and
# source clones at these paths, and their links point into them, so moving one silently
# breaks every install: `bulkhead rm` refuses links into the old sources folder, and
# `source ls`/`add` stop finding the clones. That's why this file spells the documented
# paths out instead of reading them from lib/core.sh, and the only test file the
# hardcoded-path lint check allows to. Moving a path on purpose means changing it here,
# in AGENTS.md and README.md, moving existing installs, and a MAJOR bump.
set -e

. "$(cd -P "$(dirname "$0")" && pwd)/lib.sh"

# The documented locations, under the sandbox HOME.
documented_data_dir() { printf '%s' "${HOME}/bulkhead-data"; }
documented_sources_dir() { printf '%s' "${HOME}/bulkhead-data/.bulkhead/sources"; }

# Prints one of lib/core.sh's globals as it is under the sandbox HOME.
core_value() {
	( . "${REPO_DIR}/lib/core.sh" && eval "printf '%s' \"\${$1}\"" )
}

test_data_dir_is_documented_location() {
	[ "$(core_value BULKHEAD_DATA_DIR)" = "$(documented_data_dir)" ] \
		|| fail "BULKHEAD_DATA_DIR is $(core_value BULKHEAD_DATA_DIR), expected $(documented_data_dir)"
}

test_sources_dir_is_documented_location() {
	[ "$(core_value BULKHEAD_SOURCES_DIR)" = "$(documented_sources_dir)" ] \
		|| fail "BULKHEAD_SOURCES_DIR is $(core_value BULKHEAD_SOURCES_DIR), expected $(documented_sources_dir)"
}

# An install made before any change: the source keeps its wrappers in bin/, as every
# source did before 2.3.0, and is cloned and its wrapper linked by
# hand, at the documented paths, without going through `bulkhead source add`/`add`.
test_existing_source_install_still_works() {
	local repo clone
	repo="${SANDBOX}/personal-repo"
	clone="$(documented_sources_dir)/personal"

	mkdir -p "${repo}/bin"
	printf 'requires=%s\n' "$(current_requires)" > "${repo}/bulkhead-source"
	printf '#!/bin/bash\necho yt-download-video\n' > "${repo}/bin/yt-download-video"
	chmod +x "${repo}/bin/yt-download-video"
	git -C "${repo}" init -q
	git -C "${repo}" add -A
	git -C "${repo}" -c user.name=test -c user.email=test@example.invalid commit -qm fixture
	mkdir -p "$(documented_sources_dir)"
	git clone -q "${repo}" "${clone}"
	ln -s "${clone}/bin/yt-download-video" "${BIN}/yt-download-video"

	assert_status 0 bulkhead source ls
	assert_out_contains "personal"
	assert_status 0 bulkhead add yt-download-video </dev/null
	assert_out_contains "Already linked"
	assert_status 0 bulkhead rm yt-download-video </dev/null
	assert_no_link yt-download-video
}

# An install made before 2.3.0, when the core wrappers were in bin/: its links point at
# bin/<name>, which no longer exists. The first command that lists or changes links
# repoints them at wrappers/<name>, keeping each link's name.
test_links_into_the_old_core_bin_are_relinked() {
	ln -s "${REPO_DIR}/bin/gpg" "${BIN}/gpg"
	ln -s "${REPO_DIR}/bin/gpg" "${BIN}/gpg-work"

	assert_status 0 bulkhead ls
	assert_out_contains "Relinked: ${BIN}/gpg -> ${REPO_DIR}/wrappers/gpg"
	assert_link gpg "${REPO_DIR}/wrappers/gpg"
	assert_link gpg-work "${REPO_DIR}/wrappers/gpg"
	assert_link bulkhead "${REPO_DIR}/bin/bulkhead"

	assert_status 0 bulkhead ls
	case "${OUT}" in *Relinked*) fail "a second run relinked again: ${OUT}" ;; esac
}

# `home` runs on every wrapper call and its output is the clone root, so it repairs
# nothing and prints nothing else.
test_home_leaves_old_links_alone() {
	ln -s "${REPO_DIR}/bin/gpg" "${BIN}/gpg"
	assert_status 0 bulkhead home
	[ "${OUT}" = "${REPO_DIR}" ] || fail "home printed: ${OUT}"
	assert_link gpg "${REPO_DIR}/bin/gpg"
}

# Only a link whose wrapper exists at the new place is repointed. One to a wrapper that
# is gone altogether stays as it was, and `rm` can still remove it.
test_old_link_with_no_new_home_is_left_and_removable() {
	ln -s "${REPO_DIR}/bin/no-such-wrapper" "${BIN}/gone"
	ln -s "${SANDBOX}/elsewhere/bin/gpg" "${BIN}/other"

	assert_status 0 bulkhead ls
	assert_link gone "${REPO_DIR}/bin/no-such-wrapper"
	assert_link other "${SANDBOX}/elsewhere/bin/gpg"
	assert_status 0 bulkhead rm gone </dev/null
	assert_no_link gone
	assert_status 1 bulkhead rm other </dev/null
	assert_link other "${SANDBOX}/elsewhere/bin/gpg"
}

# A source that moves its wrappers from bin/ to wrappers/: after the pull, the links
# into its bin/ are repointed the same way.
test_links_into_a_source_that_moved_to_wrappers_are_relinked() {
	local repo clone
	repo="${SANDBOX}/personal-repo"
	clone="$(documented_sources_dir)/personal"

	mkdir -p "${repo}/bin"
	printf 'requires=%s\n' "$(current_requires)" > "${repo}/bulkhead-source"
	printf '#!/bin/bash\necho tool\n' > "${repo}/bin/tool"
	chmod +x "${repo}/bin/tool"
	git -C "${repo}" init -q
	git -C "${repo}" add -A
	git -C "${repo}" -c user.name=test -c user.email=test@example.invalid commit -qm fixture
	bulkhead source add personal "${repo}" >/dev/null
	assert_status 0 bulkhead add tool </dev/null
	assert_link tool "${clone}/bin/tool"

	git -C "${repo}" mv bin wrappers
	git -C "${repo}" -c user.name=test -c user.email=test@example.invalid commit -qm move
	git -C "${clone}" pull -q --ff-only

	assert_status 0 bulkhead ls
	assert_link tool "${clone}/wrappers/tool"
	assert_out_contains "$(printf 'tool\tpersonal/tool')"
	assert_status 0 bulkhead rm tool </dev/null
	assert_no_link tool
}

# A source with both folders: wrappers/ is the one used, and bin/ is ignored.
test_source_with_both_folders_uses_wrappers() {
	local repo
	repo="${SANDBOX}/both-repo"
	mkdir -p "${repo}/bin" "${repo}/wrappers"
	printf 'requires=%s\n' "$(current_requires)" > "${repo}/bulkhead-source"
	printf '#!/bin/bash\necho new\n' > "${repo}/wrappers/new-tool"
	printf '#!/bin/bash\necho old\n' > "${repo}/bin/old-tool"
	chmod +x "${repo}/wrappers/new-tool" "${repo}/bin/old-tool"
	git -C "${repo}" init -q
	git -C "${repo}" add -A
	git -C "${repo}" -c user.name=test -c user.email=test@example.invalid commit -qm fixture
	bulkhead source add both "${repo}" >/dev/null

	assert_status 0 bulkhead add new-tool </dev/null
	assert_link new-tool "$(documented_sources_dir)/both/wrappers/new-tool"
	assert_status 1 bulkhead add old-tool </dev/null
}

# A repository with neither folder isn't a source, and its clone is deleted again.
test_source_with_neither_folder_is_refused() {
	local repo
	repo="${SANDBOX}/empty-repo"
	mkdir -p "${repo}"
	printf 'requires=%s\n' "$(current_requires)" > "${repo}/bulkhead-source"
	git -C "${repo}" init -q
	git -C "${repo}" add -A
	git -C "${repo}" -c user.name=test -c user.email=test@example.invalid commit -qm fixture

	assert_status 1 bulkhead source add empty "${repo}"
	assert_out_contains "has no wrappers/ directory"
	[ ! -e "$(documented_sources_dir)/empty" ] || fail "the refused clone was kept"
}

run_tests
