"""Run a command on a pseudo terminal and type one answer, as a person would.

usage: at-terminal.py ANSWER COMMAND [ARGUMENT...]

Cursor position questions (ESC [6n) are answered like a real screen does.
Without a reply, PowerShell waits seconds for each of them. The answer is typed
once the prompt, a line that ends with ": ", is on the screen.
"""
import os
import pty
import select
import sys
import time

QUESTION = b'\x1b[6n'
answer, command = sys.argv[1], sys.argv[2:]
pid, terminal = pty.fork()
if pid == 0:
    os.execvp(command[0], command)
screen, replied, typed = b'', 0, False
limit = time.monotonic() + 60
while time.monotonic() < limit:
    if select.select([terminal], [], [], 0.2)[0]:
        try:
            chunk = os.read(terminal, 4096)
        except OSError:  # Linux reports the end of the terminal this way.
            break
        if not chunk:
            break
        screen += chunk
        while screen.count(QUESTION) > replied:
            os.write(terminal, b'\x1b[1;1R')
            replied += 1
    elif not typed and screen.replace(QUESTION, b'').endswith(b': '):
        os.write(terminal, answer.encode() + b'\r')
        typed = True
else:
    os.kill(pid, 9)
sys.stdout.buffer.write(screen.replace(QUESTION, b''))
sys.stdout.flush()
sys.exit(os.waitstatus_to_exitcode(os.waitpid(pid, 0)[1]) & 255)
