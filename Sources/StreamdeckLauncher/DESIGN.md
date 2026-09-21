# StreamdeckLauncher — design and troubleshooting

This document tells you how the Stream Deck launcher apps work. It also tells you which
problems occur, why they occur, and how we prevent them.

Read `streamdeck extras/README.md` first for the background. This document covers the parts
that are not obvious, and the parts that were expensive to find.

---

## 1. What happens when you push a button

```
Stream Deck button
      ↓  opens an app  (the Stream Deck cannot send arguments)
~/bin/apps/driveway180.app
      ↓  its executable is named "driveway180"
      ↓  the launcher reads its own name from argv[0]
~/bin/camview show driveway180
      ↓  three HTTPS requests to the console on your LAN
https://unvr.lan/proxy/protect/integration/v1/...
      ↓
the viewport changes its liveview
```

Four facts control the whole design:

1. **The Stream Deck can open an app. It cannot send arguments to the app.** Therefore you
   need one app for each liveview.
2. **There is one launcher binary, not one for each liveview.** `Scripts/build-launchers.sh`
   builds it one time. Then the script copies it to each name in its `VIEWS` list. The
   launcher reads its own filename and uses it as the liveview name.
3. **The launcher does no work of its own.** It starts `~/bin/camview`, waits, and stops. It
   has no window and no Dock icon (`LSUIElement`).
4. **The path to camview is hard-coded.** An app that the Stream Deck starts does not get
   your shell `$PATH`. Therefore the launcher always looks in `~/bin/camview`.

### Two directories, and only one of them runs

| Directory | What it is |
|---|---|
| `streamdeck extras/apps/` | Build output. `Scripts/build-launchers.sh` writes here. Gitignored. |
| `~/bin/apps/` | The live apps. **The Stream Deck starts these.** |

**Nothing copies between the two.** After each build you must copy the bundles to
`~/bin/apps` yourself. If you forget, the Stream Deck continues to run the old apps and your
change has no effect. This is the first thing to check when a build "does nothing".

---

## 2. The main problem: macOS Local Network permission

This is the problem that made some buttons work and some buttons fail.

### What macOS requires

The console (`unvr.lan`) is on your LAN. macOS protects the LAN with **Local Network**
privacy. Each app must get its own permission before it can reach a local address. The
permission is per app, so 12 apps need 12 permissions.

The permission also covers a **child** process. `camview` runs as a child of the launcher
app, so macOS judges the child by the parent app's permission.

### Why the copies confused macOS

macOS identifies an app for this permission by the **Mach-O UUID** of its executable
(`LC_UUID`), together with the bundle identifier. These apps are ad-hoc signed and have **no
Team ID**, so the UUID is almost the only thing that tells them apart.

All 12 executables came from one `cp` of one binary. Therefore **all 12 had the same UUID**.
macOS treated the 12 apps as one app. It kept the first one it saw and ignored the rest.

This is what the system log showed when `driveway180.app` started (PID 64149 is
`driveway180`):

```
nehelper: No team ID found for (bundleID: local.mybundle.deck, name: deck)
nehelper: Got message for: deck (TEAMID.local.mybundle.deck PID 64149)
nehelper: Local network allowed by preference for deck (local.mybundle.deck)
```

macOS looked up **deck**, saw that deck had permission, and replied "allowed" — for deck.
So:

- `driveway180` never showed a dialog.
- `driveway180` never got permission.
- The connection from `camview` was refused.

The refusal looks like this in the log:

```
camview: nw_endpoint_handler_path_change [C1.1.1.1 IPv4#...:443 waiting path
         (unsatisfied (Local network prohibited), interface: en20, ipv4)]
camview: Task <...>.<1> HTTP load failed, 0/0 bytes (error code: -1009 [1:50])
```

`camview` then stops with exit 1, about 130 ms after it starts.

`TEAMID` in those lines is literal text. It is the placeholder that macOS uses when an app
has no Team ID.

> **Warning:** error `-1009` says "The Internet connection appears to be offline". That
> message is wrong and it wastes your time. The network is fine. macOS refused the
> connection.

### The workaround

`Scripts/build-launchers.sh` writes a **different `LC_UUID` into each copy**, after `strip`
and before `codesign`. A small Python block patches the bytes of the `LC_UUID` load command.

The UUID is **derived from the view name with SHA-256. It is not random.** This matters:

- The same name always gives the same UUID.
- A rebuild does not change the UUID.
- Therefore macOS keeps the permission. You approve each app one time only.

