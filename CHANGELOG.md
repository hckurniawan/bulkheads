# Changelog

Notable changes to bulkhead, newest first. Versions follow the rules in [AGENTS.md](AGENTS.md#versioning-and-the-public-api).

## 2.3.0 - 2026-12-18

### Changed

- **The wrappers moved from `bin/` to `wrappers/` in the clone**, to separate the core `bulkhead` command from the wrappers. `bin/` now holds only `bulkhead` itself. Your links are repointed for you, keeping their names and data, but they are broken until that happens:
  - After the `bulkhead update` that brings this change, run any `bulkhead` command once, such as `bulkhead ls`. It prints a `Relinked:` line for each link it fixes. With sources added, `bulkhead update` already does this at its end.
  - Only the links in the folder you run `bulkhead` from are fixed. If you linked wrappers into a second folder, run its `bulkhead` too.
  - Anything of yours that names `<clone>/bin/<tool>` directly, such as a shell alias, a script or a `PATH` entry, needs changing to `<clone>/wrappers/<tool>`.
  - Going back to 2.2.0 or earlier leaves the links broken; remove and add them again there.

### Added

- For source authors: a source may keep its wrappers in `wrappers/`. A source using `bin/` keeps working unchanged. To move, rename the folder and set `requires=2.3`; your users' links are repointed on their next `bulkhead update`. If both folders exist, only `wrappers/` is read ([docs/sources.md](docs/sources.md)).

## 2.2.0 - 2026-12-14

### Added

- **`--bulkhead-env` passes environment variables into a wrapper's container.** Give it once per variable, before the tool's own arguments:
  - `--bulkhead-env <NAME>=<value>` sets a variable.
  - `--bulkhead-env <NAME>` passes on the one in your shell, and is an error when it isn't set there.
  - A variable the wrapper sets itself, such as `HOME` in `terraform`, can't be changed and is refused.
  - To send an argument starting with `--bulkhead-` to the tool itself, put it after `--`.
- For wrapper authors: `args_parse_run` and `ARGS_RUN_OPTS` in the public API ([docs/api.md](docs/api.md)). A source's wrapper takes `--bulkhead-env` once it calls `args_parse_run` in place of `args_parse`; until then it passes the flag to its tool as before.

### Changed

- `tofu`'s image now also carries `ssh` and `dig`. It is rebuilt on the next run.

## 2.1.1 - 2026-12-13

### Added

- `age`: [age](https://age-encryption.org/), which encrypts and decrypts files with public keys or a passphrase.
- `age-keygen`: generates the key pairs `age` encrypts to and decrypts with.
- `sops`: [SOPS](https://getsops.io/), which encrypts the values in YAML, JSON, ENV and INI files with age keys. It keeps its age keys between runs.
- `tofu`: [OpenTofu](https://opentofu.org/), the open-source Terraform fork.

### Changed

- **Apple's `container` CLI 1.7.1 or later is now required** (was 1.5). The installer refuses an older one; update it from [`container`'s releases](https://github.com/apple/container/releases).
  - 1.7 is the first version that reads default DNS settings from `~/.config/container/config.toml` ([apple/container#1614](https://github.com/apple/container/pull/1614)), which is how a container is pointed at your own DNS server. See [Troubleshooting](README.md#troubleshooting) for the setting.
  - `terraform` and `tofu` need this when a configuration reaches a host that only your local DNS server knows, such as a provider or an `ssh` command connecting to a machine on your network. Without it the name doesn't resolve inside the container.
