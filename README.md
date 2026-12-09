# SuperAir

**An AR desktop for Xreal glasses, run from a folded Galaxy Z Flip 7.**

Apps float in the room on a grid. The folded phone is the trackpad, the air mouse, the keyboard
and the window manager. An iPhone or a Mac can do the same job, and the Mac can be on the desk too.

![The glasses Home](docs/screenshots/glasses-home.png)

The glasses' optics are additive: black gives off no light, so the room shows through it.
SuperAir draws apps on black and nothing else.

## The desk

- **A grid of six by three.** A new app opens two cells wide and three tall. Each app runs on a
  display of its own at the exact pixel size of its cells, so resizing re-lays it out instead of
  scaling it.
- **Pages.** Left, Home and Right, plus a page for each fullscreen app. Arrows beside the
  miniature turn the page, and carrying an app onto an arrow moves it there.
- **Head tracking.** The apps stay put in the room while you turn your head; Home follows your
  view. Nod up quickly, or double-tap **Home**, to bring the apps back in front of you. Hold
  **Home** to turn tracking off and on.
- **Widgets.** Clock, weather, map, calendar, music, activity, sky, note and captions, added with
  **widget+**. Small ones show the moment. Fullscreen, each becomes a full app: the map turns with
  you, the sky is a star chart you look around, and the note is a teleprompter.
- **Screenshots.** The phone's screenshot keys also save the glasses, in Screenshots as
  `…_Glasses.png`.

## The cover screen

| Touchpad | Remote | Apps | A folder |
|:---:|:---:|:---:|:---:|
| ![Touchpad](docs/screenshots/cover-touchpad.png) | ![Remote](docs/screenshots/cover-remote.png) | ![Apps](docs/screenshots/cover-apps.png) | ![Folder](docs/screenshots/cover-folder.png) |

The strip at the top is a live miniature of the glasses:

| On an app | Does |
|---|---|
| Tap | Focus it (tap again to hide it) |
| Double-tap | Fullscreen, and back |
| Drag | Move it |
| Hold, then drag | Resize it from its top-left corner |
| Drag off the grid | Close it |

Tap an empty cell to open Home.

- **Touchpad.** One finger moves and taps; two fingers scroll and right-click. The rail on the left
  scrolls with your thumb, the top-right corner is a mouse button you can hold, and the bottom-right
  corner goes back.
- **Remote.** Point the phone and the cursor follows.
- **Apps.** Home, as on the glasses.

**Home** has the date, the time and the weather, a row of tools (Desk, Mac, Mac windows, widget+,
search, order, battery, settings) and your apps in folders. The battery opens the phone's
notifications.

The cover goes dark after 30 seconds alone; double-tap it to wake it. The power key darkens and
locks it while the glasses keep running, and a dark cover ignores touch.

## iPhone remote

The same three tabs as the cover, with Home, Back and the keyboard beside them, and the same
miniature above. The keyboard types into the app on the glasses.

**Pairing:** on the cover, open **Settings → iPhone remote** and scan the code. Both phones need to
be on the same Wi-Fi. Everything after pairing is encrypted (ChaCha20-Poly1305), and **New code**
un-pairs the old iPhone.

**Installing:** each push builds an unsigned `.ipa` in GitHub Actions (the **ios** workflow,
artifact `SuperAirRemote-unsigned-ipa`). Sign and install it with
[Sideloadly](https://sideloadly.io/) or [AltStore](https://altstore.io/). With a free Apple ID it
must be re-signed every seven days.

## Mac

SuperAir for macOS lives in the menu bar. It gives the glasses a display of the Mac's own and
streams it to the Flip over Wi-Fi as H.264, always at the panel's exact size. Over it, the touchpad
and keyboard work the Mac.

- **The menu-bar icon** opens the desk in miniature, with four circles: **Mac Screen**, **Mac
  Apps ▾** (any single window as an app of its own), **Widgets ▾** and **Home**. Right-click it for
  the menu, which also has **Screenshot of the Glasses**.
- **Sound:** the glasses show up on the Mac as a speaker, "SuperAir Glasses", and a mic, "SuperAir
  Glasses Mic".
- **Pairing:** choose **Pair with the Flip…** and hold the cover's code up to the camera, or paste
  its `superair://` link.
- macOS asks once for **Screen Recording** and **Accessibility**.

Build it with `mac/scripts/bundle.sh`, which makes `mac/dist/SuperAir.app`.

## Setting up

You need a **Galaxy Z Flip 7** (verified on Android 17, One UI 8.5; other Android 13+ phones with
DisplayPort over USB-C should work) and **Xreal glasses** (or any DisplayPort-over-USB-C glasses).

1. Install the APK from the [latest release](https://github.com/RimorCosmicam/SuperAir/releases/latest)
   and turn on its accessibility service when asked.
2. Press **Pair with floating bar**, open **Wireless debugging → Pair device with pairing code**,
   and type the six digits into the floating bar.
3. In Good Lock → MultiStar, add SuperAir to the cover screen apps.
4. Plug in the glasses.

SuperAir then starts by itself whenever the glasses are plugged in and stops about ten seconds
after they are unplugged. **Settings → SuperAir → Turn off** keeps it off until you turn it on
again. One UI turns the accessibility service off when an app is force-stopped; the cover warns you
in gold when it is off.

## Building

```bash
./gradlew assembleDebug     # one APK: the app and the shell-side host
scripts/deploy.sh           # build, install and start the host over adb
```

Release builds are signed with the key named in an uncommitted `keystore.properties`
(`storeFile`, `storePassword`, `keyAlias`, `keyPassword`); without it the release APK is unsigned.

`./gradlew testDebugUnitTest` draws stills of the widgets into `out/`.

## How it works

| Process | Runs as | Does |
|---|---|---|
| `server/` | shell (uid 2000) | Makes the displays, launches apps onto them, injects input, owns the power key |
| `app/` | an ordinary app | Draws the scene on the glasses and the controls on the cover |

- **One trusted virtual display per app**, drawn into a `SurfaceView` in the scene. It all stays on
  the phone: no encoder and no network, SurfaceFlinger composites straight to the glasses.
- **The host hands the app its binder** through the app's `ContentProvider` (see
  `BridgeProvider.kt` and `server/Bridge.java`), because only shell may create trusted displays
  and a `Surface` only travels over binder.
- **Head tracking moves a layer, not pixels.** The glasses' IMU is read over USB at 1000 Hz, and
  only the position of the apps' surface changes, once a vsync and predicted ahead. Nothing
  redraws.
- **USB stays in charging mode**, because One UI's switch to file transfer on unlock restarts
  adbd, which would take the host down with it.

[`docs/MEASUREMENTS.md`](docs/MEASUREMENTS.md) records what was measured on the phone, and what is
still a guess.

## License

SuperAir is free software under the [GNU General Public License v3.0](LICENSE).

It bundles [Poppins](https://github.com/itfoundry/Poppins) ([OFL 1.1](licenses/Poppins-OFL.txt)),
[libASPL](https://github.com/gavv/libASPL) ([MIT](licenses/libASPL-MIT.txt)),
[Astronomy Engine](https://github.com/cosinekitty/astronomy) (MIT) and the star catalogue from
[d3-celestial](https://github.com/ofrohn/d3-celestial)
([BSD](app/src/main/assets/sky/LICENSE-d3-celestial.txt)). Weather data is from
[Open-Meteo](https://open-meteo.com/) (CC BY 4.0).
