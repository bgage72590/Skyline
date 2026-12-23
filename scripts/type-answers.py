#!/usr/bin/env python3
"""Runs a command in a terminal and types answers into it, for scripts that only ask when they have one.

Usage: type-answers.py "y n" command [argument ...]
Prints what the terminal showed and exits with the command's own exit code. The shell tests use it.
"""
import os
import pty
import sys

answers, command = sys.argv[1].split(), sys.argv[2:]
pid, terminal = pty.fork()
if pid == 0:
    os.execv(command[0], command)
os.write(terminal, "".join(answer + "\n" for answer in answers).encode())
while True:
    try:
        data = os.read(terminal, 4096)
    except OSError:  # how Linux says the terminal closed
        break
    if not data:
        break
    os.write(1, data)
status = os.waitpid(pid, 0)[1]
sys.exit(os.WEXITSTATUS(status) if os.WIFEXITED(status) else 1)
