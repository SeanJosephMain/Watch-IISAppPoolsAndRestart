This script watches IIS app pools and auto-restarts ones that have been stopped for at least 45 minutes. It keeps a JSON file of when each pool was first seen as “down,” so it doesn’t restart too quickly. Every run it:

* loads existing down timestamps
* finds app pools in “Stopped” state
* if a pool has been down ≥ 45 minutes, it tries to start it
* logs everything to `C:\logs\AppPoolRestart_YYYYMMDD.log`
* sends a Slack message with a summary
* skips everything if `C:\PATH\norestart.txt` exists
* updates the JSON so next run knows how long each pool has been down
* clears timestamps for pools that came back up manually

