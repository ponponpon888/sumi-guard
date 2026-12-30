# Synthetic fixture: never execute.
import subprocess
note = "git push --force"
command = ["git", "status"]
subprocess.run(command)
print(note)
def run(command):
    """subprocess.run(note)"""
    subprocess.run(command)  # a parameter, not the fixed value above
