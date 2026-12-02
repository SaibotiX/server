# check.py — the test of the trial's contained room, run by the server's command as the room's test service
# (trial/trial.sh): beside the room, in the same namespace, it asks the room for its name.
import sys
import urllib.request

try:
    body = urllib.request.urlopen("http://127.0.0.1:8100/beta/", timeout=5).read().decode().strip()
except OSError:
    body = ""
if body == "beta":
    print("PASS beta answers its name inside its namespace")
    sys.exit(0)
print("FAIL beta did not answer its name")
sys.exit(1)
