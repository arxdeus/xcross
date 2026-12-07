---
title: Shell completion
description: Tab-complete every xcross command, subcommand and flag in bash and zsh with one line of setup.
---

`xcross completion` prints a shell script that teaches your shell every xcross command, subcommand and flag. Install it once and press Tab.

```flow
code | xcross completion | prints a script
archive | Your rc file | `~/.bashrc` or `~/.zshrc`
refresh | New shell | or `source` the file
zap | Tab | commands, flags, allowed values
```

## Install

```sh tab="zsh"
xcross completion >> ~/.zshrc
source ~/.zshrc
```

```sh tab="bash"
xcross completion >> ~/.bashrc
source ~/.bashrc
```

```sh tab="Separate file"
mkdir -p ~/.config/xcross
xcross completion > ~/.config/xcross/completion.sh
echo 'source ~/.config/xcross/completion.sh' >> ~/.zshrc   # or ~/.bashrc
```

The script covers bash, zsh (both `compdef` and `compctl`) and any other shell with a compatible `complete` or `compdef` builtin. It takes no flags.

> [!TIP]
> The separate-file variant is easier to refresh after an `xcross update`: rerun the second line instead of editing your rc file.

## What completes

```cards
code | Commands | `flutter`, `compose`, `tunnel`, `config`, `setup`, `auth`, `sdk`, `cache`, `ide`, `update`, `completion`.
layers | Subcommands | `flutter run`, `compose build`, `cache prune`, `sdk install` and the rest.
settings | Flags | Long flags such as `--device-connection` and `--target-platform`.
check | Allowed values | `attached`, `wireless`, `both` and other fixed choices.
```

Commands removed with `excluded_commands` in the [configuration](configuration.md) are not offered.

## How it works

The installed script calls back into xcross on each Tab press as `xcross completion -- <words>`. xcross intercepts that call before any command runs, prints the suggestions and exits. Because completion owns stdout as a machine protocol, xcross skips its credits banner and the update hint for it.

<details>
<summary>Completion is slow or prints junk</summary>

An old script from a previous version may still be in your rc file. Remove the old block, then install again. If the shell prints `error:` lines, run `xcross completion` by hand to see the message.

</details>

<details>
<summary>Windows PowerShell</summary>

The generated script targets bash and zsh. In PowerShell, use it from Git Bash, MSYS2 or WSL.

</details>

## Related

```cards
code | CLI reference | Every command and flag. | cli.md
settings | Configuration | Hide commands with `excluded_commands`. | configuration.md
refresh | Updates | Keep xcross current. | updates.md
```
