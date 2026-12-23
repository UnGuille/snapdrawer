# SnapDrawer

**Every screenshot in its place.** Take a screenshot on Windows, pick a folder in a small panel, done. If you don't pick one, it goes to the folder of the month on its own.

Made with [AutoHotkey v2](https://www.autohotkey.com/) for Windows 11, in English or Spanish.

## Install

1. Install [AutoHotkey v2](https://www.autohotkey.com/).
2. Download [**SnapDrawer.ahk**](https://github.com/UnGuille/snapdrawer/releases/latest/download/SnapDrawer.ahk) and keep it in a folder of yours, for example `Documents\SnapDrawer`.
3. Double-click it. A red icon appears next to the clock.
4. Right-click the icon → **Start with Windows**, so it is always on.

Snipping Tool must have the option to automatically save screenshots turned on (it is by default).

## Use

Take screenshots as usual, for example with `Win + Shift + S`. In the panel:

- **Click a folder** to save the screenshot there.
- **Press Space** to search your folders or type the name of a new one. `Enter` selects, numbers 1 to 6 select directly, and `Esc` sends it to the folder of the month.
- **Do nothing** and after 6 seconds it goes to the folder of the month (`2026-12`).

The panel never takes focus away from your game or app. Folders are created inside `Pictures\Screenshots`, where Windows saves screenshots.

From the icon next to the clock you can also **organize your older screenshots** by month, and undo it.

## Updates

SnapDrawer looks for a new version once a day. If there is one, it tells you and installs it when you click **Update**. You can also look for it from the icon → **Check for updates**.

Your settings (key, seconds and folder) survive updates: they are in the icon → **Settings**. After changing them, use **Reload**.

## Privacy

Your screenshots never leave your computer. The app only connects to GitHub to find out whether there is a new version and to download it.

## Publishing a new version (for maintainers)

Edit `SnapDrawer.ahk`, try it, and open `Publish.cmd`. It asks for the version and what changed, checks that the script opens, pushes it and creates the release everyone receives.
