# Treble 1.2 (native, iPod touch 4 / iOS 6.1.6, jailbroken)

Objective-C / UIKit, built with Theos (GitHub Actions) into a .deb that installs to /Applications/Treble.app.

Files
- main.m        app start-up
- Screens.m/.h  every screen
- TBTheme.m/.h  the 5 themes (Old Apple, Modern, Spotify, FM, Poster) + light/dark/auto
- TBViews.m/.h  A-Z strip, artwork shelves/grids
- TBPlayer.m/.h audio engine (EQ, per-song speed, lock screen)
- TBStore.m/.h  library, saving, artwork, imports
- TBRemux.c/.h  repackages disguised downloads (e.g. YouTube audio named .mp3) so iOS 6 can play them
- prepare.py    makes the icons + Info.plist during the build

Music goes in /var/mobile/Media/Treble/Inbox, then Create > Scan (Spotify theme: Library > +).
Debug log: /var/mobile/Media/Treble/.data/log.txt
