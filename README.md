# rpaste

Paste clipboard images into Claude Code, Codex, and Antigravity (`agy`) inside
tmux over SSH.

**Path** delivery pastes a quoted image path through tmux's bracketed-paste
support. **Native** delivery publishes the image to the agent's private
clipboard and forwards Ctrl+V. Both share the same transfer and staging code.
Neither submits your prompt.

## Install

Run the installer on your desktops and on the machines where agents run:

```sh
./install.sh            # set up every module that fits this machine
./install.sh --check    # report what is missing; change nothing
./install.sh --list     # show the modules and agents, and what they need
./install.sh --deps     # show the packages needed here
```

It installs missing dependencies with pacman, dnf or Homebrew, links rpaste's
files, checks the result and exits 1 if anything required is still missing.
`rpaste install` runs the same script. It never edits your shell or tmux
configuration; load the two hook files from them instead:

```sh
# .zshrc or .bashrc
[ -r ~/.config/rpaste/shell.sh ] && . ~/.config/rpaste/shell.sh
```

```tmux
# tmux.conf
source-file -q ~/.config/rpaste/tmux.conf
```

The core uses SSH, tmux, and Python 3.9+ with its standard library. It has no
pip, npm, or Go dependencies, and nothing architecture-specific to download.
The installer runs on Linux and macOS, including macOS's Bash 3.2.

### Modules

| Module | Needs | Sets up |
| --- | --- | --- |
| `core` | Python 3.9+, ssh | `~/.local/bin/rpaste` and the private image store |
| `ssh` | ssh | `ssh` and `rssh` wrappers; on machines that accept SSH, `AcceptEnv RPASTE_SOCKET` in `/etc/ssh/sshd_config.d/50-rpaste.conf` |
| `shell` | | `~/.config/rpaste/shell.sh` with the `ssh` function |
| `tmux` | tmux | `~/.config/rpaste/tmux.conf` with the paste keys |
| `kitty` | kitty | `kssh`, kitty's ssh kitten with the tunnel |
| `desktop-linux` | wl-clipboard, xclip | reading a Linux desktop's clipboard |
| `native-linux` | xclip, Xvfb | a private clipboard per agent pane |
| `native-macos` | Apple command-line tools | the macOS clipboard library, built here |

Each module lives in `modules/<name>/module.sh`, which declares what it needs
(from `deps.table`), which files it links and any extra setup or checks. A
module that doesn't fit a machine, such as `native-macos` on Linux or `kitty`
where kitty isn't installed, is left out there. `--skip a,b` leaves modules out,
and `--path-only` leaves out native delivery.

To set up only what you use, declare it in a file:

```text
modules core ssh shell tmux kitty desktop-linux native-linux native-macos
agents claude codex agy
```

```sh
./install.sh --config ~/dotfiles/install/rpaste.conf
```

Declared modules that don't fit a machine are skipped there. Agents that are
no longer declared are turned off on the next run.

### Agents

`agents/<name>.conf` describes how an agent receives images:

| Setting | Values | Meaning |
| --- | --- | --- |
| `delivery` | `path` (default), `clipboard` | paste a file path, or always use the private clipboard |
| `path_format` | `quoted` (default), `mention` | `"/path/image.png"`, or `@/path/image.png` |
| `hide_ssh` | `no` (default), `yes` | hide SSH variables from agents that refuse clipboard images over SSH |

The installer links the agents in use into `~/.config/rpaste/agents/`. An agent
file of your own placed there is used too, and the installer leaves it alone.

Open a new shell after installation, and start new Claude/Codex/Antigravity
sessions so their launchers register the tmux panes. Existing agent sessions
support path delivery; native delivery needs a restart.

## Connect and paste

On the machine with your desktop clipboard:

```sh
ssh user@remote
```

Normal interactive SSH automatically creates a private Unix socket reverse
tunnel to an on-demand clipboard source service. The installer provides the
client wrapper and the remote SSH environment configuration. The remote does
not need separate SSH credentials for your desktop. Noninteractive SSH, remote
commands, scp, and configuration queries use the native client unchanged.
Set `RPASTE_AUTO=0` to disable automatic tunneling for a connection. `rssh` remains
available as an explicit tunnel launcher.

On the remote, attach to tmux and launch `claude`, `codex`, or `agy` normally.
Copy an image locally, then use:

