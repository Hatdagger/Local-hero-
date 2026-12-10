# ClassicDesk

A classic-style desktop for Android tablets in desktop mode (monitor + keyboard + mouse).
It runs as a home screen: windows you can drag and resize, a taskbar, a Start menu, and
AIM built in (buddy list plus one window per conversation).

Built with Flutter. The AIM engine (`lib/app`, `lib/oscar`) is copied from
[Aim-for-android](https://github.com/Hatdagger/Aim-for-android). The desktop itself is in `lib/desk`.

## Getting the APK
Every push that touches `desktop/` builds it: Actions tab, **Build ClassicDesk**, artifact
**ClassicDesk-apk**. The APK is signed with `android_overlay/desk.jks`, so new builds install
over old ones.

## Switching
- Make it the home screen: Start > Choose Home Screen (or Android Settings > Default apps).
- Start > Log Off opens Android's home-app picker to go back to your normal home screen.
- The "Switch to Desktop" widget (add it on your normal home screen) opens the same picker.

## Welcome screen (lock)
A blue Welcome screen with your picture and name shows when ClassicDesk starts, when the screen
turns off, and on Win+L / Start > Lock / Run `lock`. Click your name (or press Enter) to go in.
Click your picture at the top of the Start menu (or Run `users`) to change the name, pick a
picture, add a password and hint, or turn off the start-up / screen-off lock. "Turn off
ClassicDesk" on that screen shuts down or restarts.

## Screen saver
Display Properties > Screen Saver... (or Run `screensaver`). Starts after the wait time with no
touch, mouse or keys (not while a video plays); any key, click or mouse movement ends it.
- Starfield: speed and how many stars.
- Picture Slideshow: pick a folder of your pictures, seconds per picture, shuffle, and optional
  music (one song or a folder).
- Clock, Music & Clips: a big clock and a song (or folder) playing, taking turns with short muted
  clips cut from the videos in a folder you pick (seconds per turn is adjustable). An optional
  night clips folder is used between the night hours (default 10 PM to 6 AM).
"On resume, show the Welcome screen" locks when it ends. The tablet's own screen timeout must
be longer than the wait.

## Volume
Speaker in the tray by the clock: click for a volume slider and Mute, mouse wheel over it to
step the volume, double-click (or Run `sndvol32`) for Volume Control with Media, Ringtone,
Notifications, Alarms and System side by side, right-click for Mute / Android sound settings.

## Solitaire
Space deals from the deck in the top-left corner (same as clicking it), F2 deals a new game,
Ctrl+Z undoes.

## Blackjack
Start > Blackjack, the desktop icon, or Run `blackjack` (or `21`). Four-deck shoe in the top-right
corner; the dealer stands on all 17s and Blackjack pays 3 to 2. Space (or clicking the shoe) deals
a new hand, or takes a card during a hand. H hit, S stand, D double down, P split (up to four hands;
split aces get one card each), Enter deals or stands, Up/Down raise or lower the bet between hands,
F2 starts over with 1000 chips. The bank is kept between visits.

## Shortcuts
Win+L (lock), Alt+Tab, Alt+Shift+Tab, Alt+Space (window menu: R/M/S/N/X/C, arrows + Enter when moving or
sizing), Alt+F4, Win (Start), Win+M, Shift+Win+M, Win+D, Win+R (Run), Win+E (My Computer).

Run box understands: `aim`, `blackjack`, `display`, `explorer`, `internet`, `brave`, `downloads`, `music`
(Local Hero mini player), folder paths like `/storage/emulated/0/Download`, website addresses,
and installed app names.

## File browser (My Computer)
Explorer-style windows: address bar, Icons / List / Details views, sort by clicking column
headers, cut/copy/paste, drag files between windows (hold Ctrl to copy), right-click menus,
Recycle Bin (also a drop target on the desktop), Extract All... / Extract Here for zip, rar (incl. RAR5), 7z, tar, gz, bz2, xz, iso and cab (opening one asks where to extract; passwords are asked for), F2 rename, Delete (Shift+Delete = permanently),
Backspace = back, Alt+Left/Right/Up, Ctrl+A, F5. Needs Android's "All files access" (asked once;
Tools > Allow Access to All Files). Text files open in Notepad, pictures in a viewer (with
"Set as Desktop Background"), music in Local Hero, web pages and .url shortcuts in the browser.

## Internet
Built-in browser windows with tabs (Ctrl+T / Ctrl+W / Ctrl+L / F5 / Alt+Left / Alt+Right),
favorites and a links bar, downloads into Download (or My Downloads), and basic ad blocking
(Tools > Block Ads). The Brave button opens the page in Brave as a floating window over the
desktop; that only gets sized when Android's desktop / freeform windows are on, and Brave
doesn't appear on the taskbar.

## Local Hero mini player
A small always-on-top window that remote-controls Local Hero (artwork, title, play/pause,
previous/next, seek). It needs notification access once ("ClassicDesk mini player").

## Claude (AIM style)
Buddy list: Up/Down to move, Left folds a group up, Right opens it (Right again steps into it),
Enter opens a chat, F2 rename, Delete, Shift+F10 menu, Ctrl+N new chat, F5 refresh.
Shift+arrows / Shift+click select a run of chats, Ctrl+click picks single ones, Ctrl+A selects
all, Esc clears; right-click (or Shift+F10) the selection to archive, unarchive, star, open or
delete them all at once. Drag a group
header onto another group to move it (or Ctrl+Up/Down); My Claude > Reset Group Order undoes it.
IM windows: the bar above the typing box picks the model and effort (the choice sticks to that
chat and becomes the default for new ones) and renames the chat (also F2). "Claude is typing..."
sits next to Send; the web page view is under View. Claude's screen name
shows what answered, e.g. "Claude (Opus 5.5 · High)". If claude.ai turns a setting down, the
message is re-sent without it and the window says so.
