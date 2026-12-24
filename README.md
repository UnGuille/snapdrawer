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
- **Point at the panel and press Space** to search your folders or type the name of a new one. `Enter` selects, numbers 1 to 9 select directly, and `Esc` sends it to the folder of the month.
- **Do nothing** and after 6 seconds it goes to the folder of the month (`2026-12`).

The panel never interrupts your typing: it only uses the keyboard while the mouse is over it, or after you click it. Folders are created inside `Pictures\Screenshots`, where Windows saves screenshots.

### Keep saving in the same folder

In class all morning? After saving a screenshot, click **Keep here**: the next ones go straight to that folder, with only a small notice, until you change it.

- **Switch folders:** click the icon next to the clock and pick another one.
- **Stop:** click the icon → **Turn off**, or use **Turn off** in the notice.
- **Just this one goes elsewhere:** click **Change** in the notice.

You can also use the pin next to each folder in the list, or `F3`. The icon next to the clock shows the folder in use, and it is remembered after a restart.

### Emojis and colors

Give each folder an emoji and a color to spot it at a glance: **right-click a folder** in the panel, or press `F2` in the list. You can also do it at any time from the icon next to the clock → **Customize folders**.

The color paints the folder's name. Pick one of the 8 presets, or **+** for any color you want: drag, or type or paste its code (`#FF8000`).

Search emojis in English or Spanish, or paste any with `Ctrl + V`. They only show in SnapDrawer; your folders in Windows don't change.

### Lots of folders

With more than 6 folders the list has two columns; with more than 16, the 6 most recent go first and the rest from A to Z. The search ignores accents (`musica` finds `Música`).

### Older screenshots

From the icon next to the clock you can also **organize your older screenshots** by month, and undo it.

## Updates

SnapDrawer looks for a new version once a day. If there is one, it tells you and installs it when you click **Update**. You can also look for it from the icon → **Check for updates**.

Your settings (key, seconds and folder) survive updates: they are in the icon → **Settings**. After changing them, use **Reload**.

## Privacy

Your screenshots never leave your computer. The app only connects to GitHub to find out whether there is a new version and to download it.

## Publishing a new version (for maintainers)

Edit `SnapDrawer.ahk`, try it, and open `Publish.cmd`. It asks for the version and what changed, checks that the script opens, pushes it and creates the release everyone receives.
