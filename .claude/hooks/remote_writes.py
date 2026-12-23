#!/usr/bin/env python3
"""PreToolUse hook: a person approves every command that reaches another server.

Claude Code sends the command it is about to run as JSON on standard input. A command that uses ssh,
scp, sftp or rsync to a remote host needs approval, unless it is one of the read-only checks below.
Work on this machine, including `docker exec` in the local containers, is never touched.

What it cannot see: a script file that calls ssh itself, and other agents or terminals.
Tests: python3 .claude/hooks/test_remote_writes.py
"""
import json
import os
import re
import sys

# A program that opens a connection, or WP-CLI's --ssh option, anywhere in the text. Not ~/.ssh,
# ssh-keygen, docs/ssh/ or notes-ssh.md.
REMOTE = re.compile(
    r"(?<![\w.-])(ssh-copy-id|ssh|scp|sftp|rsync|sshpass|autossh|mosh|sshfs|lftp)(?![\w/-])(?!\.\w)|--ssh\b", re.I)

# Local programs that only show, search or save text: the word ssh in their arguments is just a word.
TEXT_TOOLS = {"cat", "echo", "printf", "grep", "egrep", "rg", "head", "tail", "ls", "wc", "tee", "man",
              "which", "type", "diff", "test", "["}
GIT_TEXT = {"add", "commit", "status", "log", "show", "diff", "grep", "tag", "branch", "switch"}
SHELL_WORDS = {"do", "then", "else", "elif", "if", "while", "until", "!", "{", "time"}

# ssh options that neither run anything nor open a tunnel.
SSH_FLAGS = re.compile(r"-[46CnqTtvx]+")
SSH_WITH_VALUE = {"-p", "-i", "-l"}
SSH_SETTINGS = {"batchmode", "connecttimeout", "controlmaster", "controlpath", "controlpersist",
                "identitiesonly", "loglevel", "serveralivecountmax", "serveraliveinterval",
                "stricthostkeychecking"}

# Reading these prints passwords or keys.
SECRET = re.compile(r"\.env\b|wp-config|\.ssh\b|id_(rsa|ed25519)|shadow|\.(pem|key|p12)\b|environ\b", re.I)

READS = {"cat", "cd", "df", "du", "free", "grep", "head", "ls", "stat", "tail", "uname", "uptime", "wc"}
READS_WITHOUT_ARGUMENTS = {"date", "hostname", "id", "pwd", "true", "whoami"}
WP_READS = {
    "core": {"is-installed", "verify-checksums", "version"},
    "cron": {"event list"},
    "option": {"get", "list"},
    "plugin": {"get", "is-active", "is-installed", "list", "status"},
    "post": {"get", "list", "meta get", "meta list"},
    "redis": {"status"},
    "theme": {"get", "is-active", "is-installed", "list", "status"},
    "user": {"list"},
}
WP_FLAGS_THAT_RUN = ("--exec", "--require", "--ssh", "--http", "--prompt")
GIT_READS = {"describe", "log", "rev-parse", "status"}


class Unclear(Exception):
    """The command cannot be read with certainty."""


def without_saved_text(command):
    """Drop the body of `cat > file <<'EOF'`: text being written to a file, not commands."""
    pattern = re.compile(
        r"^(?P<line>[ \t]*(?:cat|tee)\b[^\n|;&`$]*<<-?[ \t]*(['\"])(?P<end>\w+)\2[^\n]*)\n.*?^[ \t]*(?P=end)[ \t]*$",
        re.S | re.M)
    return pattern.sub(lambda m: m.group("line"), command)


