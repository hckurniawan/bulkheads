# bulkhead — shell completion: the shims that `bulkhead completion <shell>` prints.
#
# A manager-only part: the leading `_` in the file name means lib/common.sh never loads
# it, and only bin/bulkhead sources it, so wrappers never see these functions. It calls
# neither `container` nor curl.
#
# Each shim is a few lines. It hands the words typed so far to `bulkhead __complete`,
# which prints every candidate for that position, and lets the shell match them against
# the word under the cursor. Everything about commands, wrappers, links and sources
# stays in bin/bulkhead, so a new command never needs a shim change, and the candidates
# follow whatever is linked or registered at the moment Tab is pressed.

# Part of bulkhead's manager. Source-only — this file defines functions and variables and
# executes nothing.
if [ -n "${_BULKHEAD_COMPLETION_SH:-}" ]; then return 0; fi
_BULKHEAD_COMPLETION_SH=1

# Prints the completion shim for bash or zsh. Returns 1, printing nothing, for any other
# shell, so the caller can report it. The heredocs are quoted: the shims are emitted
# verbatim and expand nothing here.
# Internal: not part of the public API, so sources must not call it (see AGENTS.md).
_completion_script() {
	case "$1" in
		bash)
			# COMP_WORDS[0] is `bulkhead`; the slice is every word after it up to and
			# including the one under the cursor, which bash sets to "" when empty.
			cat <<'SHIM'
# bulkhead completion for bash. Load it with: eval "$(bulkhead completion bash)"
_bulkhead_complete() {
	local cur candidates
	cur="${COMP_WORDS[COMP_CWORD]}"
	candidates="$(bulkhead __complete "${COMP_WORDS[@]:1:COMP_CWORD}" 2>/dev/null)"
	COMPREPLY=($(compgen -W "${candidates}" -- "${cur}"))
}
complete -F _bulkhead_complete bulkhead
SHIM
			;;
		zsh)
			# words[1] is `bulkhead` and words[CURRENT] the word under the cursor; the
			# (@) keeps an empty current word as its own argument. (f) splits the output
			# on newlines, and compadd matches the candidates against the current word.
			cat <<'SHIM'
# bulkhead completion for zsh. Load it with: eval "$(bulkhead completion zsh)"
# It needs zsh's completion system, so `autoload -Uz compinit && compinit` must run first.
_bulkhead() {
	local -a candidates
	candidates=(${(f)"$(bulkhead __complete "${(@)words[2,CURRENT]}" 2>/dev/null)"})
	compadd -a candidates
}
compdef _bulkhead bulkhead
SHIM
			;;
		*)
			return 1
			;;
	esac
}
