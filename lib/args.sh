# bulkhead — wrapper argument parsing: the `update`-style command, the `--` separator
# and the `--bulkhead-env` run option.
#
# Pure string handling on top of core.sh. Every wrapper that takes a command of its own
# parses it the same way through args_parse, so `--` behaves identically everywhere.

# Part of bulkhead's shared library; loaded by lib/common.sh. Source-only — this file
# defines functions and variables and executes nothing.
if [ -n "${_BULKHEAD_ARGS_SH:-}" ]; then return 0; fi
_BULKHEAD_ARGS_SH=1

# Resolve this part's own directory so it can pull in what it depends on, making it
# sourceable on its own (handy for testing a layer in isolation). $0 is the wrapper,
# not this file, so BASH_SOURCE is the only reliable handle.
: "${BULKHEAD_LIB_DIR:=$(cd -P "$(dirname "${BASH_SOURCE[0]}")" && pwd)}"
. "${BULKHEAD_LIB_DIR}/core.sh"

# Splits a wrapper's arguments into its own command and the arguments to forward into
# the container:
#   args_parse update "$@"
# The first parameter is the one wrapper-level command this script recognises; the rest
# are the wrapper's own "$@". Reports through two globals, so nothing is consumed twice:
#   - ARGS_COMMAND: the command if it was given, empty otherwise.
#   - FORWARD_ARGS: an array of everything else, in order, for the container.
# The rules are identical for every wrapper:
#   * The command counts only as a bare word BEFORE the first `--`.
#   * `--` ends wrapper-level parsing and is consumed. Everything after it is forwarded
#     verbatim, so `yt-dlp -- update` passes the word `update` to yt-dlp itself.
#   * Anything unrecognised is forwarded untouched, so tool flags pass straight through.
# The command is matched by exact string comparison, never as a shell pattern, so an
# argument like `*` can never be mistaken for it. Repeating the command is a usage error
# rather than a silent no-op. Callers act on ARGS_COMMAND and decide their own exit
# status; args_parse never runs the command itself.
args_parse() {
	_args_scan plain "$@"
}

# Does what args_parse does and also takes the wrapper-level run options, so the user
# can pass environment variables into the container:
#   args_parse_run update "$@"
#   container run ${tty_flag} --init --rm "${ARGS_RUN_OPTS[@]}" …
# Before the first `--`, `--bulkhead-env <NAME>=<value>` sets a variable and
# `--bulkhead-env <NAME>` passes on the one in the wrapper's environment. The flag is
# repeated for each variable. Reports through a third global:
#   - ARGS_RUN_OPTS: an array of `container run` flags, `-e <NAME>[=<value>]` for each
#     flag given, in order. An inherited variable is passed by name alone, so its value
#     never shows in a process list.
# A wrapper that sets variables of its own on its run line names them first, as
# ARGS_ENV_RESERVED=(HOME …), and the user is refused those: they are what makes the
# wrapper's mounts work, and what `container` does with a name given twice is unknown.
# Usage errors exit 1: a flag with no name after it, a name that isn't a valid variable
# name, a reserved name, an inherited name that isn't in the environment, and any other
# argument starting with `--bulkhead-`, which is kept for options added later.
args_parse_run() {
	_args_scan run "$@"
}

# The scanner behind args_parse and args_parse_run:
#   _args_scan <plain|run> <command> [<arg>…]
# Sets ARGS_COMMAND and FORWARD_ARGS, and in `run` mode ARGS_RUN_OPTS too. In `plain`
# mode a `--bulkhead-…` argument is forwarded like any other, as args_parse always did.
# Internal: the two public parsers must agree on the command and on `--`.
_args_scan() {
	local mode command arg scanning want_env
	mode="$1"
	if [ -z "$2" ]; then
		log_error "args_parse: no command name given."
		exit 1
	fi
	command="$2"
	shift 2

	ARGS_COMMAND=""
	FORWARD_ARGS=()
	[ "${mode}" != run ] || ARGS_RUN_OPTS=()
	scanning=true
	want_env=false

	for arg in "$@"; do
		if [ "${want_env}" = true ]; then
			if [ "${arg}" = "--" ]; then
				break
			fi
			_args_take_env "${arg}"
			want_env=false
			continue
		fi
		if [ "${scanning}" = true ]; then
			if [ "${arg}" = "--" ]; then
				scanning=false
				continue
			fi
			if [ "${arg}" = "${command}" ]; then
				if [ -n "${ARGS_COMMAND}" ]; then
					log_error "'${command}' was given twice; pass it once, or after \`--\` to send it to the tool."
					exit 1
				fi
				ARGS_COMMAND="${arg}"
				continue
			fi
			if [ "${mode}" = run ]; then
				case "${arg}" in
					--bulkhead-env)
						want_env=true
						continue
						;;
					--bulkhead-env=*)
						log_error "Write \`--bulkhead-env ${arg#--bulkhead-env=}\` as two arguments, without the first \`=\`."
						exit 1
						;;
					--bulkhead-*)
						log_error "Unknown option '${arg}'; pass it after \`--\` to send it to the tool."
						exit 1
						;;
				esac
			fi
		fi
		FORWARD_ARGS+=("${arg}")
	done

	if [ "${want_env}" = true ]; then
		log_error "--bulkhead-env needs a variable after it, as <NAME> or <NAME>=<value>."
		exit 1
	fi
}

# Checks one `--bulkhead-env` value, <NAME> or <NAME>=<value>, and appends its
# `-e` flag to ARGS_RUN_OPTS. Exits 1 on a name that is invalid, reserved by the
# wrapper (ARGS_ENV_RESERVED), or given alone while not in the environment. The
# environment is asked through printenv, because a plain shell variable of the wrapper
# (IMAGE, say) is set but would not reach `container`.
# Internal: only _args_scan calls it, in the middle of a scan.
_args_take_env() {
	local spec name reserved valid
	spec="$1"
	name="${spec%%=*}"
	valid='^[A-Za-z_][A-Za-z0-9_]*$'

	if ! [[ "${name}" =~ ${valid} ]]; then
		log_error "--bulkhead-env: '${name}' is not a valid variable name."
		exit 1
	fi
	for reserved in "${ARGS_ENV_RESERVED[@]}"; do
		if [ "${name}" = "${reserved}" ]; then
			log_error "--bulkhead-env: ${name} is set by the ${0##*/} wrapper and can't be changed."
			exit 1
		fi
	done
	if [ "${spec}" = "${name}" ] && ! printenv "${name}" > /dev/null 2>&1; then
		log_error "--bulkhead-env: ${name} is not set in your environment; export it, or give a value as ${name}=<value>."
		exit 1
	fi
	ARGS_RUN_OPTS+=(-e "${spec}")
}