A random UUID would work too, but it would ask for all 12 approvals again after every build.

The cost is small: the UUID no longer matches a dSYM. The launcher is stripped and ships no
debug symbols, so nothing uses that match.

**Do not remove this step.** If you do, the buttons become unreliable again, and the failure
is silent.

---

## 3. The second problem: the app stops before you answer the dialog

The first time an app asks to reach the LAN, macOS puts a dialog on the screen:

> Allow "frontdoor" to find devices on local networks?

macOS **refuses the connection while it waits for your answer**. It does not pause the app.

The launcher makes one request and stops after about 130 ms. A person needs seconds to read
the dialog and click **Allow**. Therefore the press that shows the dialog is also the press
that is sure to fail.

A normal app does not have this problem. It stays alive, sees the new permission, and
connects again.

### The workaround

`main.swift` runs `camview` a second time if the first run fails. It waits `retryDelay`
(5 seconds) between the two runs.

If you click **Allow** within 5 seconds, the retry succeeds and the view changes on that same
press. If you are slower, push the button again.

The retry costs a broken button one extra request. That is acceptable. A button that names a
liveview that does not exist is a typo in `VIEWS`, and you fix it one time.

---

## 4. Other traps, already worked around

Each of these is solved. Read the comment at the code to see the detail.

| Trap | Where the fix is |
|---|---|
| A copied binary carries the linker's signature, which claims a resource seal the bundle cannot satisfy. `codesign -v` then fails. | `build-launchers.sh` re-signs each bundle with `codesign -s - --force`, **after** it writes `Info.plist`. |
| A rebuild in place does not change the directory mtime or birth time. `ls`, Finder and Spotlight then show stale data. | `build-launchers.sh` does `rm -rf` on each bundle and builds it new. |
| The prune step used to delete hand-made Automator apps, because they are also `.app`. | `Info.plist.template` writes a `CamviewGeneratedLauncher` key. The prune step deletes only bundles that have it. |
| `deletingPathExtension()` on `argv[0]` cut a real part of a name. A liveview named `Deck.2` arrived as `Deck`. | `main.swift` uses `lastPathComponent` alone. The copies have no extension. |
| A Stream Deck app does not get your `$PATH`. | `main.swift` hard-codes `~/bin/camview`. |
| The console rate-limits the API. Many fast requests return **HTTP 429**. | Do not push many buttons quickly while you test. Each `camview show` makes three requests. |
| The prune step compares names with case. `Deck.app` does not match `deck` in `VIEWS`, so it is pruned and made again as `deck.app`. | Known. If you rename a bundle in the Finder, the next build reverts the name in `streamdeck extras/apps/`. Renames in `~/bin/apps/` survive, because nothing writes there. |

---

## 5. How to debug a button that does nothing

Do these steps in order. Stop when you find the cause.

> **Note:** if `log show` replies `too many arguments`, your shell has its own `log`. Use the
> full path `/usr/bin/log` for every command below.

### Step 1 — Is it the app, or is it camview?

```sh
~/bin/camview list liveviews
```

- **It fails here.** The problem is camview, not the launcher. Check the host and the API
  key with `camview config`. Note that your terminal has Local Network permission, so this
  test does not prove that an app has it.
- **It works.** Check that your button name is in the list. Names match without case, but
  the name must exist. `VIEWS` in `Scripts/build-launchers.sh` must agree with this list.

### Step 2 — What did the launcher do?

Every launcher writes to the system log. This is the fastest check.

```sh
/usr/bin/log show --last 30m --info \
  --predicate 'subsystem == "com.peterichardson.camview"'
```

Read the result:

| What you see | What it means |
|---|---|
| Nothing at all | The app never started. The Stream Deck points at the wrong path, or you never copied the bundle to `~/bin/apps`. Go to step 5. |
| `> /Users/pete/bin/camview show <name>` and nothing after it | Success. |
| `failed (exit 1); retrying in 5.0s`, then nothing | The retry succeeded. This is normal on the first press after you allow the dialog. |
| `failed again (exit 1)` | Go to step 3. |
| `Failed to launch /Users/pete/bin/camview` | camview is not installed. Run `swift build -c release && cp .build/release/camview ~/bin/`. |
| The process name is **wrong** (for example, every line says `doorbell`) | The UUIDs are not unique. Go to step 4. |

### Step 3 — Is macOS blocking the network?

Run this, then push the button.

```sh
/usr/bin/log stream --debug --predicate 'process == "camview"' \
  | grep -iE "local network|reporting state (ready|failed)|HTTP load"
```

