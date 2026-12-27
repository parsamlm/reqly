# Reqly for Linux

[Phase 3](../ROADMAP.md#phase-3--reqly-for-linux) of the roadmap: everything from the Mac app on Debian, Ubuntu and the systems based on them, sharing the Swift core with the Mac and Windows apps. Its code goes in this folder.

The app is Swift, with GTK 4 and libadwaita, and links the core and the [core interface](../core-interface) directly, in one process. `libReqlyCore.so`, built from [windows/ReqlyCore](../windows/ReqlyCore), stays a check that the core interface builds and runs on Linux.

| Folder | What's in it |
|---|---|
| `Package.swift`, `Sources/`, `Tests/` | The `ReqlyLinux` package: the app, the program `reqly` (`ReqlyApp`, with `AppSetup` for its command line, settings and folders), on GTK 4, libadwaita and GtkSourceView through `CGtk`, `CGtkSource`, `CGtkShim` and `GtkBinding`; and what only Linux has, which the app hands the core as its `SystemParts`, as `WindowsSystem` does on Windows. `LinuxDesktop` sets your desktop's proxy, `LinuxTrust` keeps and trusts Reqly's certificate, `LinuxApps` finds which app opened a connection, and `LinuxSystem` puts them together. `CGio`, `CSecret`, `CSQLite` and `CLinux` reach GIO, libsecret, SQLite and the kernel. |
| `packaging/` | `reqly-trust`, the helper that adds Reqly's root to the computer's list as root, and its polkit action, `net.reqly.trust.policy`; `postrm`, which takes every account's root out of the computer's list as the package is removed; `net.reqly.Reqly.desktop`, the app's desktop file, and `net.reqly.Reqly.xml`, its file types, Reqly's sessions and HAR files; `net.reqly.Reqly.Devel.desktop`, a development build's desktop file, which the package leaves out; and `icons/`, the app's icon at the sizes GNOME shows, from 16 to 512 pixels, in the hicolor theme's folders, with a development build's striped `net.reqly.Reqly.Devel` beside it, which `tools/linux_icon.py` renders from `design/logo/Reqly.icon` on a Mac, the striped one with `--devel`, and the notification area's glyph, `symbolic/apps/net.reqly.Reqly-symbolic.svg`, the Mac's menu-bar mark on a 16-pixel grid, which panels paint in their text's color. A run from the build folder finds them in the checkout it was built from, and writes the glyph to its run-time folder for panels. |
| `docker/` | The image the package is built and tested in, `reqly-linux-dev:noble`: Ubuntu 24.04 with Swift 6.4.1 and the development packages. |
| `scripts/` | `app.sh` builds and tests the package, and runs the app's self-check through `self-check.sh`, whose parts read the window's accessibility tree with `accessibility-tree.py`. `core.sh` builds and tests the core, the core interface, or `libReqlyCore.so`. `stage-core.sh` gathers a release build of `libReqlyCore.so` with the parts of Swift's runtime it needs, and `check-core.sh` checks that they start on a system without Swift, with `smoke.c`, a small program that loads the library and sends a request through it. `symbolicate.sh` gives the function and the line of each of Reqly's frames in a crash's report, from that build's debug information. |

## Building the package

In `reqly-linux-dev:noble`, so it builds against Ubuntu 24.04's headers, the oldest Reqly supports. Where Docker is, such as on a Mac with Colima, `app.sh` runs the build in the image, with the repository mounted read-only and the build kept in a Docker volume, `reqly-linux-build` unless `--volume` names another. Without Docker, such as in a container of the image, it builds in place.

```bash
docker build -t reqly-linux-dev:noble linux/docker
linux/scripts/app.sh build
linux/scripts/app.sh test
linux/scripts/app.sh build --target LinuxDesktop      # one module and what it uses
linux/scripts/app.sh test --filter LinuxDesktopTests  # one module's tests
```

## The app

`reqly` is Swift calling GTK 4, libadwaita and GtkSourceView's C API directly, built against Ubuntu 24.04's headers: GTK 4.14, libadwaita 1.5 and GtkSourceView 5.12. Anything newer is looked up as it runs, after a version check, with `GtkBinding`'s `Newer`, and has a fallback. `CGtkShim` is the little C that Swift can't write: GObject's macros as functions, one marshaller for every signal, and a GLib source that runs Swift's main queue, so the main actor, and the session's events, run inside GTK's main loop. It also holds the GObject types Swift can't make, as they need an interface or a method of their own: a list of numbers made only as a list view asks for them (`numbers.c`), and the rows that choose one of a few, whose focus is their own (`choice.c`).

A real run is the only Reqly: a second launch hands its files to the first one and quits, through GApplication's name on the session bus, its app ID: `net.reqly.Reqly`, or a development build's `net.reqly.Reqly.Devel`, which runs beside it. The first opens each file, a session or a HAR file, in a window of its own, with a session of its own, and without files brings back its live window. A Reqly started only to show a file captures nothing until you show the live window, with Show Live Traffic in the file's main menu. Where your desktop shows a notification area, as Plasma and Cinnamon do, and GNOME with the AppIndicator extension, Reqly's icon shows there, with a menu: whether it captures, Start or Stop Capturing, the traffic, Breakpoints and Slow Network, Decrypt HTTPS…, Devices…, Open Reqly, Settings… and Quit Reqly. Settings › General turns it off. While it shows, closing the live window hides it into the panel, which goes on capturing, with its other windows open, and the first time a notification says so; if the icon goes, as GNOME's does while the screen is locked, and none comes back within 10 seconds of the session unlocked, as logind says, the live window shows again. With no icon, closing the live window hides it, which stops capturing and puts your proxy back; a file's window closes alone; Reqly quits once no window shows, or with Quit, which closes every session. The desktop file's Start Capturing, `reqly --start-capturing`, starts capturing in the Reqly that runs, or starts Reqly and captures. SIGTERM, SIGINT and SIGHUP quit it as the menu does, so capturing stops and your desktop's proxy goes back first. On GNOME and Cinnamon, Reqly is a client of the session manager, which asks whether you may log out and waits for each client's answer before it ends the session: Reqly keeps capturing while you're asked, and closes the same way once you've confirmed. A run given a stand-in, its own settings file, `--app-id`, `--session-limit` or a `--smoke` option is a test run: it runs beside the Reqly that's open, and changes your desktop's own proxy only when told to. It never uses your certificate: it decrypts only with `--root-stand-in`. Its connections are yours, with their secrets in your keyring, unless `--connections-file` names others, whose secrets go in a file beside them that only you can read, as `Connections-Secrets.json` for `Connections.json`, or `--secrets-stand-in` names one for them. With `--proxy-settings-stand-in` and no `--proxy-restore-file`, it keeps its restore file beside the stand-in, as `ProxySettings-Restore.json` for `ProxySettings.json`. `reqly --help` lists the options, with the Windows app's names; the one for updates is taken, and waits for Reqly for Linux's updates. Welcome to Reqly shows once, the first time the live window shows, unless your settings or `--has-seen-welcome yes` say you've seen it, and from the main menu.

After a crash, Reqly offers to report it at the next launch that shows the live window, as that first shows, after Welcome: a launch with only files leaves it for a later one. Each run keeps a file of its own in `~/.local/state/reqly/Crashes`, which only you can open: `Reqly-<time>-<process>.txt`, which says which Reqly ran, on what, and takes its standard error, unless a terminal or `--log-file` has it, with GLib's messages, which Reqly then writes there itself: GLib's own writer would go on sending them to the journal, where a desktop's launch had the standard error go. A clean quit deletes it. The launcher, `/usr/bin/reqly`, has Swift's backtracer write a crash's report there, as JSON. The next launch pairs a run's file with its report, by the process and the boot, and Report on GitHub… opens a new issue in your browser, filled in with the version, the system, the log's Fatal error lines and the last GLib or GTK warning before the crash, of Reqly's own process, and the crashed thread's frames, without your home folder's path, by any path it goes by, or your name in other folders, such as a USB drive's in `/media`; nothing is sent until you submit it. The newest 5 crashes' files stay, to attach to an issue: Swift's report without the memory it captured or the crashed thread's registers, and of the run's file only its header and the lines the issue has, with Swift's runtime's. Another build's files, such as a development build's sharing the folder, are left for it, and a clean quit deletes a report Swift wrote of its run, as for a `kill -ABRT`, which Swift's runtime reports and goes on from. The package's program keeps its function names, and `scripts/symbolicate.sh <issue or report>` gives the lines too, from the release's `.debug` file, such as `reqly_1.0.0-1_arm64.debug` for Reqly 1.0.0, in a folder named for the version the issue says, `linux/.build/symbols/1.0.0`, by the report's build ID. Apport, on Ubuntu, leaves Reqly's crashes to Reqly (`/etc/apport/report-ignore/reqly`). Help, or F1, opens reqly.net/docs, Report a Problem… opens a new issue filled in with Reqly's version and your system, and About has the same, and a Troubleshooting page with what an issue needs. A test run only writes the links it would open to its standard error.

| Where | What |
|---|---|
| `~/.config/reqly` | `Settings.json`, `Rules.json`, `Connections.json`, `Protobuf.json` and `Devices.json`, in the same JSON as Windows' |
| `~/.local/state/reqly` | `Sessions`, the live sessions, which only you can open and which go when Reqly quits; `ProxyRestore.json`, your proxy settings while Reqly captures |
| `~/.local/share/reqly` | Reqly's certificate, and its key and the other secrets when there's no keyring |

Those are the package's build's folders. A development build, any build but the package's, keeps its settings, its state and its secrets in folders of its own, `~/.config/reqly-devel`, `~/.local/state/reqly-devel` and `~/.local/share/reqly-devel`, and shares only the certificate, in `~/.local/share/reqly`, as On a desktop, below, says.

`Sources/ReqlyApp` keeps each feature in a folder of its own: `Capture`, `HTTPS` and `Terminal`; `Sessions` (opening, saving and exporting, New Request and Resend), `Rules` (the Rules window, its editors and the script editor), `Connections`, `Devices` (the Devices window and Android emulators), `Protobuf` and `Welcome`; and the window's panes: `Sidebar`, `Find` (the search bar and the filter bar), `Traffic` (the request list), `Details` and `Bodies`. The window, the app's state, a window's session, Settings, the keyboard's focus in dialogs and as a pane's breakpoint, or its window's, changes, the menu's actions and the session manager's client are shared, in `MainWindow.swift`, `AppModel.swift`, `SessionModel.swift`, `SettingsDialog.swift`, `DialogFocus.swift`, `BreakpointFocus.swift`, `App.swift`, `AppActions.swift` and `SessionManagerClient.swift`, and `WindowActions.swift` has the window's own actions, their shortcuts and Escape's order. So are what needs you, as a notification or a toast (`Attention.swift`, and `DesktopNotifications.swift`, which sends to the desktop's own notification server where GNOME's isn't there, as on Plasma, Cinnamon and Xfce), whether a screen reader runs, as the accessibility bus or Orca's process says (`ScreenReader.swift`), the banner, the file dialogs, the rows that choose one of a few (`ChoiceRows.swift`), the windows that belong to the live window (`SecondaryWindow.swift`), Keyboard Shortcuts (`Shortcuts.swift`) and the notification area's icon and its menu (`Tray.swift`, over `LinuxDesktop`'s `StatusNotifierItem`, `DBusMenu` and `SessionLock`). `Tests/ReqlyAppTests` tests what the app decides without a window, such as the status line's words, the rows', the details' and the bodies' words, when the list follows, and the icons' rules.

The window has three panes, each under a header bar of its own, after libadwaita's triple-pane layout: the sidebar, the request list and the details. Up to 1100 sp wide, the details open over the list, with Enter or a click on a row, and up to 760 sp, the sidebar folds away too; F9 shows and hides it at any width. The sidebar has All Traffic, Pinned, and the session's apps, devices and hosts with their counts, in sections that fold. Ctrl+F searches the list and the session's store, and the filter bar narrows the list by status, app, host, method and content type. The list puts each burst into its view a few milliseconds at a time, asks the session for the contents of only the rows GTK shows, and follows new traffic past the session's limit. The details show the selected request on five pages, Overview, Request, Response, Raw and Timing (Ctrl+1 to Ctrl+5), and a WebSocket's on a sixth, Messages (Ctrl+6), and each body in its views: code, with GtkSourceView, a tree, a form, a picture or hex.

The self-check's parts are in `SelfCheck/`, a file for each feature's: capturing's in `CaptureChecks.swift` and HTTPS's in `HTTPSChecks.swift`; `layout`, which checks the panes at three widths and with larger text, and presses the shortcuts as keys through X's XTEST (`FakeInput.swift`), in `LayoutChecks.swift`; `sidebar`, `search` and `filters` in `FindChecks.swift`; `list`, `follow` and `annotate` in `TrafficChecks.swift`, `FollowChecks.swift` and `AnnotateChecks.swift`; `details` and `timing` in `DetailsChecks.swift`; `bodies` and `big-body` in `BodyChecks.swift`; and `inspect` and `keyboard`, which check the panes together and the keyboard through them, in `InspectChecks.swift`. Step 5's are each in a file of their own, named for the part: `files` (Save Session…, Export as HAR… and opening them), `open-files` (files from the command line and from a second launch, and a crash an earlier run left, which waits for the live window), `composer`, `resend`, `breakpoints`, `rules`, `slow-network`, `scripts`, `connections`, `protobuf`, `devices`, `emulators`, `messages`, `welcome` and `frame` (the windows, menus and shortcuts). Step 6's `android-app` (Your Android App…, from both Devices pages) is in `AndroidAppChecks.swift`; `build`, which checks the names and folders of the build it runs in, a development build's or the package's, and the certificate both share, in `BuildChecks.swift`; `crash`, Reqly's crash reports, in `CrashChecks.swift`, which crashes copies of Reqly on purpose with `--smoke-crash <kind>`, in each of six places, then checks the offer at the next launch, a first one, with Welcome first and accessibility on, then crashes in GLib once more with a stand-in for the systemd journal as the standard error, then through the launcher, in about 13 seconds for the package's program, the journal's case 1 of them, and a minute and a half for a development build's, whose backtracer reads its debug information; the journal's case runs only where `/run/systemd/journal` is a folder the self-check may write in, with no journal in it, as CI makes it before the self-check, and not in `app.sh`'s container, which says so; and `tray`, the notification area's icon and its menu, in `TrayChecks.swift`, with a stand-in for a panel's watcher and host on the session bus only while it runs, so every other part finds no notification area, and one for logind on a bus of its own, given to Reqly as `--logind-bus <address>` would (`TrayStandIn.swift`). These run only when they're named, never in the whole self-check: `stand-ins`, in `StandIns.swift`, which checks the stand-ins Step 5's parts use, and the halves other parts run in a copy of Reqly, `emulators-stand-in`, `notification-probe`, `toast-slides`, `adb-stand-in` and `save-elsewhere`, and the tray part's, `tray-unseen`, `tray-first-showing` and `tray-no-window`, which it runs in copies started with only a file, and `tray-launch`, in a copy under an ID of its own that a later launch hands Start Capturing, and the crash part's `crash-offer`. `speed`, in `SpeedChecks.swift`, runs only when it's named, as it takes minutes: it fills a live session to 100,000 requests and prints tables of how long the window kept the main loop waiting, how soon the newest row showed, memory, and how long each body view took, against the Mac's 63–70 ms and Windows' 80–135 ms. The tools the parts check the window with are beside them, and the `tools` part checks each: pictures of the window and the screen (`Pictures.swift`), what a screen reader hears through AT-SPI (`AccessibilityTree.swift`), how long the window's thread kept the main loop waiting (`ThreadWatch.swift`), a server on 127.0.0.1 and a client that sends requests through Reqly (`TrafficMaker.swift`), and copies of Reqly with a saved session or a session limit (`ChildRun.swift`). Those copies are test runs with options of their own: `--smoke-session <file>` opens a saved session, such as one the Mac saved, in place of a new one, `--session-limit <requests>` keeps that many requests at most, in place of 100,000, so a part reaches the limit with a few hundred, `--close-delay <milliseconds>` makes a close wait first, as one on a busy computer does, and `--adb-stand-in <full path>` answers in adb's place.

The self-check runs the app headless, under Xvfb on a session bus of its own, with a scratch home, GSettings in memory and stand-ins for your proxy settings, certificate and secrets, and prints a report with PASS or FAIL for each part. Reqly refuses `--smoke` without those stand-ins, or with a home or XDG folder outside the report's folder, since its parts change what they find:

```bash
linux/scripts/app.sh self-check                         # every part
linux/scripts/app.sh self-check --smoke-parts window    # one part
linux/scripts/app.sh self-check --smoke-parts speed     # the speed part, which runs only by name
linux/scripts/app.sh --pictures pictures self-check     # keeping its pictures in ./pictures
linux/scripts/app.sh --poison-freed-memory self-check --smoke-parts breakpoints
```

With `--poison-freed-memory`, glibc fills all the memory Reqly frees, including what its per-thread cache would have kept as it was, so using memory after it's freed, as libadwaita's toasts can, crashes Reqly nearly every time rather than now and then. The breakpoints part always runs `toast-slides`, toasts that slide past one another as they did when libadwaita wrote to a toast it had freed, in a copy of Reqly whose freed memory is poisoned this way. If Reqly crashes, `self-check.sh` prints what Reqly wrote to its standard error during the step that was running, with Swift's report of the crash.

Where Docker is, it runs in a container of its own, as an ordinary account, with no network but its own 127.0.0.1. CI runs it after the tests, as the image's ordinary account too, since one part takes a folder's write permission away, which root ignores. It also builds the release program, as below, and runs its whole self-check on Debian 13 and Ubuntu 26.04, with GTK 4.18 and libadwaita 1.7, and GTK 4.22 and libadwaita 1.9.

CI packs that program as a `.deb` with `scripts/package.sh`, with the keyring of a throwaway key whose secret half it deletes as soon as the keyring is out, so nothing can sign for it. That package, kept with the run, is for CI alone. As every Reqly package does, it copies the keyring it carries to where apt reads Reqly's key, and adds Reqly's apt source, which apt then can't read, since `apt.reqly.net` is never signed with that key. To try one, or any package built with a key of your own, write `add_repository=no` in `/etc/default/reqly` first, and purge it afterwards. Over a Reqly from apt, it replaces that Reqly's key even so: install a release's package afterwards to have it back.

### On a desktop

Until there's a package, a release build with Swift's runtime inside the program runs on a desktop, such as a VM's, with only the system's own libraries, on Ubuntu 24.04 and 26.04 and Debian 13. Those it needs are GTK 4, libadwaita, GtkSourceView 5, libsecret, SQLite, zlib and the C and C++ libraries: on Debian and Ubuntu, the packages libgtk-4-1, libadwaita-1-0, libgtksourceview-5-0, libsecret-1-0, libsqlite3-0, zlib1g, libstdc++6 and libc6. A desktop may have all but GtkSourceView 5, which comes with apps such as GNOME's Text Editor; without it, Reqly won't start, as `libgtksourceview-5.so.0` isn't found, so install it first: `sudo apt install libgtksourceview-5-0`. Docker builds it for its own architecture, arm64 on a Mac:

```bash
linux/scripts/app.sh build -c release --product reqly --static-swift-stdlib
docker run --rm -v reqly-linux-build:/build:ro reqly-linux-dev:noble cat /build/release/reqly > reqly
```

A copy built this way is a development build, `net.reqly.Reqly.Devel`, since only the package's build, made with `-Xswiftc -DREQLY_PACKAGE`, is Reqly, `net.reqly.Reqly`. So it never mixes with an installed Reqly: it has a desktop file and a striped icon of its own, `net.reqly.Reqly.Devel`, its own login entry and watcher, and its own settings, state and secrets, in `~/.config/reqly-devel`, `~/.local/state/reqly-devel` and `~/.local/share/reqly-devel`, with its keyring item for the secrets, "Reqly Secrets (Development)". It shares only the certificate: its key in your keyring, "Reqly Certificate Authority", and `~/.local/share/reqly`'s `Certificate.dat`, `Reqly CA.pem`, `ca-certificates.crt` and `CertificateRecord.json`, so it decrypts with the certificate your browsers and computer already trust. Its first run has Reqly's default settings and shows Welcome, as a new copy's does.

Then, on the desktop, with the repository's files beside it, install the program as `~/.local/bin/reqly-devel`, the development build's desktop file and icon, and the file types, for your account. The program has a name of its own, so `reqly`, which the package's desktop file runs and you type in a terminal, is always the package's `/usr/bin/reqly`: GNOME's `PATH` puts `~/.local/bin` first once you log in again, and a development build there called `reqly` would start in the package's place. The desktop file names the program by its full path, since a desktop's own `PATH` may not have `~/.local/bin`: Plasma's never does, and GNOME's only after you log in again. A copy installed by hand before this, as in Step 5's VMs, was `net.reqly.Reqly`, installed as `~/.local/bin/reqly`, so it, its desktop file and its icons come out first, and the menu shows one Reqly. The development build opens Reqly's sessions and HAR files too, and its desktop file, in your own folder, would come before the package's for them, so a file you open from Files or a browser would start the development build rather than go to the package's Reqly. So when the package is installed, its desktop file becomes the default for both, with `gio mime`; run those lines again if you install the package later:

```bash
rm -f ~/.local/bin/reqly ~/.local/share/applications/net.reqly.Reqly.desktop \
    ~/.local/share/icons/hicolor/*/apps/net.reqly.Reqly.png
install -D -m 0755 reqly ~/.local/bin/reqly-devel
mkdir -p ~/.local/share/applications ~/.local/share/mime/packages
sed "s|^Exec=reqly-devel |Exec=\"$HOME/.local/bin/reqly-devel\" |" linux/packaging/net.reqly.Reqly.Devel.desktop \
    > ~/.local/share/applications/net.reqly.Reqly.Devel.desktop
cp linux/packaging/net.reqly.Reqly.xml ~/.local/share/mime/packages/
update-mime-database ~/.local/share/mime
update-desktop-database ~/.local/share/applications
for icon in linux/packaging/icons/hicolor/*/apps/net.reqly.Reqly.Devel.png; do
    install -D -m 0644 "$icon" ~/.local/share/icons/"${icon#linux/packaging/icons/}"
done
install -D -m 0644 linux/packaging/icons/hicolor/symbolic/apps/net.reqly.Reqly-symbolic.svg \
    ~/.local/share/icons/hicolor/symbolic/apps/net.reqly.Reqly.Devel-symbolic.svg
if [ -e /usr/share/applications/net.reqly.Reqly.desktop ]; then
    gio mime application/x-reqly-session net.reqly.Reqly.desktop
    gio mime application/har+json net.reqly.Reqly.desktop
fi
```

A development build still opens a file you give it, as `reqly-devel Weatherly.reqly`, or with Open With in Files.

A real run points that desktop's proxy setting at Reqly while it captures, and Set Up HTTPS changes its browsers and, with a password, the computer's list. A test run with stand-ins and files of its own, as the self-check's, changes none of it, and runs beside a real one. A sessions folder a test run names should be one of its own: Reqly deletes the sessions in it that no Reqly holds, though nothing else, and leaves its permissions as they are.

```bash
t=/tmp/reqly-test && mkdir -p $t
reqly-devel --settings-file $t/Settings.json --rules-file $t/Rules.json --connections-file $t/Connections.json \
    --protobuf-file $t/Protobuf.json --devices-file $t/Devices.json --sessions-folder $t/Sessions \
    --proxy-settings-stand-in $t/ProxySettings.json --proxy-restore-file $t/ProxyRestore.json \
    --root-stand-in $t/Root.dat --root-file $t/Certificate.dat --secrets-stand-in $t/Secrets.json \
    --allows-network-devices no --checks-for-updates no --has-seen-welcome yes
```

With `--sets-system-proxy no` in place of the proxy's stand-in, it leaves the proxy alone, and captures what you point at 127.0.0.1 on its port, such as a terminal from Open Terminal.

- `reqly --remove-certificate`, or a development build's `reqly-devel --remove-certificate`, removes Reqly's certificate for your account, with no window: from the browsers, Firefox and the computer's list, which asks for an administrator's password, in the terminal on a desktop with no polkit agent, and its key. Quit Reqly first; it refuses while Reqly is open, the package's build or a development build, since both use the certificate. Over SSH, polkit doesn't allow the computer's list to change, and without the helper or pkexec Reqly can't ask at all, so it prints the commands that take the certificate out with `sudo`, then removing it again finishes. It says how each place went, and exits with 0 only once nothing of it is left that Reqly can change: when Chromium or Google Chrome still trusts it, since you imported it in their own settings, it says how to delete it there. When its key has gone from your keyring, as after you reset it, it goes by its record of the places, by the certificate's bytes. With `--root-stand-in`, only the stand-in goes.
- `reqly --restore-proxy <restore file>` is the login entry's run, and `--restore-proxy-after <process> <restore file>` the watcher's, which waits for that Reqly to end. Each puts your proxy settings back from the restore file once the Reqly it's for isn't running, while that Reqly's are still in place, and does nothing else: a restore file in a `reqly-devel` folder is a development build's, and one in a `reqly` folder the package's, whichever build's program runs it. Run the first by hand, as `reqly-devel --restore-proxy ~/.local/state/reqly-devel/ProxyRestore.json` for a development build, or `reqly --restore-proxy ~/.local/state/reqly/ProxyRestore.json` for the package's, to put them back; Reqly also puts them back as it opens.
- Set Up HTTPS adds the certificate to the computer's list through `reqly-trust`, which pkexec runs as root. To check it before there's a package, install it and its polkit action where the package will, so pkexec's dialog says what Reqly is about to do:

  ```bash
  sudo install -D -m 0755 linux/packaging/reqly-trust /usr/libexec/reqly/reqly-trust
  sudo install -D -m 0644 linux/packaging/net.reqly.trust.policy /usr/share/polkit-1/actions/net.reqly.trust.policy
  ```

  Or install a copy elsewhere, where only root can change it, and name it with `--trust-helper`, for which pkexec asks its general question instead:

  ```bash
  sudo install -D -m 0755 linux/packaging/reqly-trust /usr/local/libexec/reqly/reqly-trust
  reqly-devel --trust-helper /usr/local/libexec/reqly/reqly-trust
  ```

  The browsers' certificate databases need `certutil`, from `libnss3-tools`, which Ubuntu and Debian don't install by themselves; the package will depend on it.

- Uninstalling: the package's `postrm` takes every account's certificate out of the computer's list, and tells Java's keystore. apt can't reach your home folder, so remove the certificate in Reqly, or with `reqly --remove-certificate`, before uninstalling. After, each browser database and Firefox profile keeps it, under its name, such as `Reqly CA 2026-10-31 12.00`, until it expires two years after it was made, and the key stays in your keyring, as "Reqly Certificate Authority", or in `~/.local/share/reqly`:

  ```bash
  certutil -d sql:$HOME/.pki/nssdb -L | grep 'Reqly CA'                 # its name in a database
  certutil -d sql:$HOME/.pki/nssdb -D -n 'Reqly CA 2026-10-31 12.00'   # removes it there
  ```

  The same goes for `~/.local/share/pki/nssdb`, the Chromium snap's `~/snap/chromium/current/.local/share/pki/nssdb` (or `~/snap/chromium/current/.pki/nssdb` before Chromium 146), and each Firefox profile's folder, in `~/.mozilla/firefox`, `~/.config/mozilla/firefox` or `~/snap/firefox/common/.mozilla/firefox`. Remove the key with Passwords and Keys, or with `rm -r ~/.local/share/reqly`.

  On Ubuntu 26.04, the Chromium snap brings an older NSS than the system's, which can't read the trust that the system's certutil 3.120 writes, so Reqly leaves its database alone, and Settings › HTTPS lists the snap under Not Covered, with the file to import in Chromium's own settings: Settings › Privacy and security › Security › Manage certificates › Local certificates › Installed by you, Import beside Trusted Certificates. Chromium 156, like Google Chrome, keeps what you import there in each profile's own list, `ServerCertificate`, an SQLite file it keeps open (`~/snap/chromium/common/chromium/Default/ServerCertificate` for the snap, `~/.config/chromium/Default/ServerCertificate` or `~/.config/google-chrome/Default/ServerCertificate` otherwise). Reqly reads the file's bytes into memory, taking no lock, and opens only that copy with SQLite; it never writes the file or anything beside it. Settings › HTTPS shows the snap as Trusted once its list trusts Reqly's certificate, and removing the certificate, in Reqly or with `reqly --remove-certificate`, says when a list still trusts it, so you delete it there, under Trusted Certificates. Reqly still removes its certificate from the snap's NSS database, for one you added there yourself.

  `apt remove reqly` keeps Reqly's apt source, its key and `/etc/default/reqly`, so `apt install reqly` brings Reqly back; `apt purge reqly` takes out what the package wrote there too. To uninstall for good, purge: only an installed Reqly's package brings the repository's next key, so once the repository signs with a key the one left behind hasn't, apt update fails on Reqly's source.

## Building the core

On Ubuntu 24.04 with Swift 6.4.1, `libsqlite3-dev` and `zlib1g-dev`, as in the `swift:6.4.1-noble` image (Swift 6.2's optimizer crashes on a release build of `windows/ReqlyCore`). The scripts have been tested on arm64; CI runs them on x64 and arm64.

```bash
linux/scripts/core.sh test                          # the core's tests
linux/scripts/core.sh test --package core-interface # the core interface's tests
linux/scripts/core.sh test --package ReqlyCore      # the C interface's tests
linux/scripts/core.sh build --package ReqlyCore -c release
linux/scripts/stage-core.sh linux/.build/core
```

`linux/.build/core/lib` then holds `libReqlyCore.so`, the parts of Swift's runtime it needs, and `swift-backtrace`, which the runtime starts to write a crash's report. Each looks for libraries only beside itself, so Reqly uses its own copy of the runtime even on a computer with Swift installed, unless `LD_LIBRARY_PATH` names a toolchain's libraries, which the loader looks in first; `stage-core.sh` fails if `libReqlyCore.so` was built to look anywhere else. They keep their function names, for crash reports; the debug information is apart, in `linux/.build/core/debug`, as Windows keeps its PDBs. `stage-core.sh` stages only into a new or empty folder, or over an earlier stage (`lib/`, `debug/` and `test/` and nothing else), and replaces only those three folders.

Built on Ubuntu 24.04, they need glibc 2.38 or newer, and from the system only libc, libm, libgcc_s, libstdc++, SQLite (`libsqlite3-0`) and zlib (`zlib1g`). They don't need libxml2, since BodyKit reads XML with code of its own, on every platform, rather than with Foundation's XML. To check that they start on another system, run this there, with those packages and no Swift:

```bash
linux/scripts/check-core.sh linux/.build/core
```

It fails unless:

- every file in `lib/` finds each library it needs, each library that's in `lib/` loads from there, and nothing loads from a Swift toolchain;
- nothing needs libxml2, which has another name on Ubuntu 26.04 and Debian 14 (`libxml2.so.16`) than on Ubuntu 24.04 and Debian 13 (`libxml2.so.2`), and `lib/` has no `libFoundationXML.so`, Foundation's XML, which needs it;
- `test/smoke`, built from `smoke.c`, loads `libReqlyCore.so` with Swift's runtime from `lib/`, opens a session, sends a request through Reqly to a server of its own on 127.0.0.1, sees it in the session and closes it, all within a minute;
- when the core crashes on purpose, `lib/swift-backtrace` writes a report that names `libReqlyCore.so`.
