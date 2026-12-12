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

FnMacAssistant 3 has a left navigation rail with these sections:

| Section | What it does |
|---|---|
| Home | Hero banner with one primary button that follows your setup (Download IPA, Install, Apply Patch or Play) and a library of installed and available builds. |
| Install | Installs a Fortnite IPA directly as `/Applications/Fortnite.app` (FnMacInstaller engine): IPA source list, install from file, compatibility profile, optional dylibs, repair and runtime updates. |
| Downloads | IPA download list and download folder. Active downloads also appear in the bottom download tray. |
| Patch | Sideload patch for copies installed with Sideloadly or PlumeImpactor. |
| Data Manager | Moves or cleans Fortnite game data. |
| FAQ / Settings | Help and app preferences. |

> [!NOTE]
> To get full app functionality, you need to give FnMacAssistant Full Disk Access.
>
>Go to `System Settings > Privacy & Security > Full Disk Access` and toggle 'FnMacAssistant.app' on, or add it if it isn't listed.

### Option A: Install section (no Apple ID needed)

1. Download [FnMacAssistant](https://github.com/isacucho/FnMacAssistant/releases/latest) and drag it to your Applications folder.
2. Open FnMacAssistant and go to `Install`.
3. Pick a tested IPA in `IPA Sources` and click `Download & Install`, or click `Install IPA…` to use an IPA you already downloaded. The Home `Install` button does the same with the IPA from the download tray.
4. Optionally pick a compatibility profile and add optional dylibs before installing.
5. When the tray shows the job finished, press `Play` on Home. Fortnite downloads its game data in game on first launch.

Installer-made copies are signed locally and do not use the sideload patch. The `Patch` section is disabled for them; use `Repair…` and `Check Runtime Updates` in `Install` instead.

### Option B: Sideload (Sideloadly or PlumeImpactor)

1. Download and install [Sideloadly](https://sideloadly.io/) or [PlumeImpactor](https://github.com/claration/Impactor/releases/latest).
2. Open FnMacAssistant. Navigate to `Downloads` (or use the Home button), select your desired IPA and click `Download`.
3. Open your sideloading app of choice and log in with your Apple ID.
4. Drag and drop your freshly downloaded IPA. Make sure to select your Mac (`Apple Silicon` on Sideloadly and `[LOCAL] This Mac` on Impactor) and click Install/Start.
5. Wait for the installation to complete, then go back to FnMacAssistant, open `Patch` and click `Apply Patch`. \
(NOTICE: you might need to go to Privacy & Security and click `Open Anyway`)
6. Open Fortnite and let it download its game data in game.

The Install section will not replace a sideloaded `/Applications/Fortnite.app`. Remove it first if you want to switch to the Install section.

### Building from source

The Install section needs the `Fortnite.app` launcher template and compatibility dylibs from [FnMacInstaller](https://github.com/JustPatrox/FnMacInstaller). The Xcode target has a `Build Installer Template` Run Script phase that runs `Scripts/build-installer-template.sh`, which compiles them from the FnMacInstaller sources into `FnMacAssistant.app/Contents/Resources/Fortnite.app`.

- Clone FnMacInstaller next to this repository (`../FnMacInstaller`) or set `FNMAC_INSTALLER_DIR` to its path.
- If the sources are missing, the build prints a warning and the Install section reports that the template is missing.
- `ENABLE_USER_SCRIPT_SANDBOXING` is disabled for the target so the script can read the FnMacInstaller sources.

The tested IPA registry, its signatures and the update public keys are bundled from `FnMacAssistant/Modules/Installer/Resources`. Installer identifiers (`local.fnmacinstaller.*`) are kept unchanged.


## FAQ

### I'm getting a connection / storage error while downloading the game files! What should I do?

Fortnite downloads its game data in game the first time it opens.

1. Make sure Fortnite is installed from the Install section or patched in the Patch section.
2. Open Fortnite and let it finish downloading its content. Keep the window open until the download completes.
3. If the error persists, use `Repair…` in the Install section (installer copies) or apply the patch again (sideloaded copies).

### How do I update the game
Installer copies (Install section):

1. Download the updated IPA from the Install section or Downloads.
2. Click `Install IPA…` or `Download & Install`. The existing Fortnite.app is replaced and game data is kept.

Sideloaded copies (Patch section):

1. Download the updated IPA.
2. Install it through PlumeImpactor or Sideloadly using the same Apple ID you used previously.
3. On FnMacAssistant, go to the 'Patch' section and click on 'Apply Patch'.
4. If prompted, go to 'System Settings > Privacy & Security', scroll down and click on 'Open Anyway'.

### Error: “Fortnite” cannot be opened because the developer did not intend for it to be run on this Mac.

This error might appear 7 days after you first installed a sideloaded copy, because sideloaded apps expire every 7 days. Copies installed from the Install section are signed locally and do not expire. To fix a sideloaded copy:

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
- [JustPatrox](https://github.com/JustPatrox) for [FnMacInstaller](https://github.com/JustPatrox/FnMacInstaller), used by the Install section
- [Jasonsika](https://jasonsika.com/) for the app icon
- [xnetcat](https://github.com/xnetcat) for MacOS 26.4 support
