# Hosting on Google Cloud

The server only runs while people are playing. There are two VMs:

- **The server** (`minecraft`, an `e2-standard-2` with 8 GB, Ubuntu 24.04, Java 21, NeoForge). After
  15 minutes with nobody online it saves the world and powers itself off.
- **The doorman** (`minecraft-door`, an `e2-micro`, which Google's free tier covers). It holds the
  public address and is always on. While the server is off, the server list shows "Asleep. Join to
  wake it up!", and joining starts the server and tells you to try again in about 2 minutes. Once
  the server is up, the doorman passes traffic straight through.

`server.sh` sets everything up and runs it. On the VMs, `startup.sh` installs and runs the server,
and `door-startup.sh` installs `door.py`, the doorman.

## Setting it up

1. Install the [gcloud CLI](https://cloud.google.com/sdk/docs/install) and run `gcloud auth login`.
2. Make a project with billing turned on, in the [console](https://console.cloud.google.com/projectcreate).
3. `cp scripts/gcp/config.env.example scripts/gcp/config.env` and fill in `PROJECT` and `ZONE`. For
   the doorman to be free, the zone has to be in `us-east1`, `us-central1` or `us-west1`.
4. `scripts/gcp/server.sh create`, then `scripts/gcp/server.sh logs` to watch the first boot.
5. Point your domain at `scripts/gcp/server.sh ip` (an `A` record; on Cloudflare, set it to DNS only).
6. Make yourself an op: `scripts/gcp/server.sh cmd op <name>`. Anyone with a Java account can join;
   to lock it down again, run `cmd whitelist on` and then `cmd whitelist add <name>` for each player.

Setting this up means accepting the [Minecraft EULA](https://aka.ms/MinecraftEULA): `startup.sh`
writes `eula=true` for you.

## Day to day

| Command | What it does |
| --- | --- |
| `server.sh status` | Shows whether the server and the doorman are on |
| `server.sh start` / `stop` | Starts or stops the server by hand (joining also starts it) |
| `server.sh update` | Pushes the pack, icon, tagline and scripts; restarts the server if it's on |
| `server.sh cmd <command>` | Types a command into the server console (server must be on) |
| `server.sh logs` / `logs door` | Follows the server's log, or the doorman's |
| `server.sh ip` | Prints the address to give people |

The server icon is `server-icon.png` (64×64 PNG) and the tagline is `motd.txt` (`§` colour codes
work). Change either, then run `server.sh update`. Both stay on your computer: git ignores them.
Set `IDLE_MINUTES` in `config.env` to change how long the server waits before turning off (`0`
keeps it on).

## Cost

You pay for the server only while it runs: about $0.07 an hour. On top of that, about $4 a month
covers the disk and snapshots, and possibly about $3 a month for the doorman's IP. At about
3 hours of play a day, that's roughly $10–14 a month. A budget alert emails the billing account's
admins at 50%, 90% and 100% of $15 a month.

## Backups

The server's disk is snapshotted every day at 04:00 UTC, and each snapshot is kept for 7 days. To
restore one, make a new disk from it in the console (Compute Engine, Snapshots) and swap it in as
the server VM's boot disk. Deleting the VM keeps its disk.
