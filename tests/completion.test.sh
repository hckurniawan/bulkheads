#!/bin/bash
# Tests for `bulkhead ls`, the `__complete` back end behind tab completion, and the
# shims `bulkhead completion <shell>` prints.
set -e

. "$(cd -P "$(dirname "$0")" && pwd)/lib.sh"

# Builds a git repository holding stub wrappers with the given names and registers it
# as source <name>, for testing name clashes with core wrappers.
source_with() {
	local name repo wrapper
	name="$1"
	shift
	repo="${SANDBOX}/${name}-repo"
	mkdir -p "${repo}/bin"
	printf 'requires=%s\n' "$(current_requires)" > "${repo}/bulkhead-source"
	for wrapper in "$@"; do
		_stub "${repo}" "${wrapper}" ""
	done
	git -C "${repo}" init -q
	git -C "${repo}" add -A
	git -C "${repo}" -c user.name=test -c user.email=test@example.invalid commit -qm fixture
	bulkhead source add "${name}" "${repo}" >/dev/null
}

# Asserts that OUT has exactly these lines, in this order.
assert_out_is() {
	[ "${OUT}" = "$1" ] || fail "output differs; expected:
$1
got:
${OUT}"
}

# --- bulkhead ls -------------------------------------------------------------------

test_ls_with_nothing_linked_says_so() {
	assert_status 0 bulkhead ls
	assert_out_contains "No wrappers linked"
	assert_out_contains "bulkhead add <name>"
}

test_ls_lists_links_with_their_origin() {
	bulkhead add gpg >/dev/null
	bulkhead add gpg gpg-work >/dev/null
	fixture_source fx
	bulkhead add c -y >/dev/null
	assert_status 0 bulkhead ls
	assert_out_is "c	fx/c
gpg	core/gpg
gpg-work	core/gpg"
}

test_ls_skips_what_bulkhead_did_not_link() {
	bulkhead add gpg >/dev/null
	touch "${BIN}/stray"
	ln -s /usr/bin/true "${BIN}/elsewhere"
	ln -s "${REPO_DIR}/lib/core.sh" "${BIN}/into-lib"
	assert_status 0 bulkhead ls
	assert_out_is "gpg	core/gpg"
}

test_ls_never_lists_the_manager() {
	ln -s "${REPO_DIR}/bin/bulkhead" "${BIN}/bh"
	assert_status 0 bulkhead ls
	assert_out_contains "No wrappers linked"
}

test_ls_all_lists_every_wrapper_and_its_links() {
	bulkhead add gpg gpg-work >/dev/null
	bulkhead add gpg >/dev/null
	fixture_source fx
	assert_status 0 bulkhead ls -a
	assert_out_contains "gpg	gpg gpg-work"
	assert_out_contains "terraform	-"
	assert_out_contains "a	-"
	assert_status 0 bulkhead ls --all
	assert_out_contains "gpg	gpg gpg-work"
}

test_ls_all_qualifies_a_name_found_in_two_places() {
	source_with mine gpg tree
	assert_status 0 bulkhead ls -a
	assert_out_contains "core/gpg	-"
	assert_out_contains "mine/gpg	-"
	assert_out_contains "tree	-"
	case "${OUT}" in
		*"mine/tree"*) fail "unique name was qualified; output:
${OUT}" ;;
	esac
}

test_ls_rejects_an_unknown_flag() {
	assert_status 1 bulkhead ls -x
	assert_out_contains "Usage: bulkhead ls [-a]"
}

# --- bulkhead __complete -----------------------------------------------------------

test_complete_first_word_lists_the_commands() {
	assert_status 0 bulkhead __complete ""
	assert_out_is "help
version
home
update
ls
add
rm
source
completion"
	assert_status 0 bulkhead __complete
	assert_out_contains "add"
}

test_complete_add_offers_what_add_accepts() {
	source_with mine gpg tree
	assert_status 0 bulkhead __complete add ""
	assert_out_contains "core/gpg"
	assert_out_contains "mine/gpg"
	assert_out_contains "tree"
	assert_out_contains "terraform"
	case "${OUT}" in
		*"	"*) fail "candidates carry a second column; output:
${OUT}" ;;
	esac
}

test_complete_add_offers_flags_only_after_a_dash() {
	assert_status 0 bulkhead __complete add ""
	case "${OUT}" in *"--yes"*) fail "flags offered before a dash was typed" ;; esac
	assert_status 0 bulkhead __complete add "-"
	assert_out_is "-y
--yes"
}

test_complete_add_alias_position_offers_nothing() {
	assert_status 0 bulkhead __complete add gpg ""
	assert_out_is ""
	assert_status 0 bulkhead __complete add -y gpg ""
	assert_out_is ""
}

test_complete_rm_offers_the_links() {
	bulkhead add gpg gpg-work >/dev/null
	bulkhead add gpg >/dev/null
	touch "${BIN}/stray"
	assert_status 0 bulkhead __complete rm ""
	assert_out_is "gpg
gpg-work"
	assert_status 0 bulkhead __complete rm --yes ""
	assert_out_is "gpg
gpg-work"
	assert_status 0 bulkhead __complete rm gpg ""
	assert_out_is ""
}

test_complete_source_offers_subcommands_then_sources() {
	fixture_source fx
	source_with mine tree
	assert_status 0 bulkhead __complete source ""
	assert_out_is "add
rm
ls"
	assert_status 0 bulkhead __complete source rm ""
	assert_out_is "fx
mine"
	assert_status 0 bulkhead __complete source add ""
	assert_out_is ""
	assert_status 0 bulkhead __complete source rm fx ""
	assert_out_is ""
}

