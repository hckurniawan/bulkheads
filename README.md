# bulkhead

A personal collection of Bash wrappers that run developer CLI tools in disposable containers on your Mac, using [Apple's `container` CLI](https://apple.github.io/container/documentation/). Each tool runs in its own lightweight VM, sees only the directory you run it from, and keeps its data in one folder, `~/bulkhead-data/<name>/`, that you can back up or copy to another Mac. Nothing gets installed on the Mac itself.

## Why I built this

First of all, this is tooling that works for me. I'm not trying to make a general-purpose tool or cover every use case, it's built around how I work and the tools I happen to use. If it's useful to you as well, great: add the wrappers you want and skip the rest.

The main thing I want is to keep tools isolated, so I know what is actually installed on the machine directly. A CLI tool rarely comes alone. It brings a runtime, a package manager and a pile of dependencies with it, and after a while it gets hard to say what's on the Mac and why it's there. Here a tool is just a script and an image. What's on the Mac itself is `container`, Bash, Git and this repository, and whatever a tool keeps is in one folder I can go and look at.

Doing this isolation also affords some protection. A tool only sees the directory I run it from and its own data folder, so not the rest of my home directory, and not my shell's environment unless I pass something in. If a tool misbehaves, or one of the dependencies it pulls in does, there's a lot less it can reach. It's not a hardened sandbox and I don't treat it as one (see [Data and isolation](#data-and-isolation)), but it's still better than running everything straight on the Mac with access to all of it.

## Requirements

- A Mac with Apple silicon, running macOS 26 or later
- Apple's [`container`](https://github.com/apple/container/releases) CLI, version 1.7.1 or later
- Bash and Git

## Install

```bash
curl -LsSf https://raw.githubusercontent.com/hckurniawan/bulkheads/main/install.sh | bash
```

Or clone the repository and run `make install` (or `./install.sh`) in it. The clone is then used where it is, so keep it there.

The installer puts the `bulkhead` manager in `~/.local/bin`. If `~/.local/bin` isn't on your `PATH` yet, it prints the line to add to your shell profile.

For tab completion of `bulkhead`'s commands, wrappers and sources, add one line to your shell profile, after `compinit` in zsh. `bulkhead completion` prints the line for your shell and the file it goes in:

```bash
eval "$(bulkhead completion zsh)"    # or: eval "$(bulkhead completion bash)"
```

## Usage

```bash
bulkhead help                              # list commands, installed and available wrappers
bulkhead add claude                        # add a wrapper to ~/.local/bin
bulkhead add claude claude-work            # add it under an alias, with separate data
bulkhead rm claude-work                    # remove a wrapper (its data is kept)
bulkhead ls                                # list the wrappers you've added (-a: every wrapper)
bulkhead update                            # pull the latest wrapper scripts (and every source)

bulkhead version                           # print the bulkhead version
```

Then run a wrapper by name from any directory, e.g. `claude [args...]`. An alias gets its own data folder, so you can keep, say, a work and a personal account side by side. `add` offers to add the wrappers a wrapper needs, and `rm` the ones that need it; `-y` answers yes.

Images refresh themselves when needed, and `<wrapper> update` forces it. See [docs/images.md](docs/images.md).

A container sees none of your shell's environment variables. Pass one with `--bulkhead-env`, once per variable, before the tool's own arguments:

```bash
tofu --bulkhead-env TF_VAR_region=ap-southeast-2 plan    # set a value
tofu --bulkhead-env TF_VAR_token plan                    # pass on the one in your shell
```

To add wrappers of your own from a separate git repository, see [docs/sources.md](docs/sources.md).

## Wrappers

More wrappers will be added over time.

| Wrapper | Purpose | Keeps data |
|---|---|---|
| `age` | [age](https://age-encryption.org/): encrypts and decrypts files with public keys or a passphrase. | Nothing |
| `age-keygen` | Generates the key pairs `age` encrypts to and decrypts with. | Nothing |
| `claude` | Anthropic's Claude Code CLI, the AI coding assistant. | Settings and history |
| `composer-2.10` | [Composer](https://getcomposer.org/): PHP's dependency manager, from the official image. | Download cache, global config and `auth.json` |
| `git-secret` | [git-secret](https://sobolevn.me/git-secret/): encrypts secret files inside a git repository with GPG. | Uses a `gpg` keyring ([docs/gpg.md](docs/gpg.md)) |
| `gpg` | [GnuPG](https://gnupg.org/): encrypts, decrypts and signs files, and manages keys. | Keyring |
| `opencode` | [OpenCode](https://opencode.ai/): the open-source AI coding agent, from the official image. | Settings, credentials and sessions |
| `sops` | [SOPS](https://getsops.io/): encrypts the values in YAML, JSON, ENV and INI files with age keys, from the official image. | age keys |
| `terraform` | HashiCorp Terraform, from the official image. | Nothing |
| `tofu` | [OpenTofu](https://opentofu.org/), the open-source Terraform fork. | Nothing |
| `unrar` | RARLAB's UnRAR: lists, tests and extracts RAR archives. | Nothing |
| `yq` | [yq](https://mikefarah.gitbook.io/yq/): reads, queries and converts YAML, JSON and XML, from the official image. | Nothing |

## Data and isolation

Each container gets only the directory you run it from (read-write) and, for tools that keep data, its own folder in `~/bulkhead-data/<name>/`. Everything else is thrown away when the container exits. Each container runs in its own lightweight VM, but this isn't a hardened sandbox for untrusted code.

## Troubleshooting

- **The container service won't start.** Wrappers start it for you. If that fails, run `container system start` to see why.
- **A build fails.** Reset the builder with `container builder delete --force`. The next build recreates it.
- **A wrapper can't resolve a name your Mac can**, such as `terraform` or `tofu` reaching a host on your network. Point containers at your DNS server: in `~/.config/container/config.toml`, add `nameservers = ["192.168.1.1"]` (your server's address) under a `[container.dns]` section, then restart the service with `container system stop && container system start`. This applies to every container; see [`container`'s networking guide](https://github.com/apple/container/blob/main/docs/networking.md#set-default-dns-settings-for-containers).
- **Your home directory is on an external volume.** `container` has known problems there. Keep your home directory on the internal disk.

## Uninstall

```bash
bulkhead rm <name>                    # for each wrapper you added
rm ~/.local/bin/bulkhead
rm -rf ~/.local/share/bulkheads       # or wherever you cloned it
```

`~/bulkhead-data` and the `bulkhead/*` images (`container image ls`) are left for you to delete. Deleting `~/bulkhead-data` also deletes any sources you added; push any changes you made in them first.
