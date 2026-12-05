# Publishing Project ECHO (itch.io, GitHub Releases, GitHub Pages)

Builds are produced by `.github/workflows/export.yml` with headless
**Godot 4.7.2 stable** (the same version recorded in `TEST_RESULTS.txt`).
Export settings live in `godot/export_presets.cfg`:

| Preset            | Output                                  | itch.io channel |
|-------------------|-----------------------------------------|-----------------|
| `Web`             | `build/web/index.html` (+ .wasm/.pck/.js) | `html5`         |
| `Windows Desktop` | `build/windows/ProjectECHO.exe` (pck embedded) | `windows` |
| `Linux`           | `build/linux/ProjectECHO.x86_64` (pck embedded) | `linux`  |
| `macOS`           | `build/macos/ProjectECHO.zip` (universal, ad-hoc signed) | `mac` |

## What the workflow does

| Trigger | Export + artifacts | GitHub Release assets | itch.io | GitHub Pages |
|---|---|---|---|---|
| Push a tag `v*` (e.g. `v0.3.0`) | yes | yes (tags containing `-` become pre-releases) | yes, if secrets are set | only if repo variable `DEPLOY_PAGES=true` |
| Pull request touching `godot/` or the workflow | yes | no | no | no |
| Actions → Export & Publish → Run workflow | yes | no | if "push_itch" ticked | if "deploy_pages" ticked |

If the itch.io secrets are missing, the itch job prints a notice and skips;
it never fails the run.

## The web build and the Python cognition service

ECHO can talk to `server/cognition.py` over HTTP, but it is **optional**: the
game has a built-in local policy (`scripts/cognition/local_policy.gd`) and
falls back to it whenever the service is unreachable. A browser build on
itch.io or GitHub Pages is served over HTTPS and cannot reach
`http://127.0.0.1:8765` (mixed content / private network), so web builds
force offline mode (`OS.has_feature("web")` in `world.gd`). Saves use
`user://`, which the browser stores in IndexedDB, so autosave still works per
browser. Desktop builds behave exactly like running from the editor and accept
the usual arguments after `--`, e.g.
`ProjectECHO.exe -- --python=http://127.0.0.1:8765 --fresh`.

## Why no COOP/COEP headers are needed

Godot 4's **multi-threaded** web export needs `SharedArrayBuffer`, which
browsers only enable on "cross-origin isolated" pages (headers
`Cross-Origin-Opener-Policy: same-origin` and
`Cross-Origin-Embedder-Policy: require-corp`). GitHub Pages cannot set custom
headers, and on itch.io it is an opt-in checkbox.

The `Web` preset therefore uses `variant/thread_support=false`
(single-threaded export). It runs on any static host, including GitHub Pages,
with no headers and no `coi-serviceworker` shim, and also works in Safari.
ECHO's renderer is already `gl_compatibility` (WebGL 2), and the game does
not use threads, so nothing is lost. If you ever switch to a threaded web
export, either tick "SharedArrayBuffer support" on itch.io, or add
[coi-serviceworker](https://github.com/gzuidhof/coi-serviceworker) to the web
build for GitHub Pages.

## One-time setup you need to do

### 1. Create the itch.io project page

1. Sign up or log in at <https://itch.io> and open
   **Dashboard → Create new project** (<https://itch.io/game/new>).
2. Title: `Project ECHO`. Note the **project URL** slug, e.g.
   `https://YOURNAME.itch.io/project-echo` → user `YOURNAME`, game `project-echo`.
3. **Kind of project: HTML** (so the web build can be played in the page;
   downloadable builds are still offered alongside it).
4. Classification: Games; Genre: Simulation. Add a short description, a cover
   image (630×500) and a few screenshots.
5. Embed options (shown once an HTML build exists):
   viewport **1600 × 900** (or 1280 × 720), tick **Fullscreen button**,
   tick **Automatically start on page load** if you like. Leave
   "SharedArrayBuffer support" unticked (not needed, see above).
6. Save as **Draft** for now. You can leave visibility on Draft/Restricted
   until the first upload looks right.

### 2. Get a butler API key

butler is itch.io's upload tool. CI downloads it automatically; you only
need a key.

1. Go to <https://itch.io/user/settings/api-keys>.
2. Click **Generate new API key**, give it a description such as
   "GitHub Actions Project-ECHO", and copy it. Treat it like a password.

(Alternative: install butler locally, run `butler login`, and use the key it
stores in `~/.config/itch/butler_creds`.)

### 3. Add the secrets to GitHub

In <https://github.com/Jmiller47904/Project-ECHO/settings/secrets/actions>
→ **New repository secret**:

| Name | Value |
|---|---|
| `BUTLER_API_KEY` | the key from step 2 |
| `ITCH_USER` | your itch.io username (the `YOURNAME` part) |
| `ITCH_GAME` | the project slug (e.g. `project-echo`) |

`ITCH_USER` and `ITCH_GAME` are not secret; you may add them as repository
**variables** instead (Settings → Secrets and variables → Actions →
Variables). The workflow accepts either.

Or with the GitHub CLI:

```sh
gh secret set BUTLER_API_KEY -R Jmiller47904/Project-ECHO     # paste when prompted
gh variable set ITCH_USER -R Jmiller47904/Project-ECHO -b YOURNAME
gh variable set ITCH_GAME -R Jmiller47904/Project-ECHO -b project-echo
```

### 4. (Optional) Enable GitHub Pages

1. **Settings → Pages → Build and deployment → Source: GitHub Actions.**
2. To deploy on every release tag, add repository variable
   `DEPLOY_PAGES` = `true`. Otherwise run the workflow manually with
   "deploy_pages" ticked.
3. The game appears at <https://jmiller47904.github.io/Project-ECHO/>.

### 5. Publish a release

```sh
git checkout main && git pull
git tag v0.3.0          # matches config/version in godot/project.godot
git push origin v0.3.0
```

Watch **Actions → Export & Publish**. When it is green:

- The GitHub Release for the tag has the web, Windows, Linux and macOS archives.
- itch.io shows four uploads (channels `html5`, `windows`, `linux`, `mac`).

### 6. Finish the itch.io page after the first push

1. Open your project's **Edit game** page → Uploads.
2. On the `html5` upload tick **"This file will be played in the browser"**
   (only needed once; later pushes to the same channel keep the setting).
3. Make sure the `windows`, `linux` and `mac` uploads have the right platform
   checkboxes (butler usually sets these from the channel names).
4. Set the visibility to **Public** and save.

## Notes for players (put these on the itch.io page)

- **macOS:** the app is ad-hoc signed but not notarized. First launch:
  right-click the app → Open → Open, or run
  `xattr -dr com.apple.quarantine "Project ECHO.app"`.
- **Windows:** SmartScreen may warn about an unknown publisher; choose
  "More info → Run anyway".
- **Linux:** `chmod +x ProjectECHO.x86_64` if the itch app does not do it.
- Browser saves are stored per browser and are lost if site data is cleared.

## Exporting locally

1. Install Godot 4.7.2 and its export templates (Editor → Manage Export Templates).
2. Open `godot/project.godot`, then **Project → Export…** and pick a preset, or
   from a terminal:

   ```sh
   cd godot
   godot --headless --import
   godot --headless --export-release "Web" ../build/web/index.html
   ```

3. Test the web build with any static server, e.g.
   `python -m http.server -d build/web 8000` and open <http://localhost:8000>.

## Changing the Godot version

Update `GODOT_VERSION` in `.github/workflows/export.yml` to the exact
version used in the editor (e.g. `4.7.3`). The cache key changes
automatically, so CI will download the new editor and templates.
