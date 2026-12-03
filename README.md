# Phone Link

Flutter app that links your two Redmi phones. If one is left behind, the other rings.

- **Calling phone** (Note 10T, SIM, hotspot always on) = **host**
- **Photo phone** (Note 11S, joins the hotspot) = **client**

The photo phone sends a heartbeat over the hotspot every 3 s; the calling phone answers.
Each phone rings if it stops hearing the other (out of range, Wi-Fi dropped, or the other
app was killed). One APK, role chosen on first launch.

Also: [call alerts](#6b-call-alerts-calls-to-the-calling-phone-ring-on-the-photo-phone),
[photo sync](#6c-photo-sync-11s-camera-photos-appear-on-the-10t),
[network mode](#6d-network-mode-switch-the-10t-between-5g-only--5g--4g--4g-only-from-the-11s)
with Shizuku alerts and self-restart,
[battery of both phones](#6e-battery-both-phones-on-both-phones) and
[remote screen lock](#6f-screen-lock-lock-the-other-phone-from-either-phone).

---

## 1. Install Flutter (once, on your PC)

1. Download the Flutter SDK zip from docs.flutter.dev and extract it so this file exists:
   `C:\src\flutter\bin\flutter.bat`
2. Install **Git for Windows** and **Android Studio**. Open Android Studio once, let it
   install the Android SDK, then in *SDK Manager > SDK Tools* tick
   **Android SDK Command-line Tools**.
3. In a **new** PowerShell window:
   ```
   flutter doctor
   flutter doctor --android-licenses
   ```
   You need green ticks for *Flutter* and *Android toolchain*. Ignore Chrome / Visual Studio.

## 2. Create the project and copy these files in

```
cd C:\
flutter create --org com.yash --project-name phone_link --platforms android phone_link
cd C:\phone_link
flutter pub add flutter_foreground_task flutter_local_notifications path_provider
```

`--org com.yash` matters: the Kotlin file lives in `com/yash/phone_link`.

Now copy **everything from this zip** into `C:\phone_link`, replacing files when asked:
`lib\`, `test\`, `android\app\src\main\...` (manifest, `MainActivity.kt`, `res\raw\`).

## 3. Edit `android\app\build.gradle.kts` (2 changes)

Inside `android { ... }`:

```kotlin
android {
    compileSdk = 37            // was: flutter.compileSdkVersion

    compileOptions {
        isCoreLibraryDesugaringEnabled = true   // add this line
        sourceCompatibility = JavaVersion.VERSION_11
        targetCompatibility = JavaVersion.VERSION_11
    }
    ...
}
```

At the bottom of the file (create the block if missing):

```kotlin
dependencies {
    coreLibraryDesugaring("com.android.tools:desugar_jdk_libs:2.1.4")
}
```

Both are required by `flutter_local_notifications`.

### This PC: Flutter 3.24.3 (older SDK, Groovy `build.gradle`)

`flutter create` on 3.24 makes `build.gradle` (Groovy), not `.kts`, and resolves
`flutter_local_notifications` 19.x (positional `show(id, title, body, details)` API, which
`alarm_notifier.dart` now uses). What was changed to make it build:

- `android/gradle.properties`: `org.gradle.java.home=C:/Users/Yash/.jdks/jdk-17.0.21+9`
  (Android Studio's Java 25 can't run this Gradle; JDK 17 is a portable Temurin download).
- `android/gradle/wrapper/gradle-wrapper.properties`: Gradle 8.10.2.
- `android/settings.gradle`: AGP 8.7.3, Kotlin 2.1.0.
- `android/app/build.gradle`: `compileSdk = 35` (AGP 8.7 can't use `android-37.0`),
  `ndkVersion = "27.0.12077973"`, Java 11, desugaring + `desugar_jdk_libs:2.1.4`.

## 4. Run the tests, then build

```
flutter test
flutter build apk --release
```

The APK is at `build\app\outputs\flutter-apk\app-release.apk`.
Copy it to both phones and install (or plug each phone in and run `flutter install`).

## 5. Set up each phone

1. Calling phone: turn the hotspot on. Photo phone: connect to it.
2. Open Phone Link. Pick the role, type the **same pairing code** on both phones.
3. Open the **checklist** (top bar) and finish every step. This is what stops
   MIUI / HyperOS from killing the app. Don't skip it.
4. Tap **Start protection** on both phones. Status should turn green: **Linked**.
5. Put a phone on silent and press **Test the alarm** in the checklist. It must ring.

## 6. Using it

| Situation | What happens |
|---|---|
| Walk away from a phone | ~15 s later both phones vibrate, then ring loudly (even on silent) |
| Come back | The alarm stops by itself |
| You heard it | Press **STOP ALARM** (app or notification). Quiet until they link again |
| Leaving a phone on purpose | **Snooze** 30 min / 2 h / until 7 AM. Applies to both phones |
| Hotspot turned off | Calling phone shows *Hotspot is off* instead of ringing; the photo phone still rings |
| Night | Turn on **Quiet hours** in Settings |

Ringing auto-stops after 2 min and repeats every 5 min while still apart (all adjustable).

## 6b. Call alerts (calls to the calling phone ring on the photo phone)

When someone calls the 10T, the 11S rings with your ringtone and shows the caller's
name (or number). You still **talk on the 10T**: Android doesn't let apps carry call
audio to another phone.

- Calling phone: checklist > **Call alerts: phone permissions** > Allow (Phone,
  Call logs, Contacts). Without Call logs you only see "Unknown number".
- Photo phone: checklist > **Test the call ringtone**.
- On the photo phone while it rings (in the app, and on the status notification):
  - **Answer**: picks up on the 10T. You still talk on the 10T (or its Bluetooth headset).
  - **Reject**: hangs up on the 10T.
  - **Reject + busy message** (*Busy msg* on the notification): hangs up and the 10T texts
    the caller "I am busy right now. If it's important, call me on WhatsApp." Change the
    text in Settings on the 11S. The 11S then shows *Busy message sent* (or why not:
    hidden number, no SMS permission). Normal SMS charges apply on the 10T's SIM.
  - **Silence here**: quiets only the 11S (in the app only; Android allows 3
    notification buttons).
- Calling phone needs the SMS permission too (checklist > Call alerts: phone permissions).
- Nobody answered: the 11S shows **Missed call: <name>**.
- The ring follows the 11S's silent / vibrate mode (unlike the left-behind alarm).
- Turn it off in Settings > **Call alerts** (on either phone).
- Both phones must be on this version. Logs show `CALL_RING` (10T) and `CALL_ALERT` (11S).

## 6c. Photo sync (11S camera photos appear on the 10T)

New photos and videos from the 11S's camera folder (`DCIM/Camera`) are copied to the
10T over the hotspot. They show up in the 10T's Gallery as the album **Photo phone**
(`DCIM/Photo phone`). No mobile data is used.

- Photo phone: checklist > **Photo sync: photos permission** > Allow (all photos and videos).
- New photos are sent automatically. For the old camera roll, tap **Send older photos**
  on the 11S home screen: last 7 days, last 30 days, or the whole roll. Photos the 10T
  already has are skipped. A big roll (videos) takes a while: keep both phones close and
  charging; the home screen shows how many are *waiting*.
- Sending happens while the phones are linked, checked every ~15 s. Taken while apart?
  They're sent when you're back in range. A file is sent once; a failed one is retried.
- The 10T shows a silent notification: *N new photos from the photo phone*.
- Home screen shows **Photos: N sent / received · last 10:42**.
- Turn it off in Settings > **Photo sync** (on either phone).
- Both phones must be on this version. Logs show `PHOTO_SENT` (11S) and `PHOTO_IN` (10T).

## 6d. Network mode (switch the 10T between 5G only / 5G + 4G / 4G only from the 11S)

This is the same setting as *#*#4636#*#* > "Set preferred network type": **NR only**,
**NR/LTE**, **LTE only**. Android only lets system apps change it, so the 10T does it
through **Shizuku**. Shizuku runs commands with ADB rights, with no root and no PC.

One-time setup on the 10T:
1. Install **Shizuku** from the Play Store. Turn on Developer options and enable
   *Wireless debugging*.
2. Wireless debugging needs the 10T **on Wi-Fi**: turn the hotspot off, join any Wi-Fi,
   open Shizuku > *Pair* (follow its steps), then *Start*.
3. Turn the hotspot back on. Shizuku keeps running until the next reboot.
4. Phone Link > checklist > **Network mode: Shizuku** > Allow ("Allow all the time").

**After every reboot of the 10T**, Shizuku is stopped: redo step 2 (Start only, no pairing),
or use the PC (see *Shizuku restarts itself* below). Until then the 11S shows
*Shizuku is not running on the calling phone*.

### Shizuku stopped? You get told at once

MIUI can kill Shizuku without a reboot. The most common cause is the USB mode changing
when you plug in a cable (that restarts `adbd`, and Shizuku dies with it). So:

- The 10T shows **Shizuku stopped** the moment it happens (tap it to open Shizuku). It
  clears by itself once Shizuku runs again. *Shizuku: allow Phone Link* means it runs but
  lost the permission.
- The 11S shows **Shizuku stopped on the calling phone**.
- To make it rarer: 10T > Developer options > **Default USB configuration** >
  **No data transfer**, keep USB debugging on, and turn on *Disable adb authorization
  timeout*.

### Shizuku restarts itself (no PC needed after the first time)

The 10T can start Shizuku by itself: Phone Link connects to the 10T's **own** adb
(adb over network, `127.0.0.1:5555`) and runs Shizuku's starter, the same as
`adb shell .../libshizuku.so` from a PC.

One-time setup:
1. Plug the 10T into the PC and run `adb tcpip 5555`. This lasts **until the next reboot**,
   so repeat it after each reboot.
2. The first time Phone Link connects, the 10T shows **Allow USB debugging?** for
   *PhoneLink*. Tick **Always allow** and tap Allow. Only needed once.

Then:
- When Shizuku dies, the 10T **starts it again automatically** (within a second or two;
  at most one try every 2 min).
- The network card has a **Start Shizuku** button on the 10T, and **Start Shizuku on the
  calling phone** on the 11S. The card shows the result.
- If it says *ADB over network is off*, run `adb tcpip 5555` again (the 10T rebooted). If it
  says *allow "USB debugging" for PhoneLink*, tap Allow on the 10T. After either of these
  the automatic restart waits until a button press works.
- Port 5555 stays open on whatever network the 10T is on until it reboots. Nobody can use
  it without the 10T's own "Allow USB debugging?" approval, so never allow a prompt you
  didn't expect.
- Logs: `SHIZUKU_START from=auto|this phone|photo phone`, `SHIZUKU_START_RESULT ...`,
  `SHIZUKU_REMOTE off|ok` (11S).

Using it: the 11S home screen has a **Calling phone network** card with the current
mode, the signal (5G SA / 5G NSA / 4G) and whether calls work. Tap **5G only**,
**5G + 4G** or **4G only**. The 10T has the same card.

**5G only is always temporary.** You choose 10 min, 30 min, 1 h or 2 h, and the 10T
switches back to **5G + 4G** by itself when:
- the time is up,
- it has **no signal for 30 s**. Airtel/Vi 5G is NSA, so 5G only means no signal there,
- the 11S is out of reach (nobody could switch it back),
- the 10T shuts down or reboots (switched back while Shizuku is still running).

If you change the mode in 4636 or Settings yourself, the app stops watching it.
Logs: `NET_MODE_SET`, `NET_MODE_FALLBACK reason=...`, `SHIZUKU off|ok`.
Turn the feature off in Settings > **Network mode control**.

## 6e. Battery (both phones, on both phones)

The home screen has a **Battery** card: this phone and the other phone, each with
percentage, charging state (AC / USB / wireless), **voltage**, **current** and power
(W), plus temperature. Updated every 5 s while the phones are linked.

- Current: **+** = charging into the battery, **−** = draining. The direction comes from
  the charging state, because phones disagree on the sign Android reports.
- The other phone's row shows *Last update ... ago* if it hasn't heard from it in 20 s.
- Needs no permission. Both phones must be on this version.

## 6f. Screen lock (lock the other phone from either phone)

Turns the other phone's screen off and locks it, exactly like pressing its power button.
Fingerprint and face unlock keep working (it doesn't force the PIN).

- One-time setup, **on each phone you want to be lockable**: Settings > Accessibility >
  **Phone Link screen lock** > on. The home screen's **Screen lock** card has an
  *Open Accessibility* button and tells you while it's still off. If MIUI greys the switch
  out: App info > ⋮ > *Allow restricted settings*, then try again.
- Lock the other phone: **Lock the calling phone / Lock the photo phone** on the home
  screen, or **Lock other** on the status notification.
- The card shows the result: *Other phone locked*, *turn on Phone Link screen lock there*,
  or *did not answer* (not linked). The command is repeated for 10 s until the other
  phone answers, and acted on only once.
- The accessibility service only uses the lock action. It reads nothing on the screen.
- Needs Android 9 or newer. Both phones must be on this version. Logs: `LOCK_ASK`,
  `LOCK_RESULT ...` (sender), `LOCK_BY_PEER result=...` (locked phone).

## 7. Testing (Plan days 13-14)

1. **Logs > Clear** on both phones.
2. Lock both screens for a full day. Then open **Logs** and note:
   - **Restarted by system** above 0 means Xiaomi killed the service. Redo the checklist.
   - **Link lost** vs. how many times you actually left a phone = false alarms.
3. False alarms in a bag or behind walls: raise **Missed heartbeats** in Settings.
4. **Copy all** in Logs and paste it to me if something looks wrong.

## Known limits

- Hotspot range is not a distance meter. Walls and bags change it.
- Android won't let apps turn the hotspot on. You keep it on yourself.
- If the photo phone joins college or home Wi-Fi, it will ring. Turn off auto-connect for
  those networks (checklist step).
- Detecting "hotspot is off" on the calling phone is a heuristic. Check the **NET** lines
  in Logs if it looks wrong.
- Shizuku can't survive a reboot without root. After a reboot, one start is needed from
  the PC (`adb tcpip 5555`, then the app restarts it) or from Shizuku's Wireless debugging.

## Project layout

```
lib/
  core/      pure Dart: state machine, protocol, config, log stats (unit tested)
  service/   background service: UDP heartbeat, alarm notifications, storage, log
  ui/        screens: role, home, checklist, settings, logs
android/app/src/main/
  AndroidManifest.xml     permissions, service, lock-screen activity
  kotlin/.../MainActivity.kt   Xiaomi settings shortcuts + alarm volume
  res/raw/alarm.wav       alarm sound (replace with any .wav, keep the name)
test/        state machine, protocol, config, network rules, log stats
packages/call_watch/   local plugin: phone state, caller lookup, reject call
packages/media_link/   local plugin: camera folder permission, gallery scan (photo sync)
packages/net_control/  local plugin (minSdk 24): network mode via Shizuku, signal state,
                       battery, "Shizuku stopped" alert, Shizuku self-start over local
                       adb (ShizukuStarter.kt, uses dadb), screen lock (LockService.kt)
```