def split(text):
    """The simple commands in `text`, as (words, redirections, source). Raises Unclear if it cannot tell."""
    commands, words, redirections, word, target_of, source = [], [], [], None, None, ""
    i, n = 0, len(text)

    def end_word():
        nonlocal word, target_of
        if word is None:
            return
        if target_of:
            redirections.append((target_of, word))
            target_of = None
        else:
            words.append(word)
        word = None

    def end_command():
        nonlocal words, redirections, source
        end_word()
        if words:
            commands.append((words, redirections, source))
        words, redirections, source = [], [], ""

    while i < n:
        c = text[i]
        if c == "\\":
            if i + 1 >= n:
                raise Unclear
            if text[i + 1] != "\n":
                word = (word or "") + text[i + 1]
            source += text[i:i + 2]
            i += 2
        elif c in "'\"":
            j, part = i + 1, ""
            while j < n and text[j] != c:
                if c == '"' and text[j] == "\\" and j + 1 < n:
                    part += text[j + 1] if text[j + 1] in '"\\$`' else text[j:j + 2]
                    j += 2
                    continue
                part += text[j]
                j += 1
            if j >= n:
                raise Unclear
            word = (word or "") + part
            source += text[i:j + 1]
            i = j + 1
        elif c == "#" and word is None:
            while i < n and text[i] != "\n":
                i += 1
        elif c in "<>":
            operator = re.match(r"<<<|<<-?|<>|<&|<|>>|>&|>\||>", text[i:]).group()
            if text[i + 1:i + 2] == "(":
                raise Unclear
            if word is not None and (word.isdigit() or word == "&"):
                operator, word = word + operator, None
            end_word()
            target_of = operator
            source += text[i:i + len(operator.lstrip("&0123456789"))]
            i += len(operator.lstrip("&0123456789"))
        elif c == "&" and text[i + 1:i + 2] == ">":
            end_word()
            word = "&"
            source += c
            i += 1
        elif c in ";|&\n()":
            end_command()
            i += 1
        else:
            if c in " \t":
                end_word()
            else:
                word = (word or "") + c
            source += c
            i += 1
    end_command()
    return commands


def expands(source):
    """Would the local shell change this text before running it? Single quotes keep it as it is."""
    return bool(re.search(r"[$`]", re.sub(r"'[^']*'", "", source)))


def remote_command_only_reads(text):
    if SECRET.search(text) or re.search(r"[`$\n\\(){}]", text):
        return False
    commands = split(text)
    return bool(commands) and all(
        only_reads(words) and all(r in (("2>", "/dev/null"), ("2>&", "1")) for r in redirections)
        for words, redirections, _ in commands)


def only_reads(words):
    name, args = os.path.basename(words[0]), words[1:]
    if name in READS:
        return True
    if name in READS_WITHOUT_ARGUMENTS:
        return not args or args == ["-u"]
    if name == "docker":
        return docker_only_reads(args)
    if name == "wp":
        return wp_only_reads(args)
    if name == "php":
        return args in (["-v"], ["-m"], ["artisan", "--version"], ["artisan", "schedule:list"], ["artisan", "migrate:status"])
    if name == "redis-cli":
        return args in (["ping"], ["dbsize"], ["info"])
    if name == "git":
        if args[:1] == ["-C"]:
            args = args[2:]
        return args[:1] != [] and args[0] in GIT_READS and not any(a.startswith("--output") for a in args)
    return False


def docker_only_reads(args):
    if args[:1] == ["compose"]:
        return args[1:2] in (["ps"], ["logs"], ["version"])
    if args[:1] in (["ps"], ["images"], ["logs"], ["version"]):
        return True
    if args[:1] == ["stats"]:
        return "--no-stream" in args
    if args[:1] != ["exec"]:
        return False
    args = args[1:]
    while args and args[0].startswith("-"):
        if args[0] in ("-i", "-t", "-it"):
            args = args[1:]
        elif args[0] in ("-u", "--user", "-w", "--workdir"):
            args = args[2:]
        else:
            return False
    return len(args) > 1 and args[1] != "docker" and only_reads(args[1:])