| What you see | What it means |
|---|---|
| `reporting state ready` | The network is fine. The failure is in the API. Look for HTTP 429 (rate limit) or 401 (bad API key). |
| `unsatisfied (Local network prohibited)` | macOS blocked it. Go to step 4. |

### Step 4 — Which app does macOS think started camview?

This is the important check. Run this, then push the button.

```sh
/usr/bin/log stream --info --predicate 'process == "nehelper"' \
  | grep -iE "local network|Got message for|team ID"
```

Compare the name in the log with the button you pushed.

| What you see | What it means |
|---|---|
| A **different** name (`Got message for: deck` when you pushed `driveway180`) | The UUIDs are not unique. Go to step 6. |
| The **correct** name, and `prompting` | Normal. Click **Allow** within 5 seconds. |
| The **correct** name, and `Local network allowed by preference` | The permission is good. |
| Nothing | macOS already decided. Open **System Settings → Privacy & Security → Local Network** and turn the app on. |

### Step 5 — Which folder does the Stream Deck really use?

```sh
/usr/bin/log show --last 1h --info \
  --predicate 'eventMessage CONTAINS "mybundle"' \
  | grep -o 'LSBundlePath"="[^"]*"' | sort -u
```

This prints the real path of each app the Stream Deck started. If it is not the path you
built to, copy the bundles. Run this from the top of the repository:

```sh
for view in $(grep -oE '^  [a-z0-9]+$' Scripts/build-launchers.sh); do
    src="streamdeck extras/apps/$view.app"
    dst=$(find "$HOME/bin/apps" -maxdepth 1 -iname "$view.app" -print -quit)
    [ -z "$dst" ] && dst="$HOME/bin/apps/$view.app"
    rm -rf "$dst/Contents"
    mkdir -p "$dst"
    cp -R "$src/Contents" "$dst/Contents"
    echo "   $(basename "$dst")"
done
```

Two details matter here:

- It copies `Contents`, not the whole bundle. This keeps the folder name that your Stream
  Deck button points at. `KatsAlley.app` stays `KatsAlley.app`.
- It removes the old `Contents` first. Without that, `cp -R` puts the new `Contents` **inside**
  the old one and the app breaks.

### Step 6 — Are the UUIDs unique?

```sh
cd ~/bin/apps
for a in *.app; do
  e=$(ls "$a/Contents/MacOS/")
  printf "%-18s %s\n" "$a" "$(dwarfdump --uuid "$a/Contents/MacOS/$e" | awk '{print $2}')"
done
```

Each app must show a different UUID. If two or more are the same, the bundles are old. Build
them again and copy them:

```sh
./Scripts/build-launchers.sh
```

### Step 7 — Is the bundle valid?

```sh
codesign -v ~/bin/apps/<name>.app && echo ok
plutil -p ~/bin/apps/<name>.app/Contents/Info.plist
ls ~/bin/apps/<name>.app/Contents/MacOS/
```

The name of the file in `MacOS/` is the liveview name that the launcher sends. It must be
lowercase and it must match `CFBundleExecutable`.

**You can rename the `.app` folder. You must not rename the file inside `MacOS/`.** The
folder name is only a label. The file name selects the liveview.

---

## 6. Quick symptom table

| Symptom | Most likely cause | Go to |
|---|---|---|
| Some buttons work, some never do | Shared Mach-O UUID | Step 6 |
| Every button fails after a rebuild | Bundles not copied to `~/bin/apps` | Step 5 |
| A button fails one time, then works | Permission dialog; normal | — |
| Every button fails at the same time | camview, host or API key | Step 1 |
| Buttons fail when you push many, fast | HTTP 429 rate limit | Wait |
| One button fails always, others fine | The liveview name does not exist | Step 1 |
| No log lines at all | The app never started | Step 5 |

---

## 7. What to do after you build

1. `./Scripts/build-launchers.sh`
2. Copy the bundles to `~/bin/apps` (see step 5).
3. Push each button one time. Click **Allow** on each dialog.
4. Check the result:

```sh
/usr/bin/log show --last 30m --info \
  --predicate 'subsystem == "com.peterichardson.camview"' \
  | grep streamdeck-launcher | sed 's/.*streamdeck-launcher\] //'
```

A button is good when its last `> ... show <name>` line has **no** `failed again` line after
it. A `retrying in 5.0s` line with nothing after it means the retry worked.

Step 3 is needed **only** when a view name is new. The UUID comes from the view name, so a
rebuild of an existing name keeps its permission.
