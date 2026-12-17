# AGENTS.md

Guidance for AI coding agents working in this repository. README.md and the user guides in `docs/` are the user-facing documentation; this file holds the rules, the reasons behind them, and the implementation details. A fact about one wrapper lives in that wrapper's comments, not here.

## Overview

`bulkhead` is a set of Bash wrapper scripts in `wrappers/`, with their manager in `bin/`. Each one runs a developer CLI tool in a disposable container using Apple's `container` CLI (Apple silicon, macOS 26+). **Docker is not used anywhere.** `container` is the only engine and there is no fallback. There is no build or package step: the `Makefile` only has `help` (the default, listing the targets from their `## ` comments), and `test` and `install`, which call `tests/run` and `install.sh`. Each file in `wrappers/` and `bin/` is an independent executable.

- `bin/bulkhead`: the manager. It symlinks wrappers from the clone, or from a registered source, into `~/.local/bin`, and `bulkhead home` prints the clone root.
- `wrappers/<tool>`: the wrappers. `bin/` holds only the manager, so its link never moves when wrappers do. They find the shared library through `bulkhead home`, so `bulkhead` must be on `PATH`. This is a hard requirement with no local fallback.
- `lib/common.sh`: a loader that sources five layered parts (see [The shared library](#the-shared-library)), then checks a source wrapper's compatibility.
- `lib/_deps.sh`, `lib/_completion.sh`: manager-only parts, sourced only by `bin/bulkhead`. The first reads wrappers' `# bulkhead-needs:` headers; the second holds the shell completion shims.
- `docs/api.md`: the public API reference for wrapper authors (see [Versioning and the public API](#versioning-and-the-public-api)).
- `docs/sources.md`, `docs/images.md`, `docs/gpg.md`: user guides the README links to, for adding sources, how images are rebuilt, and git-secret's keyrings.
- `tests/`: the test suite (see [Tests](#tests)).
- **Sources**: child git repositories of extra wrappers, kept out of this repository (see [Sources](#sources)). This repository owns all the machinery; a source holds only wrappers and a manifest.
- `install.sh`: a standalone bootstrap installer.

**Name.** The project was `docklet` before 2.0.0. Don't reintroduce the name, and don't add code that reads, migrates or cleans up its data, images or link.

## Conventions

- `set -e`, tabs, a `main` function invoked as `main "$@"`, and distinct units split into functions, each with a short comment above it.
- **Shared functions are named group first**, as `<group>_<verb>[_<object>]`: `container_require`, not `require_container`. The prefix names the owning file: `container_` → engine, `image_`, `registry_`, `args_`, `deps_` → `_deps.sh`, and `log_`, `bulkhead_` and `semver_` → core. `data_dir` is a plain accessor. Wrapper-local functions (`main`, `build`, `resolve_default_opts`) take no prefix.
- **Internal lib functions start with `_`**, as `_<group>_<verb>…` (`_image_exists`), so a call site shows that it's internal. Each also keeps an `# Internal:` line as the last line of its header comment, which says why. A lib function without the `_` is public and must be documented in `docs/api.md`.
- **Declare working variables with a bare `local a b c` line**, separate from any assignment. The lib reports through globals, so an undeclared variable can clobber a caller's. `local x="$(cmd)"` also masks `cmd`'s exit status, which the offline paths depend on.
- macOS on Apple silicon only: Bash and BSD userland, with no GNU-only flags and no Linux code paths.
- Shared helpers and paths live in `lib/`; never redefine them in a wrapper.
- **All image operations go through `image_*`.** `container image inspect` and `container image rm` appear only in `_image_exists` and `_image_remove`. The lib owns `image_build` and `image_update`, and a wrapper must not define either.
- **Never call `docker`.**
  - `container_require` gates every run. It starts the service itself through `_container_start_system`, and only a missing CLI or a service that won't come up is fatal.
  - When stdin isn't a terminal, the start passes `--enable-kernel-install`, because the first-start kernel prompt can't be answered there.
  - The build cache lives in the builder container, and there is no `builder prune`. `container_builder_reset` (`builder delete --force`) clears the cache.
- `container` command groups are singular (`container image ls`). An unknown subcommand reports a *service* error, so check the spelling before restarting anything.

## The wrapper pattern

Every wrapper mounts the working directory read-write and makes it the container's working directory with `-w`. A wrapper with a `DATA_DIR` mounts that too; one without keeps nothing between runs. `wrappers/claude` is the reference for the build pattern and `wrappers/terraform` for the official-image pattern.

The functions below are specified in [`docs/api.md`](docs/api.md): arguments, return values, what they report and when they exit. This section only says how a wrapper fits them together, and why.

1. **Preamble.** Start with these two lines:
   ```sh
   BULKHEAD_HOME="$(bulkhead home)" || { echo "bulkhead not found on PATH; install bulkhead first" >&2; exit 1; }
   . "${BULKHEAD_HOME}/lib/common.sh"
   ```
   The `||` keeps it `set -e`-safe. Always source `lib/common.sh`, never a single part, so the whole API is available and the layout can change without touching the wrappers.

   **Dependencies.** A wrapper that is incomplete unless another wrapper is linked too declares it with a `# bulkhead-needs: <name>…` line in its leading comment block (the comment lines before the first non-comment line). Name resolution is in [`docs/api.md`](docs/api.md#wrapper-headers); what `add` and `rm` do with it is under [Manager and installer](#manager-and-installer). Declare a need only when the user can't work without the other wrapper's link. Running another wrapper by its path, or using its data, doesn't on its own make it a need.

2. **Variables.** Set `IMAGE`. If the tool keeps state, also set `DATA_DIR="$(data_dir)"`. Keep it based on the invoked name, never on the resolved path, so an alias symlink gets its own isolated state. Pass a name to `data_dir` only to use another wrapper's data.

3. **Decide whether to build** with exactly one `image_needs_build` line, never a hand-rolled check. Pick the policy by what drifts: fully pinned gets `missing`, a pinned base that installs "latest" gets `age`, a moving base tag gets `base`. The user-facing summary is [`docs/images.md`](docs/images.md). Two details the API reference doesn't give:
   - The script check (`_image_script_newer`) is what makes a Dockerfile change arriving through `bulkhead update` take effect on the next run. `stat -L -f %m "$0"` follows the `~/.local/bin` symlink to the clone file. With no `built` stamp there is nothing to compare, so official-image wrappers are never affected. The policy's own check runs first, so a moved base is still reported as `base`.
   - Under `base`, the check time is recorded even when Docker Hub is unreachable, so an outage can't make every run call Docker Hub.

4. **Build.** The wrapper's builder is named `build` and always builds; the decision belongs to `image_needs_build`. It pipes the Dockerfile to `image_build` as an inline heredoc. There are no Dockerfiles on disk. Why `image_build` passes what it does to `container build`:
   - `-t`, since an untagged image gets a UUID name.
   - An empty build context, since nothing is `COPY`d from the host and `container` syncs the context into the builder VM.
   - The Dockerfile by path. `-f -` (stdin) only landed upstream on 2025-11-18 ([apple/container#827](https://github.com/apple/container/pull/827)), after the installed version, so the heredoc is spooled to a temporary file.

5. **Wrapper commands and run options.** A wrapper parses its arguments with `args_parse_run`, never by hand, and implements its own command (today only `update`) with `image_update`. Neither exits on the wrapper's behalf; the wrapper owns its exit status.
   - `args_parse_run` also takes the user's run options, today only `--bulkhead-env`, and reports them as `ARGS_RUN_OPTS`. The flag is namespaced so it can't clash with a tool's own, and the whole `--bulkhead-` prefix is refused when unknown, so an option added later never changes what an existing command line means.
   - **A wrapper that passes `-e NAME=…` itself lists `NAME` in `ARGS_ENV_RESERVED`** before the call, and the user is refused those names. They are what makes the wrapper's mounts work, and what `container run` does with a name given twice hasn't been checked. The lint test compares the list with the run line.
   - `args_parse` is the same parser without run options. It stays for sources written before 2.2.0; changing what it forwards would have been a breaking change.

6. **Run.**
   - `mkdir -p` each mount source first.
   - Then run `container run ${tty_flag} --init --rm "${ARGS_RUN_OPTS[@]}"` with the mounts, passing `"${FORWARD_ARGS[@]}"` to the entrypoint.
   - **`${tty_flag}`, `--init`, `--rm` and `"${ARGS_RUN_OPTS[@]}"` are required on every `container run`, on that line**, and the lint test checks each one. `--rm` removes the container when it exits, so nothing but the mounts survives a run. `--init` runs a minimal init as PID 1, which passes signals such as Ctrl-C on to the tool and reaps exited child processes; without it, the tool is PID 1 and may ignore those signals. A wrapper that hands off to another wrapper instead of calling `container run` inherits that wrapper's flags.
   - Use `-i`, adding `-t` only when both stdin and stdout are terminals:
     ```sh
     tty_flag="-i"
     [ -t 0 ] && [ -t 1 ] && tty_flag="-it"
     ```
     A TTY turns output newlines into CRLF, so checking stdin alone would corrupt `tool args > out` typed at a terminal. A full-screen TUI needs no special case: at a terminal it gets `-it`.
   - **Never pass `--user`, and don't bake a non-root `USER` into an image.** This is a consistency rule: every wrapper runs as the image's default user, which is root for every image bulkhead builds. Files written by root in the container still come back owned by the macOS user. An official image that bakes in its own non-root user keeps it.
     - What's known about users and mounts (checked 2026-09-30): `container run` has `-u, --user <name|uid[:gid]>`, `--uid` and `--gid` ([command reference](https://github.com/apple/container/blob/main/docs/command-reference.md)). There's no UID/GID mapping for bind mounts; that's an open feature request, [apple/container#165](https://github.com/apple/container/issues/165), with no maintainer response. Apple doesn't document how mounted files' ownership appears inside the container, and `ls -ln` inside the guest hasn't been checked.
     - **Don't claim that a non-root user can't write to a mount.** Nothing documents that, and `yq`'s non-root image writes to the mount with `yq -i`.

## Choosing an image

- **Prefer an official Docker Hub image** when the tool publishes one. Run it directly, with no Dockerfile, since `container run` pulls it when it's missing.
- **Pin a `major.minor` tag**, never `:latest`. Docker Hub moves that tag to each new patch release, so the pin tracks patches. A new minor or major is a hand edit; nothing adopts one automatically.
  - A wrapper whose name carries the pinned version (`<tool>-<major.minor>`) can be linked beside another version of the same tool. The name is then also the image slug and the data folder, so the two share nothing.
- **Track the tag with the `base` policy**, using the image as its own base:
  ```sh
  image_needs_build "${IMAGE}" base "${IMAGE}" && pull
  ```
  - `container run` never re-pulls a tag it already has, so a moved tag is detected by its Docker Hub digest. When it changed, `image_needs_build` removes the stale local copy and `container run` pulls the current one.
  - The wrapper's `pull` only calls `image_record_base "${IMAGE}" "${IMAGE}"`. There is nothing to build.
  - The wrapper's `update` is the usual `image_update "${IMAGE}" "…"`, which removes the image so the next run pulls it.
- **An official image on a registry other than Docker Hub** can't use `base`: `_registry_digest_changed` queries Docker Hub's tag API and nothing else, so every check would report `unreachable`. Pin the exact release instead and use the `missing` policy, so a new release is a hand edit, as with any other pin.
- **Use the build pattern only when necessary**: when there's no official image, when the tool installs through npm, pip, gem or an install script, or when significant post-install setup is needed. Name the image `bulkhead/<script-name>` so `IMAGE` matches the wrapper's filename.
- **Building from a source tarball:**
  - Pin a `<TOOL>_VERSION` and the tarball's `<TOOL>_SHA256`, and bump them together by hand. The build uses the `missing` policy.
  - Download the GitHub tag tarball (`…/archive/refs/tags/v${VERSION}.tar.gz`) into `/tmp` with Alpine's `wget`, and check it with `sha256sum -c -` before unpacking. The tarball unpacks to `<repo>-<version>/`, without the `v`, so build with `make -C "<repo>-${VERSION}"`.
  - Install build tools as `--virtual .build-deps` and `apk del` them in the same `RUN`, rather than using a second build stage. Install any runtime library the tool links against explicitly first, so removing the build tools doesn't remove it too.

## Wrapper exceptions

Every committed wrapper follows the rules above except as listed here. Add a row only for a departure from a rule, and never a pin, tag or path: the wrapper's comments hold those, and this file would drift. Everything else about a wrapper is in its comments.

| Wrapper | Departs from | Why |
|---|---|---|
| `yq` | The `major.minor` pin | The image publishes only `4` and full `4.x.y` tags, so the pin is the major and `base` adopts new minors as well as patches. A new major is still a hand edit. |
| `opencode` | `base` for an official image | The image is on `ghcr.io`, which the digest check can't query, so it pins an exact release under `missing`. |
| `sops` | `base` for an official image | The image is on `ghcr.io`, which the digest check can't query, so it pins an exact release under `missing`. |
| `git-secret` | No `container run`, no lib, no image of its own | It execs `wrappers/gpg` with `BULKHEAD_GPG_TOOL=git-secret`, so git-secret always runs the exact gpg the `gpg` wrapper runs, against a `gpg` keyring, and inherits `wrappers/gpg`'s run flags. It declares `# bulkhead-needs: gpg` because keys can only be imported and managed through the `gpg` wrapper. |
| `age-keygen` | No `container run`, no lib, no image of its own | It execs `wrappers/age` with `BULKHEAD_AGE_TOOL=age-keygen`, so it runs the age-keygen that Alpine's package installs next to age, and inherits `wrappers/age`'s run flags. |
| `gpg` | `data_dir` with no argument | It honours `BULKHEAD_GPG_KEYRING`, which `wrappers/git-secret` sets from the repository's `bulkhead.gpgKeyring` git config, so the repository picks the keyring rather than the wrapper's name ([`docs/gpg.md`](docs/gpg.md)). A named keyring must already exist; an empty one can't decrypt anything. The image also carries git-secret, pinned by version and SHA-256. |
| `unrar` | Upstream's tag tarball | It builds from a mirror of RARLAB's source, so a new release has to be tagged there first. |
| `claude` | A builder that persists across builds | It calls `container_builder_reset` before each build to drop the cache, which also throws away a builder started by hand with custom resources. |

## The shared library

`lib/common.sh` resolves its own directory with `cd -P`/`dirname`, as `bin/bulkhead` does (never `readlink -f`, which is GNU-only). It sources the parts in this order. The last two rows are the manager-only parts, which the loader never sources:

| Part | Holds | May use |
|---|---|---|
| `core.sh` | `BULKHEAD_VERSION`, `BULKHEAD_DATA_DIR` (`~/bulkhead-data`), `BULKHEAD_SYSTEM_DIR` (`…/.bulkhead`), `BULKHEAD_SOURCES_DIR` (`…/.bulkhead/sources`), `STALENESS_PERIOD` (1 day), `log_info`/`log_warn`/`log_error`, `data_dir`, `_semver_parse`, `_semver_num_cmp`, `_semver_compare`, `_bulkhead_version_satisfies`, `_bulkhead_source_requires`, `_bulkhead_source_wrappers_dir` | nothing |
| `args.sh` | `args_parse`, `args_parse_run`, `_args_scan`, `_args_take_env` | core |
| `engine.sh` | `container_require`, `_container_start_system`, `container_builder_reset`, `_container_build_context` | core |
| `registry.sh` | `_registry_digest_changed` | core |
| `image.sh` | `_image_exists`, `_image_remove`, `image_build`, `image_update`, `image_needs_build`, `image_record_base`, `_image_script_newer`, `_image_retire_previous`, `_image_slug`, `_image_stamp_path`, `_image_stamp_stale` | core, engine, registry |
| `_deps.sh` (manager-only) | `_deps_needs`, `_deps_resolve`, `_deps_is_linked`, `_deps_missing`, `_deps_dependents` and their helpers | core |
| `_completion.sh` (manager-only) | `_completion_script`, which prints the bash or zsh shim | nothing |

**Keep the layering intact.** The lint test enforces the first three rules.
- `registry.sh` never calls `container`. Docker Hub is the registry `container` pulls from, not the Docker engine, which is why this code survived the removal of Docker.
- `core.sh` and `_deps.sh` call neither `container` nor `curl`.
- The loader never lists a manager-only part.
- No part depends on a layer above it. That's why `image_build` lives in `image.sh`: it uses `_image_exists` and writes stamps.
- A new helper goes in the lowest layer that can hold it. Needing a higher layer means the helper belongs higher up; it's not a reason to relax the rule. A new part must be added to the loader's `for` list, unless it is manager-only.
- **A manager-only part is named `lib/_<part>.sh`.** It holds code that only `bin/bulkhead` needs, `bin/bulkhead` is the only thing that sources it, and wrappers never see its functions. All its functions are internal.
- Every part has a `_BULKHEAD_<PART>_SH` include guard and sources its own dependencies, so one layer can be loaded on its own. For example, `. lib/registry.sh` works with no `container` installed, for testing.
- Parts are source-only: they define functions and variables, never execute anything, and never `set -e`. Run-time setup such as `mkdir -p` goes inside functions.
- The loader, not a part, runs the source compatibility check after the parts load. It resolves `$0`'s symlink chain by hand; a wrapper whose real path is `${BULKHEAD_SOURCES_DIR}/<source>/wrappers/<x>`, or `…/<source>/bin/<x>`, exits unless the source's `requires` is satisfied. Core wrappers are never checked.

## Manager and installer

**`bin/bulkhead`** has these commands: `help`, `version`, `home`, `update`, `ls [-a]`, `add [-y] <name|source/name> [<alias>]`, `rm [-y] <name|alias>`, `source add|rm|ls` and `completion [bash|zsh]`, plus `__complete`, which only the completion shims call and `help` doesn't list. There is no `refresh`; a wrapper's own `update` forces a rebuild. It sources `lib/core.sh` (inert) for the version and the source helpers, `lib/_deps.sh` for dependencies and `lib/_completion.sh` for the shims.
- `update` is a plain `git pull` of the clone, then `git pull --ff-only` of each source, and leaves images alone. A source that fails to pull is a warning and a non-zero exit, and the rest still update. It ends by running `bulkhead source ls` in a fresh process, so the compatibility report uses the files just pulled.
- `add` links into the directory `bulkhead` was invoked from (normally `~/.local/bin`). It refuses to overwrite anything except an identical existing link.
  - A bare name is searched in the core `wrappers/` and every source's wrappers folder, and must match exactly once. On a clash it lists the qualified names (`core/<name>`, `<source>/<name>`), so a source can never shadow a core wrapper.
  - It refuses a wrapper from a source that is incompatible or has no valid manifest.
  - **Dependencies.** It reads the wrapper's `# bulkhead-needs:` names, transitively, and works like a package manager:
    - **Preflight first, with no changes.** Every need must resolve, its source must be compatible, and each missing need's own name must be free in the bin dir. If any check fails, `add` stops with an error and links nothing.
    - Any link to a needed wrapper meets the need, including an alias. Needs that are already met are still walked, so a missing need further down is found too, and adding an already-linked wrapper repairs it.
    - Missing needs are listed and confirmed with `Add them? [Y/n]`, then linked deepest first, before the wrapper itself. If a link fails, the links made by that run are removed.
- `help` (also the default with no command) ends with the wrapper lists: "Installed wrappers", the links in the invoked bin dir, shown as `<link> -> <origin>` for an alias or a source's wrapper; "Available wrappers", the core wrappers not linked yet; then a "From source `<name>`" section per source, always shown, with every wrapper the source holds, linked or not. A usable source's heading says nothing more; one that can't be used says why, as "(requires bulkhead X.Y, this is A.B.C)" or "(has no valid bulkhead-source manifest)". `add` and `source add` refuse with the same words, and `source ls` shows them in its status column, or `ok`.
- `ls` lists the wrapper links in the invoked bin dir as `<link>\t<origin>`, the origin being `core/<name>` or `<source>/<name>`. `ls -a` lists every wrapper `add` accepts as `<spec>\t<links>`: the bare name where it's unique, otherwise the qualified name `add` then requires, and the link names it's linked under or `-`. Both are tab-separated so completion and scripts can `cut` a column. `_link_origin` is the one test for what counts as a wrapper link, shared by `ls` and `rm`, and it rejects the manager's own link.
- `rm` removes only a symlink that points into the clone's `wrappers/` or exactly into a source's `<source>/wrappers/<name>`, and never touches data or images. The places wrappers were kept before 2.3.0, the clone's `bin/<name>` and a source's `bin/<name>`, count too, so a link to a wrapper that no longer exists can still be removed.
  - **Dependents.** The links whose wrapper would be left with a need unmet, transitively, are listed and confirmed with `Continue? [y/N]`, then removed first, most dependent first. A need still met by another link, such as removing an alias while `gpg` stays, affects nothing.
- **Relinking.** Wrappers lived in `bin/` before 2.3.0, and every link is an absolute path, so a link made then dangles once its wrapper has moved. `_relink_moved` repoints such links, and runs at the start of every command except `home`, `version`, `completion` and `__complete`, which only print; wrappers call `home` on every run.
  - It touches only a link in the invoked bin dir whose target is gone, and only when the same wrapper is at the new place: the clone's `bin/<name>` becomes `wrappers/<name>`, and a source's `bin/<name>` becomes its `wrappers/<name>`. The link keeps its name, so an alias keeps its data.
  - It reports each `Relinked:` line on stderr, so `ls`'s output stays clean for scripts.
  - **`bin/bulkhead` must never move.** The manager's link is the one nothing can repair, and every wrapper's preamble depends on it.
- **Confirmation.** `-y`/`--yes`, anywhere among `add`'s or `rm`'s arguments, answers yes. Without it, a question asked when stdin isn't a terminal is an error that suggests `-y`, and nothing is changed.
- **Completion.** `completion <bash|zsh>` prints a shim of a few lines from `lib/_completion.sh`, which the user loads with `eval "$(bulkhead completion zsh)"` in their profile (after `compinit` in zsh, which defines `compdef`). The shim passes the words typed after `bulkhead`, the last being the word under the cursor, to `bulkhead __complete`, which prints every candidate for that position and leaves prefix matching to the shell. So all knowledge of commands, wrappers, links and sources stays in `bin/bulkhead`, the candidates are read at the moment Tab is pressed, and the shims never change when a command does. `__complete` never fails, offers `-y`/`-a` only once the word starts with `-`, and offers nothing for free-text positions such as `add`'s alias. `completion` with no shell prints that line for the shell in `$SHELL`, under a comment naming the profile it goes in (`${ZDOTDIR:-~}/.zshrc` or `~/.bash_profile`); its output is valid shell, so it can be pasted or even evaluated. **Nothing in bulkhead ever edits a shell profile**: it isn't bulkhead's file, the right file can't be picked reliably, and an edit would need an undo. The wrappers' own `update` is deliberately not completed: a completion registered for a tool's name would replace the tool's own.
- `source add <name> <git-url>` clones into `${BULKHEAD_SOURCES_DIR}/<name>`. The name follows `data_dir`'s rule, and `core` is reserved. A clone without `wrappers/` (or `bin/`), without a valid manifest, or needing another version is deleted again; nothing else is ever deleted by `add`.
- `source rm <name>` refuses while links in the invoked bin dir still point anywhere into the source's clone, while the clone has uncommitted changes, and while it has commits its upstream doesn't.

**`install.sh`** is standalone. It runs before the clone exists, so it has its own log helpers and can't source `lib/`.
- It checks for `bash`, `git` and `container` (without starting the service).
- It requires `container` to be at least `CONTAINER_MIN_VERSION` (1.7.1). It takes the first `X.Y[.Z]` in `container --version`'s output and compares major, minor and patch, counting a missing patch as 0. It stops, printing the raw output, if the command fails or no version number is found. Only the installer checks the version; wrappers don't.
- It creates `~/.local/{share,bin}` and symlinks `bin/bulkhead` into `~/.local/bin`.
- It prints a `PATH` hint when `~/.local/bin` isn't on `PATH`.

Where the clone lives:
- **Piped** (`$0` isn't a file): the repository is cloned into `~/.local/share/bulkheads`.
  - If a clone of the same repository is already there, the installer runs `git pull --ff-only`.
  - If the directory is a clone of another repository, the installer warns and leaves it alone.
  - If the directory exists but isn't a git clone, the installer exits with an error.
- **Run from a checkout**: the checkout is used in place if it has `bin/bulkhead` and `.git` and its `origin` matches `REPO_URL` (SSH and HTTPS forms compare equal). Otherwise the installer refuses to run, which covers forks. The installed symlinks point into the checkout, so it mustn't be moved.

The repository and install directory are named `bulkheads`, while the project and command are `bulkhead`.

## Versioning and the public API

`BULKHEAD_VERSION` in `lib/core.sh` is the project's semver version, matched by a `vX.Y.Z` git tag. Bump the variable and tag the same commit. It is always a plain `X.Y.Z`: bulkhead never tags pre-releases or adds build metadata, and the source check exits if the version isn't plain (`tests/semver.test.sh` checks it).

- **MAJOR** when a source written for the old version could break: a public function or global is removed or renamed, or changes its arguments, return or exit behaviour, or reported values. Also a change to the preamble, the data layout (`~/bulkhead-data/<name>`), the `bulkhead/<name>` image naming or the `bulkhead-source` format.
- **MINOR** when something is added to the public API or the manager.
- **PATCH** for everything else, including changes to core wrappers.

The public API is what sources may use. It is documented in [`docs/api.md`](docs/api.md), which is the list: every function and global it names, its wrapper headers, and the `bulkhead-source` format.
- `tests/lint.test.sh` checks that the public functions in `lib/` and the function headings in `docs/api.md` are the same set, and that every documented global is set in `lib/`.
- A new public function or global goes in `docs/api.md` and bumps MINOR. A change to a documented behaviour updates its entry in the same commit.

Everything else in `lib/` is internal and may change in any release: every function starting with `_`, and every `lib/_*.sh` part.

`_bulkhead_version_satisfies <requirement>` is the semver check behind `requires`. What it accepts and rejects is in [`docs/api.md`](docs/api.md#the-bulkhead-source-manifest).
- There are deliberately no ranges or upper bounds. bulkhead promises compatibility within a major and breaks it at the next, so a minimum version is all a source can usefully state. Major 0 is rejected because bulkhead has no 0.x releases.
- An invalid requirement, or an invalid `BULKHEAD_VERSION`, is misuse and exits.
- The parts are compared as strings, by length and then text, through `_semver_parse`, `_semver_num_cmp` and `_semver_compare`. Shell arithmetic is never used, so no number can overflow.

## Sources

A source is a git repository of extra wrappers that shouldn't live in this repository. How users add one is in [`docs/sources.md`](docs/sources.md), and `examples/source` is a complete working one: the `bulkhead-source` manifest, `wrappers/tree`, a README.md with its wrapper table, and an AGENTS.md that points to this file and records only what is specific to that source. Keep the example in step with this file: its `requires` matches the current major, and its wrapper follows the current pattern.

- Source wrappers follow every rule in this file. They add nothing to the preamble: the loader does the compatibility check.
- `bulkhead-source` (format in [`docs/api.md`](docs/api.md#the-bulkhead-source-manifest)) is read with `while read` by `_bulkhead_source_requires` and never sourced, because it comes from another repository.
- **A source keeps its wrappers in `wrappers/`.** A source laid out before 2.3.0 keeps them in `bin/`, which still works. `_bulkhead_source_wrappers_dir` is the one place that picks the folder: `wrappers/` wins when both exist, and `bin/` is then ignored. Dropping `bin/` would break existing sources, so it needs a MAJOR bump.
- A source wrapper must not refer to `${BULKHEAD_HOME}/wrappers/…` or `${BULKHEAD_HOME}/bin/…`, which are the core clone, and must use only the public API, so it never calls a `_`-prefixed function. The lint test checks both for the example source.
- Wrapper names must be unique across core and sources in practice: images are `bulkhead/<name>` and data is `~/bulkhead-data/<invoked name>`, regardless of which repository a wrapper comes from.

## Runtime state

- **Stamps.** Build and base stamps are stored in `${BULKHEAD_SYSTEM_DIR}` as `.<slug>.<kind>`. The slug replaces `/` and `:` with `_`, and the kind is `built`, `checked` or `base-digest`. Values are `date +%s` epochs or digests.
  - Stamps are keyed on the built `bulkhead/<name>` image, never on the base, so two wrappers sharing a base keep separate throttles. An official-image wrapper builds no image, so its stamps are keyed on the official image's own slug.
  - The `image` stamp is the exception: it is keyed on the invoked wrapper name and holds the image reference that wrapper last ran. When a hand-edited pin changes the reference, `image_needs_build` removes the recorded image (`_image_retire_previous`) and records the new one. Only a recorded reference is ever removed, never "other tags of the same repository", because a second wrapper may be pinned to one of those. Images pulled before the stamp existed, and a base image left by a bumped base pin, are not cleaned up.
  - Never read a timestamp back off the image. `container image inspect` has no `--format`, and its date encoding is unreliable ([apple/container#1533](https://github.com/apple/container/issues/1533)).
- **Deleting a stamp is safe.** Delete stamp files one by one, never `.bulkhead` as a whole: it also holds the source clones, which may hold work that exists nowhere else.
  - Deleting `checked` causes another Hub check.
  - Deleting `base-digest` makes the next check see a change and rebuild.
  - Deleting `image` means the next pin bump leaves the previous image behind once.
  - Deleting `built` makes the `age` policy rebuild, and turns off the script check until the next build.
- **Sources** are clones under `BULKHEAD_SOURCES_DIR` (`~/bulkhead-data/.bulkhead/sources/<name>`). The clone list is the source list; there is no other registry.
  - It sits inside `BULKHEAD_SYSTEM_DIR` so everything bulkhead owns is under `~/bulkhead-data`, and backing that folder up includes the sources. No wrapper mounts `BULKHEAD_DATA_DIR` or `.bulkhead` itself, so containers never see the clones; a wrapper must keep it that way.
- **Temporary files.** `BULKHEAD_SYSTEM_DIR` also holds `empty-context/` (the build context) and the temporary Dockerfiles `image_build` spools, next to `sources/`.

## Security model and known issues

- **Isolation.** Each container runs in its own lightweight VM with its own kernel. It sees only its mounts: the working directory, which is read-write by design, plus any `DATA_DIR`. Root inside a per-container VM is a narrower privilege than root in a Docker container, but this is **not** a hardened boundary for untrusted or autonomous code.
- **External volumes.** `container` keeps its state under `~/Library/Application Support`, and has known problems when that path, or a mounted directory, is on an external or non-APFS volume ([apple/container#1721](https://github.com/apple/container/issues/1721), [apple/container#1830](https://github.com/apple/container/issues/1830)). `BULKHEAD_DATA_DIR` is hard-coded to `${HOME}/bulkhead-data`, so there's no workaround short of keeping the home directory on the internal disk.

## Tests

`tests/run` (or `make test`) runs every `tests/*.test.sh`; `tests/run deps` runs only `tests/deps.test.sh`. Run it after changing `bin/`, `wrappers/`, `lib/` or this file's checkable rules.
- **Output.** Each case prints one character: `.` passed, `x` failed, `-` skipped. The failures (with their logs) and skips are listed after the last one, then the totals. `tests/run -v` (or `make test VERBOSE=1`) prints a `PASS`, `FAIL` or `SKIP` line per case under each file's name instead. Cases report through `run_tests` into the file named by `BULKHEAD_TEST_REPORT`, which `tests/run` prints once at the end; a test file run on its own prints its own.
- Plain Bash with no framework. `tests/lib.sh` holds the assertions, and a sandbox that points `HOME` at a temporary directory, so no real data, sources or links are touched. Each `test_*` function runs in its own subshell with a fresh sandbox.
- **Tests never call `container`.** They cover the manager's linking and the lib's greppable rules, not a wrapper's run.
- `deps.test.sh` covers `add`/`rm` dependencies against the core `git-secret`/`gpg` and a generated fixture source, and the `_deps_*` functions on their own.
- `completion.test.sh` covers `ls` and `ls -a`, including a name that exists in core and a source, every `__complete` position, the profile line `completion` prints for each `$SHELL`, and the shims: the bash one is sourced and driven with `COMP_WORDS` set, and the zsh one is only syntax-checked, and skipped when zsh isn't installed.
- `layout.test.sh` pins the on-disk layout: `~/bulkhead-data` and `~/bulkhead-data/.bulkhead/sources`, that an existing install's source links can still be listed, added and removed, that links into the clone's old `bin/` or a source's are relinked, and which folder a source's wrappers are read from. Existing installs depend on these paths, so it spells them out rather than reading `lib/core.sh`, and it's the only test file allowed to. Moving one on purpose means a migration and a MAJOR bump.
- `semver.test.sh` covers the `requires` check: the `_semver_*` helpers, `_bulkhead_version_satisfies` against a range of installed versions, manifest parsing (CRLF, spaces, invalid values), `bulkhead source add` accepting or refusing a source, and that `BULKHEAD_VERSION` itself is plain `X.Y.Z`.
- `args.test.sh` covers `args_parse` and `args_parse_run`: the command and `--` rules, and every form and refusal of `--bulkhead-env`.
- `image.test.sh` covers the `image` stamp: `_image_retire_previous` with `_image_exists` and `_image_remove` replaced by shell functions, so no engine is needed.
- `lint.test.sh` turns this file's checkable rules into tests: syntax, the layering rules, the loader never loading a manager-only part, the `_` prefix and `# Internal:` lines (heredoc bodies are skipped, since the completion shims are emitted as text),
 `docs/api.md` matching the public functions, the example source using only the public API, every `container run` line carrying `${tty_flag}`, `--init`, `--rm` and `"${ARGS_RUN_OPTS[@]}"`, and every variable a wrapper sets with `-e` being listed in its `ARGS_ENV_RESERVED`. A rule that can be checked with grep belongs here rather than in prose alone.
- The tests need only Bash and Git, and never a terminal. Bash can't open one, so `_confirm`'s typed answers (`y`, `n`, empty) aren't tested. The prompts' lists and the link order are tested through `-y`, and the refusal without a terminal through `</dev/null`.

## Keeping documentation current

After any structural change (a new or renamed wrapper, a changed lifecycle step, a new convention), update the user docs and this file:

- **README.md** first. It's the user-facing entry point and stays short: a one-paragraph intro, the author's motivation ("Why I built this", first person and in their own words, so don't tidy its wording), requirements, install, usage, the wrapper table, isolation, one-line troubleshooting and uninstall. Anything longer goes in a user guide in `docs/`, with a one-line link from the README.
  - The user guides are `docs/sources.md` (adding sources), `docs/images.md` (when images are rebuilt) and `docs/gpg.md` (git-secret's keyrings). Explanations of general behaviour, such as how images stay fresh, don't name specific tools.
  - The wrapper table lists every committed wrapper with a one-line purpose and what it keeps. Add a row when a wrapper is committed, and remove it when the wrapper is. Don't list a wrapper that exists only in the working tree.
- **CHANGELOG.md** for anything a user has to act on or would notice: a raised requirement, a new or removed wrapper, a changed command. New entries go under `Unreleased`, which becomes the version's heading when it is tagged.
- **AGENTS.md** next. Rules, rationale, upstream issue references and implementation details go here. A fact about one wrapper goes in that wrapper's comments, and [Wrapper exceptions](#wrapper-exceptions) gets a row only when the wrapper departs from a rule.
- **`docs/api.md`** whenever a public function, global, wrapper header or the `bulkhead-source` format changes. `make test` fails while it's out of step with `lib/`.
  - **`docs/sources.md`** too when the `bulkhead-source` format or the meaning of `requires` changes, since it explains both for users.
