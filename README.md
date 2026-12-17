# Meticulous Dial - Met Mods

**Unofficial.** Met Mods are not made, tested or supported by Meticulous.

### TLDR
You can install Met Mods to your machine by executing this script in powershell from a PC on the same network as your machine. However I recommend you do read below to understand how this works, and the features you'll be gaining.

```powershell
irm https://raw.githubusercontent.com/mfleyfel/meticulous-dial/main/install-met-mods.ps1 -OutFile install-met-mods.ps1
powershell -ExecutionPolicy Bypass -File .\install-met-mods.ps1
```

### What is it

I built Met Mods to add features I wanted to see, and maybe because I'm a little impatient :/
All features of Met Mods can be enabled or disabled from the Experimental menu of your meticulous as you see fit. If you disable them all, your machine will match stock.

Below is a list of the available features, grouped by the menu items you'll find on your machine under the "Experimental" menu after the install.

- **scale 0.01 g**: This changes scale accuracy from the default 0.1 to 0.01. Being an Acaia scale this is supported, but of course there is a fair bit of noise at this precision. I like it, you may not. This enables .01 when weighing through the inbuilt scale, NOT when pulling a shot.
- **double tare**: Personally, I find holding the tare button down a bit slow. This allows a simple double tap to open and close the full screen scale. You can still feel free to hold it down with this enabled if you enjoy the little animation.
- **vessels**: The feature I mostly built this for. Sometimes I'm lazy, sometimes I'm suspicious of a bean being stuck in the grinder and didn't pre-tare. You can add multiple vessels through the menu, and their weights will be recorded. When using the scale, it will sense if you've placed a saved vessel and automatically subtract its weight without needing to tare. It matches based on vessel weight and gives leeway of 50g for beans. It indicates if it's matching to a vessel, and a twist of the knob will disable it in case it's incorrect. This feature also automatically displays the scale if you place a saved vessel after selecting a profile.
- **Profile Features**: This is mostly a convenience feature. Rather than having to adjust variables by going into the options menu prior to starting to heat, you can now find all the available variables in the menu as your machine is heating. Just scroll down to adjust. You can save your changes there, or save them and make further adjustments after the shot. Simply hold the knob when the graph is displayed after pulling, and a menu will open allowing you to make more adjustments or save. I also removed 'Brew now' and replaced it with a long press on "Push to brew". This feature also comes with an extra grey needle when a shot is pulling to show pressure of your previous shot.

### Install

I've supplied a script in this repo to hopefully make installation easy, though it must be done on a windows PC on the same network as your machine.

On the machine, turn on SSH in config → Advanced Settings. Also take note of the ROOT PASSWORD as you'll need it.

There are two ways to install Met Mods. You can [download the script](install-met-mods.ps1)
yourself (use the Download raw file button), then right-click it and choose Run with
PowerShell. Or you can run the commands below in PowerShell, to download and execute the script autoamtically.

```powershell
irm https://raw.githubusercontent.com/mfleyfel/meticulous-dial/main/install-met-mods.ps1 -OutFile install-met-mods.ps1
powershell -ExecutionPolicy Bypass -File .\install-met-mods.ps1
```

The script will download the latest Met Mods to your
PC, check the download, then sends it to your machine and installs it there.
It won't install if the machine is in use.

### Things to note

- Met Mods is built from Meticulous' "beta" release. If you're using stable this may introduce some new official features, enjoy. The script will let you know if this is the case.
- Every time Meticulous releases an update, I need to merge those latest changes into my release here. If you install Met Mods before I've updated it with the latest release, you will be warned that you will be installing an older version. You can choose to do so, or wait for me to fix it up.
- Whenever Meticulous releases a new version it will overwrite Met Mods with stock. You'll then need to re-install Met Mods using the script above to get the Met Mods feature set back. It'll probably be easier for you if you let it save your password... Or ask Meticulous to officially implement any features you enjoy ;)