def wp_only_reads(args):
    if any(a.startswith(WP_FLAGS_THAT_RUN) or a.startswith("@") for a in args):
        return False
    words = [a for a in args if not a.startswith("-")]
    reads = WP_READS.get(words[0], set()) if words else set()
    return " ".join(words[1:2]) in reads or " ".join(words[1:3]) in reads


def ssh_only_reads(words, source):
    if expands(source):
        return False
    args = words[1:]
    while args and args[0].startswith("-"):
        option = args.pop(0)
        if option == "-V":
            return True
        if SSH_FLAGS.fullmatch(option):
            continue
        if option in SSH_WITH_VALUE and args:
            args.pop(0)
        elif re.fullmatch(r"-p\d+", option):
            continue
        elif option.startswith("-o") and (option[2:] or args):
            setting = option[2:] or args.pop(0)
            if re.split(r"[= ]", setting)[0].lower() not in SSH_SETTINGS:
                return False
        else:
            return False
    # args[0] is the host. Without a command ssh opens a shell, or runs what it is fed.
    return len(args) > 1 and remote_command_only_reads(" ".join(args[1:]))


def needs_approval(command):
    command = without_saved_text(command)
    if not REMOTE.search(command) and not REMOTE.search(re.sub(r"[\\'\"]", "", command)):
        return False
    try:
        commands = split(command)
    except Unclear:
        return True

    for words, _, source in commands:
        if not REMOTE.search(source) and not REMOTE.search(" ".join(words)):
            continue
        while words and words[0] in SHELL_WORDS:
            words = words[1:]
        if not words:
            continue
        name = os.path.basename(words[0])
        if name in TEXT_TOOLS and not expands(source):
            continue
        if name == "git" and not expands(source):
            args = words[3:] if words[1:2] == ["-C"] else words[1:]
            if args[:1] != [] and args[0] in GIT_TEXT:
                continue
        if name in ("rsync", "scp") and not expands(source) and not any(":" in w or w.startswith("-e") for w in words[1:]):
            continue  # both ends are on this machine
        if name == "ssh":
            try:
                if ssh_only_reads(words, source):
                    continue
            except Unclear:
                pass
        return True
    return False


def approved_here(command):
    """Exact commands the owner of this machine wrote in remote-reads.local.txt (ignored by Git)."""
    path = os.path.join(os.path.dirname(os.path.abspath(__file__)), "remote-reads.local.txt")
    try:
        with open(path, encoding="utf-8") as lines:
            return command.strip() in {line.strip() for line in lines if line.strip() and not line.startswith("#")}
    except OSError:
        return False


def decide(event):
    command = str((event.get("tool_input") or {}).get("command") or "")
    if not needs_approval(command) or approved_here(command):
        return None
    if event.get("permission_mode") in MODES_THAT_ASK:
        return "ask", "This command reaches another server and may change it. Read it before you approve."
    return "deny", (
        "This command reaches another server and may change it, so a person has to run or approve it, and "
        "this permission mode may not ask them. Do not look for another way to run it. Show the user the exact "
        "command in a code block, say what it changes, and let them run it or switch to the default mode.")


# Where the documentation says that a hook's "ask" reaches a person (code.claude.com/docs/en/hooks,
# December 2026). In "bypassPermissions" and "plan" commands may run without a prompt, "dontAsk" never
# prompts, and a mode added later is unknown: those get "deny".
MODES_THAT_ASK = {"default", "acceptEdits", "auto"}

if __name__ == "__main__":
    try:
        decision = decide(json.load(sys.stdin))
    except Exception as error:  # exit code 2 stops the command; any other code would let it run
        print(f"The approval hook failed, so the command was stopped: {error!r}", file=sys.stderr)
        sys.exit(2)
    if decision:
        print(json.dumps({"hookSpecificOutput": {
            "hookEventName": "PreToolUse",
            "permissionDecision": decision[0],
            "permissionDecisionReason": decision[1],
        }}))
