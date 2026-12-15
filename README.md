# FnMacAssistant

> [!NOTE]
> *Epic added sideload checks to Fortnite with v40.20, which makes it impossible for us to natively play on Mac. While you might reach the lobby, the server will kick you after a few seconds. We're actively looking for a fix, but consider using Cloud Gaming (GeForce Now, Xbox Cloud, Amazon Luna...) or playing on another device in the meantime.*


Welcome to FnMacAssistant! An easy to use assistant that helps you download the latest Fortnite IPA and applies the necessary patches for it to work properly.<br>
<img width="1012" height="674" alt="Screenshot of FnMacAssistant v2.0" src="https://github.com/user-attachments/assets/55ba74e0-f045-4486-9f27-2442fda7b0a4" />


## Discord
Join the official Fortnite Mac discord here: https://discord.gg/nfEBGJBfHD

## Support me
If you found this program useful and want to support me, consider using my Support a Creator Code in Fortnite!

`Isacucho`

You can also support me through buy me a coffee! 

<a href="https://www.buymeacoffee.com/Isacucho" target="_blank"><img src="https://cdn.buymeacoffee.com/buttons/default-orange.png" alt="Buy Me A Coffee" height="41" width="174"></a>


## Requirments
- A valid Apple ID
-  Mac must have an M series chip. (Fortnite mobile will never work on an Intel Mac)
- MacOS 15.1 or later 
> [!NOTE]
> Fortnite on MacOS 26.4+ will not work on the clean IPA. Use regular or tweaked instead

## Guide

FnMacAssistant 3 uses a top tab bar with three tabs (`⌘1`–`⌘3`). The app opens on Home by default (change it in Settings > Open on startup):

| Tab | What it does |
|---|---|
| Home | Launcher banner with the installed and App Store versions and one primary button that follows your install (Play, Install or Update, which opens the Dashboard), Show in Finder, the FAQ shortcut, community links and credits. |
| Dashboard | Installed and App Store versions, installation method (direct install, sideloading or IPA export), tweak selection and IPA source (App Store, saved IPA or a local file). |
| Data | Moves or cleans Fortnite game data. |

FAQ and Console are in the top bar and in the menu bar (`Help` and `View`). Settings open in a standard Settings window (`⌘,`). The `Patch` tool for sideloaded copies is available from the app icon menu when advanced tools are enabled in Settings. Credits and community links are on Home and in the `Credits` button at the bottom of the window.

macOS integration:

- Drag an `.ipa` onto the window, or use `Install IPA from File…` (`⌘O`), to open the Dashboard with it as the IPA source.
- The `Fortnite` menu and the Dock menu have `Play Fortnite` and `Show Fortnite in Finder`.
- Active installs show progress on the Dock icon and keep the Mac from going to sleep. A badge appears when a FnMacAssistant update is available.
- Notifications for finished Dashboard tasks and Fortnite updates (toggle in Settings).
- Shortcuts and Spotlight actions: `Play Fortnite`, `Open FnMacAssistant Home` and `Open Fortnite Dashboard`.

> [!NOTE]
> To get full app functionality, you need to give FnMacAssistant Full Disk Access.
>
>Go to `System Settings > Privacy & Security > Full Disk Access` and toggle 'FnMacAssistant.app' on, or add it if it isn't listed.

### Option A: Direct install