test_complete_ls_and_completion_positions() {
	assert_status 0 bulkhead __complete ls ""
	assert_out_is ""
	assert_status 0 bulkhead __complete ls "-"
	assert_out_is "-a
--all"
	assert_status 0 bulkhead __complete completion ""
	assert_out_is "bash
zsh"
	assert_status 0 bulkhead __complete completion zsh ""
	assert_out_is ""
}

test_complete_unknown_or_bare_commands_offer_nothing() {
	assert_status 0 bulkhead __complete update ""
	assert_out_is ""
	assert_status 0 bulkhead __complete nosuch ""
	assert_out_is ""
}

test_complete_is_not_in_help() {
	assert_status 0 bulkhead help
	case "${OUT}" in *"__complete"*) fail "help lists __complete" ;; esac
	assert_out_contains "bulkhead ls [-a]"
	assert_out_contains "bulkhead completion [bash|zsh]"
}

# --- bulkhead completion -----------------------------------------------------------

test_completion_needs_a_known_shell() {
	assert_status 1 bulkhead completion fish
	assert_out_contains "no completion for 'fish'"
	assert_status 1 env SHELL=/usr/bin/fish bulkhead completion
	assert_out_contains "no completion for your shell 'fish'"
}

# With no shell it prints the profile line for $SHELL and where it goes, writing nothing.
test_completion_alone_prints_the_profile_line() {
	assert_status 0 env SHELL=/bin/zsh ZDOTDIR= bulkhead completion
	assert_out_is '# bulkhead tab completion: add to ~/.zshrc, after compinit, then open a new shell.
eval "$(bulkhead completion zsh)"'
	assert_status 0 env SHELL=/bin/zsh ZDOTDIR="${HOME}/zdot" bulkhead completion
	assert_out_contains "add to ~/zdot/.zshrc,"
	assert_status 0 env SHELL=/bin/bash bulkhead completion
	assert_out_is '# bulkhead tab completion: add to ~/.bash_profile, then open a new shell.
eval "$(bulkhead completion bash)"'
	[ ! -e "${HOME}/.zshrc" ] && [ ! -e "${HOME}/.bash_profile" ] || fail "a profile was written"
}

# The printed lines are valid shell, so evaluating them loads the shim.
test_completion_alone_is_evaluable() {
	eval "$(SHELL=/bin/bash bulkhead completion)"
	complete -p bulkhead >/dev/null || fail "evaluating the printed lines didn't load the shim"
}

test_completion_bash_shim_completes_through_the_manager() {
	local shim
	bulkhead add gpg gpg-work >/dev/null
	bulkhead add gpg >/dev/null
	shim="${SANDBOX}/shim.bash"
	bulkhead completion bash > "${shim}"
	bash -n "${shim}" || fail "bash shim has a syntax error"
	# Drive the shim's function as bash would for `bulkhead rm gpg-<Tab>`: only the
	# candidates matching the typed prefix come back.
	assert_status 0 bash -c '
		. "$1"
		COMP_WORDS=(bulkhead rm gpg-)
		COMP_CWORD=2
		_bulkhead_complete
		printf "%s\n" "${COMPREPLY[@]}"
	' bash "${shim}"
	assert_out_is "gpg-work"
	# And for `bulkhead <Tab>` with nothing typed yet.
	assert_status 0 bash -c '
		. "$1"
		COMP_WORDS=(bulkhead "")
		COMP_CWORD=1
		_bulkhead_complete
		printf "%s\n" "${COMPREPLY[@]}"
	' bash "${shim}"
	assert_out_contains "add"
	assert_out_contains "completion"
}

test_completion_zsh_shim_parses() {
	command -v zsh >/dev/null 2>&1 || skip "zsh not installed"
	assert_status 0 bulkhead completion zsh
	printf '%s\n' "${OUT}" | zsh -n || fail "zsh shim has a syntax error"
	assert_out_contains "compdef _bulkhead bulkhead"
}

# help splits core wrappers into installed links and the rest, then lists each source.
test_help_splits_installed_and_available() {
	fixture_source fx
	assert_status 0 bulkhead add -y gpg
	assert_status 0 bulkhead add -y terraform tf
	assert_status 0 bulkhead add -y fx/c
	assert_status 0 bulkhead help
	local installed available source_section
	installed="${OUT#*Installed wrappers:}"
	installed="${installed%%Available wrappers:*}"
	available="${OUT#*Available wrappers:}"
	[ "${installed}" = "
  c -> fx/c
  gpg
  tf -> core/terraform

" ] || fail "installed section: ${installed}"
	source_section="${available#*From source fx:}"
	available="${available%%From source fx:*}"
	OUT="${available}"
	assert_out_contains "  claude"
	case "${available}" in
		*"  gpg"* | *"  terraform"*) fail "installed wrapper listed as available: ${available}" ;;
	esac
	# The source's section lists everything it holds, linked or not.
	OUT="${source_section}"
	assert_out_contains "  fx/a"
	assert_out_contains "  fx/c"
}

# With nothing linked, the installed section says so.
test_help_installed_none() {
	assert_status 0 bulkhead help
	assert_out_contains "Installed wrappers:
  (none)

Available wrappers:
  claude"
}

run_tests