| Key | Delivery |
| --- | --- |
| Ctrl+V | Selected method; path by default |
| Prefix, then v | Path |
| Prefix, then Shift+V | Native |

The default tmux prefix is Ctrl+B. Change the selected method with:

```sh
tmux set -g @rpaste-method native
tmux set -g @rpaste-method path
```

Antigravity attaches images only from its clipboard and keeps pasted text
verbatim. Its panes therefore use native delivery whenever the launcher
prepared a private clipboard, and otherwise receive the staged path as an
`@path` file mention for the agent to open. Text clipboard contents are pasted
as text. Other panes retain their normal Ctrl+V behavior. Delivery targets the originating pane and reads the environment
of the client that pressed the key. Reattaching from another machine updates the
source without restarting the agent. Simultaneous clients have separate tunnels;
native clipboards belong to individual panes.

Source sockets are account-private. There is no public TCP listener or fixed
forwarding port. The source service starts when needed and logs to
`~/.local/state/rpaste/source.log`.

## Connections opened before installation

Reconnect after installing on both ends to use the automatic tunnel. The
original reverse SSH transport remains available for older connections:

```sh
export RPASTE_HOST=desktop-user@desktop-host
tmux attach
```

Set the override before attaching so the tmux client carries it. Otherwise,
rpaste uses the triggering client's SSH source address. This fallback needs
working noninteractive SSH access to your desktop. The automatic socket tunnel avoids that
separate authentication and preserves the source's desktop environment.

The fallback also recovers a Linux source's GUI environment before invoking
older rpaste image readers. Text reads use the source's native clipboard tool,
so they do not require an updated `get-text` command on that machine. Clipboard
errors remain visible in tmux rather than being replaced by a generic exit code.

## Commands

```sh
rpaste status                      # Transport and platform status
rpaste pull [user@host]             # Fetch an image and print its immutable path
rpaste local                       # Stage this machine's clipboard
rpaste run -- codex                 # Explicit launcher
rpaste run -- claude
rpaste run -- agy
rpaste clean 10                     # Retain the ten newest staged images
```

Images are private PNG files under `~/.local/state/rpaste/images`. Failed,
corrupt, and interrupted transfers leave the last image intact. Clipboard reads
do not replace the desktop image with a text path.

## Tests

Run from the repository:

```sh
python3 -m unittest discover -s tests -v
```

Tests cover Unix socket transfers, concurrency, corrupt and interrupted PNGs,
client selection, reverse SSH failures, tmux pane targeting, bracketed paste,
and optional native X11 clipboard isolation. Native tests skip when Xvfb/xclip
are absent. Installer tests use a temporary home, SSH directory and stand-in
system tools. Core tests use temporary files and isolated tmux servers. They do
not launch agents, submit model requests, or read or alter the desktop
clipboard.

For live acceptance, copy a screenshot and try Prefix+v and Prefix+Shift+V in
each agent. Confirm that an image attaches, an existing draft survives, and the
prompt is not submitted. Each CLI update needs this check because the agent UI
is outside rpaste's control. Test macOS native injection on macOS; Linux tests
cannot validate it.

The opt-in acceptance test starts an isolated SSH server, creates real SSH
connections and a real tmux client, checks both delivery methods, and reconnects
from a second source without restarting the pane:

```sh
RPASTE_E2E=1 python3 -m unittest discover -s tests -v
```

It needs Linux, the optional X11 tools, sshd, ssh-keygen, and passwordless sudo
for its temporary SSH server. Its terminal fixture records delivery and reads
the native clipboard; it does not launch a model or claim to test agent UI code.

Installed Claude Code/Codex UI compatibility can also be checked on Linux:

```sh
RPASTE_E2E=1 RPASTE_AGENT_UI=1 python3 -m unittest discover -s tests -v
```

The UI check opens the installed binaries in isolated temporary profiles using
your existing sign-in. It checks native and Unicode path attachments without
submitting a prompt. It requires Xvfb/xclip; macOS needs a separate live check.

The existing `assh`/`fssh` entrypoints delegate to the automatic SSH wrapper.
`kssh` supplies the same tunnel options to Kitty's bootstrap. The system SSH
binary is unchanged, and commands, Git transports, and scp bypass tunnel setup.
