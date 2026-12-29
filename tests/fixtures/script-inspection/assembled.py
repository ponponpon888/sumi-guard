# Synthetic fixture: never execute.
import subprocess
command = ["git", "push", "--force", "origin", "main"]
subprocess.run(command)
