# Synthetic fixture: never execute.
import subprocess
from subprocess import run as start
BASE = ["git", "push"]
def overwrite(remote):
    command = BASE + [
        "--force"]
    start(command + [remote], check=True)
