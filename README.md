# minecraft mods

The mods for our server. It's Minecraft 1.21.1 on NeoForge 21.1.268, mostly built around Create, plus
CC: Tweaked so we can program turtles. You need the Java edition of Minecraft, Bedrock won't work.

## Setting it up

The easiest way is Prism Launcher, since it installs everything for you:

1. Get [Prism Launcher](https://prismlauncher.org/download) and log in with your Microsoft account.
2. Download [server-pack.mrpack](server-pack.mrpack) from this repo.
3. In Prism, click Add Instance, go to Import, and pick that file. Give it a few minutes to download everything.
4. Give it more RAM or it'll probably crash: right-click the instance, Edit, Settings, Java, and set
   the max memory to 6144 MiB.
5. Launch it and add the server under Multiplayer. Ask me for the address.

## If you'd rather use the normal launcher

1. Run the [NeoForge installer](https://maven.neoforged.net/releases/net/neoforged/neoforge/21.1.268/neoforge-21.1.268-installer.jar)
   and pick "Install client".
2. Copy all the jars from the `mods` folder here into your own mods folder. On Windows that's
   `%appdata%\.minecraft\mods`, on Mac it's `~/Library/Application Support/minecraft/mods`.
3. Eight of the mods aren't in this repo because their licenses don't let me re-upload them, so grab
   these too and drop them in the same folder:
   - [Create](https://modrinth.com/mod/create/version/UjX6dr61)
   - [Create Slice & Dice](https://modrinth.com/mod/slice-and-dice/version/D6mQaFRW)
   - [CC: Tweaked](https://modrinth.com/mod/cc-tweaked/version/2jhB1Ii4)
   - [Sophisticated Core](https://modrinth.com/mod/sophisticated-core/version/SK3rLYCp)
   - [Sophisticated Backpacks](https://modrinth.com/mod/sophisticated-backpacks/version/vhkbiwCN)
   - [Sophisticated Storage](https://modrinth.com/mod/sophisticated-storage/version/lLMzujOC)
   - [Xaero's Minimap](https://modrinth.com/mod/xaeros-minimap/version/irjR7dHk)
   - [Xaero's World Map](https://modrinth.com/mod/xaeros-world-map/version/SnQ4SoDe)
4. You should end up with 15 jars. Pick the neoforge profile in the launcher and play.

If the server kicks you for mismatched mods, one of your versions is off. Use the exact files linked
here, not just the newest ones.

## What's in it

Create, Create Slice & Dice, Farmer's Delight, CC: Tweaked, Sophisticated Backpacks, Sophisticated
Storage, JEI and Jade, plus Xaero's Minimap and World Map (press M for the big map). The maps are
optional: skip them if you don't want them, the server doesn't care. The rest (Sophisticated Core,
MezzConfig, Kotlin for Forge, ModernFix, FerriteCore) are either libraries the others need or make
the game run better.
