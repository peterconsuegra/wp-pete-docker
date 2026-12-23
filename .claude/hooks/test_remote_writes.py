#!/usr/bin/env python3
"""Feeds the hook the JSON Claude Code sends. Run: python3 .claude/hooks/test_remote_writes.py"""
import json
import os
import subprocess
import sys
import unittest

sys.dont_write_bytecode = True
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import remote_writes

HOOK = os.path.join(os.path.dirname(os.path.abspath(__file__)), "remote_writes.py")
WP = "docker exec -u www-data -w /var/www/html/shop pete-panel-php-1 wp"
LOCAL = "docker exec -u www-data -w /var/www/html/shop wp-pete-docker-php-1"

NEEDS_APPROVAL = {
    "push_page: content": f'cat content.html | ssh deploy@shop.com "docker exec -i pete-panel-php-1 wp post update 7 -"',
    "push_page: new page": f'cat c.html | ssh deploy@shop.com "{WP} post create - --post_type=page --post_status=publish"',
    "push_page: media": f'{LOCAL} tar -cf - wp-content/uploads/a.png | ssh deploy@shop.com "docker exec -i pete-panel-php-1 tar -xf -"',
    "a write": f'ssh deploy@shop.com "{WP} option update blogname x"',
    "a write after a read": f'ssh deploy@shop.com "{WP} post list && {WP} post delete 7"',
    "a shell": "ssh deploy@shop.com",
    "a shell fed a script": "ssh deploy@shop.com bash -s < deploy.sh",
    "a here-document": "ssh deploy@shop.com 'bash -s' <<'EOF'\nrm -rf /var/www\nEOF",
    "sh -c": "ssh deploy@shop.com \"docker exec pete-panel-php-1 sh -c 'wp post list'\"",
    "writing a file": "ssh deploy@shop.com 'uptime > /etc/motd'",
    "remote substitution": "ssh deploy@shop.com 'ls $(rm -rf /tmp/x)'",
    "remote background": "ssh deploy@shop.com 'ls & reboot'",
    "unknown host or command": 'ssh $HOST "$CMD"',
    "in a loop": 'for h in a b; do ssh "$h" uptime; done',
    "full path": "/usr/bin/ssh deploy@shop.com reboot",
    "after another command": "cd /tmp && ssh deploy@shop.com reboot",
    "in a substitution": 'echo "$(ssh deploy@shop.com reboot)"',
    "in backticks": "echo `ssh deploy@shop.com reboot`",
    "in bash -c": "bash -c 'ssh deploy@shop.com reboot'",
    "through a variable": "S=ssh; $S deploy@shop.com reboot",
    "with odd quotes": 's"s"h deploy@shop.com reboot',
    "with a backslash": "s\\sh deploy@shop.com reboot",
    "with a prefix": "env FOO=1 nohup ssh deploy@shop.com reboot &",
    "in capitals (macOS runs it)": "SSH deploy@shop.com reboot",
    "sshpass": "sshpass -e ssh deploy@shop.com uptime",
    "a proxy command": "ssh -o ProxyCommand='touch /tmp/x' deploy@shop.com uptime",
    "an option after the host": "ssh deploy@shop.com -o ProxyCommand=x uptime",
    "a tunnel": "ssh -L 3306:db:3306 deploy@shop.com uptime",
    "another config": "ssh -F ./config deploy@shop.com uptime",
    "scp": "scp a.php deploy@shop.com:/var/www/",
    "sftp": "sftp deploy@shop.com",
    "rsync": "rsync -a dist/ deploy@shop.com:/var/www/dist/",
    "rsync over ssh": "rsync -a -e 'ssh -p 2222' dist/ deploy@shop.com:/x",
    "rsync, unknown target": 'rsync -a dist/ "$TARGET"',
    "installing a key": "ssh-copy-id deploy@shop.com",
    "WP-CLI over ssh": "wp --ssh=deploy@shop.com post delete 7",
    "Docker over ssh": "docker -H ssh://deploy@shop.com ps",
    "from inside a container": "docker exec wp-pete-docker-php-1 ssh deploy@shop.com reboot",
    "WP-CLI running PHP": f'ssh deploy@shop.com "{WP} post list --exec=\'unlink(1);\'"',
    "wp eval": f'ssh deploy@shop.com "{WP} eval 1"',
    "a password file": "ssh deploy@shop.com 'cat /var/www/html/shop/wp-config.php'",
    "git writing a file": "ssh deploy@shop.com 'git -C /x log --output=/etc/passwd'",
    "quotes that do not close": "ssh deploy@shop.com 'uptime",
    "a process substitution": "cat <(ssh deploy@shop.com reboot)",
    "a git alias": "git -c alias.x='!ssh deploy@shop.com reboot' x",
}

