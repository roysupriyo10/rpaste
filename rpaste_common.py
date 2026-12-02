"""Shared limits, supported agents, and discovery of unwrapped system tools."""

import os
from pathlib import Path

MAX_IMAGE = 64 * 1024 * 1024
PNG_SIGNATURE = b"\x89PNG\r\n\x1a\n"
# Agents that decline clipboard images in SSH sessions have these removed.
SSH_SESSION_VARIABLES = ("SSH_CONNECTION", "SSH_CLIENT", "SSH_TTY")

# How each agent receives images, from agents/<name>.conf. install.sh links the
# agents this machine uses into ~/.config/rpaste/agents; until it has, every
# agent rpaste ships is on.
AGENT_SETTINGS = {
    "delivery": ("path", "clipboard"),
    "path_format": ("quoted", "mention"),
    "hide_ssh": ("no", "yes"),
}


def agents_directory():
    configured = os.environ.get("RPASTE_AGENTS_DIR")
    if configured:
        return Path(configured)
    enabled = Path.home() / ".config/rpaste/agents"
    if enabled.is_dir():
        return enabled
    return Path(__file__).resolve().parent / "agents"


def load_agents(directory=None):
    agents = {}
    for path in sorted(Path(directory or agents_directory()).glob("*.conf")):
        settings = {key: values[0] for key, values in AGENT_SETTINGS.items()}
        for number, line in enumerate(path.read_text().splitlines(), 1):
            line = line.split("#", 1)[0].strip()
            if not line:
                continue
            key, separator, value = (part.strip() for part in line.partition("="))
            if not separator or value not in AGENT_SETTINGS.get(key, ()):
                raise ValueError(f"{path}:{number}: unknown setting {line!r}")
            settings[key] = value
        agents[path.stem] = settings
    return agents


AGENTS = load_agents()
SUPPORTED_AGENTS = frozenset(AGENTS)
CLIPBOARD_ONLY_AGENTS = frozenset(
    name for name, agent in AGENTS.items() if agent["delivery"] == "clipboard"
)
MENTION_AGENTS = frozenset(
    name for name, agent in AGENTS.items() if agent["path_format"] == "mention"
)
SSH_HIDDEN_AGENTS = frozenset(
    name for name, agent in AGENTS.items() if agent["hide_ssh"] == "yes"
)


def find_executable(names, excluded=()):
    excluded = {Path(path).resolve() for path in excluded}
    for directory in os.get_exec_path():
        for name in names:
            candidate = Path(directory) / name
            if candidate.is_file() and os.access(candidate, os.X_OK):
                if candidate.resolve() not in excluded:
                    return str(candidate)
    return None


def spawn_detached(command, log, pass_fds=()):
    """Start a background service without an abandoned Popen/wait lifecycle."""
    actions = [
        (os.POSIX_SPAWN_OPEN, 0, os.devnull, os.O_RDONLY, 0),
        (os.POSIX_SPAWN_DUP2, log.fileno(), 1),
        (os.POSIX_SPAWN_DUP2, log.fileno(), 2),
    ]
    previous = {fd: os.get_inheritable(fd) for fd in pass_fds}
    try:
        for fd in pass_fds:
            os.set_inheritable(fd, True)
        try:
            return os.posix_spawnp(
                command[0], command, dict(os.environ), file_actions=actions, setsid=True
            )
        except NotImplementedError:
            # Some BSD libc builds lack POSIX_SPAWN_SETSID. A separate process
            # group still isolates the service from the caller's Ctrl+C.
            return os.posix_spawnp(
                command[0], command, dict(os.environ), file_actions=actions, setpgroup=0
            )
    finally:
        for fd, inheritable in previous.items():
            os.set_inheritable(fd, inheritable)