1. Download [FnMacAssistant](https://github.com/isacucho/FnMacAssistant/releases/latest) and drag it to your Applications folder.
2. Open FnMacAssistant. On the `Dashboard`, click `Setup…` and choose `Direct Install`. Setup installs IPATool and UnfairPlay to download and decrypt Fortnite from the App Store (this needs an Apple ID). With a decrypted IPA you already have, no Apple ID is needed.
3. Choose the IPA source (latest from the App Store, a saved IPA or `Choose IPA File…`) and the tweaks, then click `Install`.
4. When the status bar shows the task finished, press `Play` on Home (or `Fortnite > Play Fortnite`). Fortnite downloads its game data in game on first launch.

Direct install copies are signed locally and do not use the sideload patch.

### Option B: Sideload (Sideloadly or PlumeImpactor)

1. Download and install [Sideloadly](https://sideloadly.io/) or [PlumeImpactor](https://github.com/claration/Impactor/releases/latest).
2. Get a decrypted IPA: in FnMacAssistant, choose `Export IPA` in the Dashboard `Setup…` and export one, or use an IPA you already have.
3. Open your sideloading app of choice and log in with your Apple ID.
4. Drag and drop the IPA. Make sure to select your Mac (`Apple Silicon` on Sideloadly and `[LOCAL] This Mac` on Impactor) and click Install/Start.
5. Wait for the installation to complete, then go back to FnMacAssistant, open `Patch` from the app icon menu and click `Apply Patch`. \
(NOTICE: you might need to go to Privacy & Security and click `Open Anyway`)
6. Open Fortnite and let it download its game data in game.

Direct install will not replace a sideloaded `/Applications/Fortnite.app`. Remove it first if you want to switch to direct install.

### Building from source

Direct install needs the `Fortnite.app` launcher template and compatibility dylibs from [FnMacInstaller](https://github.com/JustPatrox/FnMacInstaller). The Xcode target has a `Build Installer Template` Run Script phase that runs `Scripts/build-installer-template.sh`, which compiles them from the FnMacInstaller sources into `FnMacAssistant.app/Contents/Resources/Fortnite.app`.

- Clone FnMacInstaller next to this repository (`../FnMacInstaller`) or set `FNMAC_INSTALLER_DIR` to its path.
- If the sources are missing, the build prints a warning and direct install reports that the template is missing.
- `ENABLE_USER_SCRIPT_SANDBOXING` is disabled for the target so the script can read the FnMacInstaller sources.

The tested IPA registry, its signatures and the update public keys are bundled from `FnMacAssistant/Modules/Installer/Resources`. Installer identifiers (`local.fnmacinstaller.*`) are kept unchanged.


## FAQ

### I'm getting a connection / storage error while downloading the game files! What should I do?

Fortnite downloads its game data in game the first time it opens.

1. Make sure Fortnite is installed from the Dashboard or patched with the Patch tool.
2. Open Fortnite and let it finish downloading its content. Keep the window open until the download completes.
3. If the error persists, reinstall it from the Dashboard (direct install copies) or apply the patch again (sideloaded copies).

### How do I update the game
Direct install copies (Dashboard):

1. The Dashboard shows the installed and the latest App Store versions.
2. Choose `Latest from the App Store` (or an updated IPA file) and click `Install`. The existing Fortnite.app is replaced and game data is kept.

Sideloaded copies (Patch section):

1. Download the updated IPA.
2. Install it through PlumeImpactor or Sideloadly using the same Apple ID you used previously.
3. On FnMacAssistant, open 'Patch' from the app icon menu and click on 'Apply Patch'.
4. If prompted, go to 'System Settings > Privacy & Security', scroll down and click on 'Open Anyway'.

### Error: “Fortnite” cannot be opened because the developer did not intend for it to be run on this Mac.

This error might appear 7 days after you first installed a sideloaded copy, because sideloaded apps expire every 7 days. Copies installed with direct install from the Dashboard are signed locally and do not expire. To fix a sideloaded copy:

1. Delete Fortnite.app from Applications.
2. Reinstall the IPA using Sideloadly or PlumeImpactor.
3. Patch using FnMacAssistant.
4. Open Fortnite.

### FnMacAssistant cannot find Fortnite's container
Grant Full Disk Access to FnMacAssistant:
1. System Settings > Privacy & Security > Full Disk Access.
2. Add FnMacAssistant and enable it.
3. Restart FnMacAssistant and patch again.

### Fortnite keeps crashing even after patching
This usually means that you're MacOS version is not supported. Please update your mac and try again.


### What is the difference between the various IPAs?

**Clean IPA** 

The clean IPA (Fortnite-XX.XX_Clean.ipa) is the decrypted IPA as-is, no modifications whatsoever. Useful when trying to debug, but it may cause some issues like black bars.

**Regular IPA** 

The regular IPA (Fortnite-XX.XX.ipa) contains the following tweaks:
- MacOS Fullscreen Patch
- Removed device restriction
- Allows editing files from the Files app
- Lowered minimum iOS version to iOS 10


**Tweak IPA**

The tweak IPA (Fortnite-XX.XX+Tweak.ipa) comes bundled with the FnMacTweak made by rt2746. In addition to the tweaks mentioned on the regular IPA, this one also contains:
- Toggle pointer locking with Left Option key (unlocked by default on game load)
- Unlocks 120 FPS option (requires 120Hz display for full effect)
- Unlocks graphic preset selection (Low, Medium, High, Epic; 120 FPS sets to Medium)
- Custom options menu (press P) for mouse sensitivity adjustments
- Mouse interaction with mobile UI
- Use external storage for game data [See The Guide](./USE_EXTERNAL_DRIVE.md) (requires FnMacAssistant v1.5.0+ and FnMacTweak v1.0.3+)


You can download the standalone tweak or build it yourself on the project's [Github page](https://github.com/KohlerVG/FnMacTweak) .


If you have any questions that are not in here, join the [Fortnite Mac discord server](https://discord.gg/nfEBGJBfHD) and I'll be happy to answer your questions over there!




## Credits:

- [rt-someone](https://github.com/rt-someone) and [KohlerVG](https://github.com/KohlerVG) for [FnMacTweak](https://github.com/KohlerVG/FnMacTweak)
- [VictorWads](https://github.com/victorwads) for external drive support
- [JustPatrox](https://github.com/JustPatrox) for [FnMacInstaller](https://github.com/JustPatrox/FnMacInstaller), used for direct install
- [Jasonsika](https://jasonsika.com/) for the app icon
- [xnetcat](https://github.com/xnetcat) for MacOS 26.4 support