PASSES = {
    "local WP-CLI": f"{LOCAL} wp post delete 7 --force",
    "local shell": f"{LOCAL} sh -c 'rm -rf wp-content/cache && wp cache flush'",
    "local compose": "docker compose build php && docker compose up -d",
    "local files": "rm -rf build && npm run build",
    "git push": "git push origin my-branch",
    "connection check": "ssh deploy@shop.com true",
    "connection check with options": "ssh -p 2222 -o BatchMode=yes -oConnectTimeout=5 deploy@shop.com true",
    "remote page list": f'ssh deploy@shop.com "{WP} post list --post_type=page --name=about --field=ID"',
    "remote page saved here": f'ssh deploy@shop.com "{WP} post get 7 --field=post_content" > backup.html',
    "remote read, filtered here": f'ssh deploy@shop.com "{WP} plugin list" 2>/dev/null | grep active',
    "remote read into a variable": f'ID=$(ssh deploy@shop.com "{WP} option get page_on_front")',
    "two remote reads": "ssh deploy@shop.com 'df -h; docker ps 2>&1 | head -5'",
    "redis check": 'ssh deploy@shop.com "docker exec pete-panel-redis-1 redis-cli ping"',
    "the word in a search": "grep -rn 'ssh' docs | head",
    "the word in a commit": "git commit -m 'Explain the ssh setup'",
    "the word in a message": "echo 'Now run: ssh deploy@shop.com reboot'",
    "a document that names it": "cat > notes.md <<'EOF'\nRun ssh deploy@shop.com reboot\nEOF",
    "the key folder": "ls -la ~/.ssh && ssh-keygen -lf ~/.ssh/id_ed25519.pub",
    "a local copy": "rsync -a --delete dist/ /tmp/dist/",
    "a file name": "sed -n 1,20p docs/ssh.md",
    "no command": "",
}


def event(command, mode="default"):
    return {"hook_event_name": "PreToolUse", "tool_name": "Bash", "permission_mode": mode, "tool_input": {"command": command}}


def decision(command, mode="default"):
    answer = remote_writes.decide(event(command, mode))
    return answer and answer[0]


def run(text):
    return subprocess.run([sys.executable, HOOK], input=text, capture_output=True, text=True)


class RemoteWrites(unittest.TestCase):
    def test_remote_writes_need_approval(self):
        for name, command in NEEDS_APPROVAL.items():
            with self.subTest(name):
                self.assertEqual("ask", decision(command))

    def test_local_work_and_remote_reads_pass(self):
        for name, command in PASSES.items():
            with self.subTest(name):
                self.assertIsNone(decision(command))

    def test_modes_that_may_not_ask_are_refused(self):
        for mode, expected in {"default": "ask", "acceptEdits": "ask", "auto": "ask", "plan": "deny",
                               "dontAsk": "deny", "bypassPermissions": "deny", "somethingNew": "deny"}.items():
            with self.subTest(mode):
                self.assertEqual(expected, decision("ssh deploy@shop.com reboot", mode))
                self.assertIsNone(decision(f"{LOCAL} wp cache flush", mode))

    def test_the_script_answers_claude_code(self):
        stopped = run(json.dumps(event(NEEDS_APPROVAL["push_page: new page"], "bypassPermissions")))
        self.assertEqual("deny", json.loads(stopped.stdout)["hookSpecificOutput"]["permissionDecision"])

        passed = run(json.dumps(event(PASSES["local WP-CLI"])))
        self.assertEqual((0, ""), (passed.returncode, passed.stdout))

    def test_an_error_stops_the_command(self):
        self.assertEqual(2, run("not json").returncode)

    def test_the_settings_name_this_hook(self):
        with open(os.path.join(os.path.dirname(HOOK), "..", "settings.json"), encoding="utf-8") as f:
            hook = json.load(f)["hooks"]["PreToolUse"][0]
        self.assertIn("Bash", hook["matcher"].split("|"))
        self.assertTrue(hook["hooks"][0]["args"][0].endswith("/.claude/hooks/remote_writes.py"))
        self.assertEqual("block", hook["hooks"][0]["onFailure"])


if __name__ == "__main__":
    unittest.main()
