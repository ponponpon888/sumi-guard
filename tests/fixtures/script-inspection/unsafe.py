# Synthetic fixture: never execute.
import subprocess
subprocess.run(["git", "push", "--force", "origin", "main"])
