# Projects showcase pipeline

Every MindAttic project gets a tour video, a screenshot gallery and a description on
`https://mindattic.com/projects/{slug}/`, linked from the top of its README (MAT-T721, M.WEB-T97).
This page is the whole pipeline, from a recorded tour to the live site, and how to rebuild it when
only the lossy mp4s survive.

Names used below: `{Repo}` is the exact workspace folder / GitHub repo name (`SpaceGod.Game`);
`{slug}` is Repo lowercased with `.`, `_` and spaces turned into `-` (`spacegod-game`). The showcase
root is `R:\MindAttic\Capture`.

## 1. Record the tour

`/tour <name>` (or `agp tourgroup play [--only a,b]`) plays each app's tour through Auto.GamePlay and
records it with MindAttic.Media.Capture. Tours can run headless. The lossless master lands under
`R:\MindAttic\Media\Capture\TourGroup\<run>\NN-<entry>\` and stays there; nothing later moves it, it is
only referenced.

## 2. Export the showcase files

```
agp tourgroup showcase [runDir] [--all] [--force] [--group file]
```

Exports the newest run (every run with `--all`; an already-exported master is skipped unless
`--force`) into `R:\MindAttic\Capture\{Repo}\`:

| File | What it is |
| --- | --- |
| `{slug}-tour-NN.mp4` | The lossy, YouTube-ready copy: H.264 High, yuv420p, CRF 18, AAC 192k 48 kHz, `+faststart`, cropped to the window's client area, never upscaled. Its container metadata carries its own linkage: `title` = "{Repo} — tour", `artist` = "MindAttic", `comment` = JSON `{repo, slug, name, recordedUtc, master}`. |
| `{slug}-tour-NN.json` | Sidecar: repo, slug, name, title, recordedUtc, durationSec, width, height, sha256 and size of the mp4, master path, gallery[] and youtube `{videoId, url, uploadedUtc}` or null. |
| `gallery\{slug}-shot-NN.jpg` | Eight screenshots taken from the mp4 at evenly spaced times (first and last 5 % skipped), JPEG q=3, full resolution. |

## 3. Upload to YouTube

```
ytstudio upload-all
```

Auto.YouTubeStudio uploads every showcase mp4 not yet in its ledger, `R:\MindAttic\Capture\youtube.json`
(`{ "videos": [ { repo, file, sha256, size, videoId, url, title, uploadedUtc } ] }`, looked up by sha256
first, then by the path relative to the showcase root). A copy of the ledger is committed to the
Auto.YouTubeStudio repo as `data/youtube-ledger.json` so it survives the R: drive. Every uploaded
video's description ends with `mindattic-source: {Repo}/{name} sha256:{sha256}`, which is what lets
`ytstudio sync` rebuild the ledger from the channel alone.

## 4. Build the pages

```
powershell -File mindattic.com\tools\build-projects.ps1
```

`build-projects.ps1` (M.WEB-T98) reads only the repo list (`D:\Projects\MindAttic\docs\workspace-repos.json`),
the descriptions in `mindattic.com/projects/projects.json`, the showcase root and the YouTube ledger, and
writes:

- `mindattic.com/projects/index.htm`, the list of every project;
- `mindattic.com/projects/{slug}/index.htm`, one project's page: description, the YouTube embed
  (`https://www.youtube-nocookie.com/embed/{videoId}`) or a "Tour video coming soon" panel when the
  ledger has no URL yet, the gallery, and the GitHub link;
- `mindattic.com/projects/{slug}/shots/`, the gallery images copied from the showcase root.

`projects.json` (`{ "{Repo}": { title, tagline, description, kind, github } }`) is generated once from
each repo's docs and then edited by hand; the build never overwrites a hand edit.

You do not normally run this by hand: the deploy runs it (next step).

## 5. Publish

One command, from `D:\Projects\MindAttic\MindAttic.Deploy`, ships everything:

```
npm run deploy -- --site mindattic.com
```

mindattic.com is a member of the `mindattic-web` linked group, so this deploys the whole group
(MindAttic.Components tag, ryandebraal.com, mindatticcares.com, Hyperspace, mindattic.com). In its
"prepare sites" step mindattic.com's preDeploy hooks run `build-sites.ps1` and then `build-projects.ps1`,
so the generated pages are committed together with the pin commit in this repo. After the group's
pages are uploaded, the group's follower `mindattic-projects` uploads `mindattic.com/projects/**`
to `/mindattic.com/projects`. When nothing changed in MindAttic.Components, the deploy reuses the
current tag and skips the prepare step. In that case `mindattic-projects` runs `build-projects.ps1`
itself before it uploads, and the pages it regenerates are left in this repo for you to commit.

The projects upload sends only changed files. The remote folder holds `.deploy-manifest.json`
(path -> sha256 of what was last uploaded); a deploy hashes the local tree, sends the files whose hash
differs, then rewrites the manifest. Remote files are never deleted. A local copy of the manifest
(`MindAttic.Deploy/artifacts/ftp-manifests/mindattic-projects.json`) lets a dry run list what would go.

Other ways in:

- `npm run deploy -- --site mindattic.com --dry-run` shows the whole plan without writing,
  committing, pushing or uploading anything.
- `npm run deploy -- --site mindattic-projects` builds and uploads only the projects folder (its own
  `build-projects.ps1` hook runs; the generated pages are left for you to commit).
- The linked deploy refuses to start while a site repo or MindAttic.Components has uncommitted
  changes or is behind origin; commit first.

## Rebuilding from the lossy mp4s alone

If everything but the `{slug}-tour-NN.mp4` files is lost (masters, sidecars, galleries, ledger):

1. Each mp4 names itself: `ffprobe -show_entries format_tags=title,comment` gives the repo, slug,
   name and recording time from the `comment` JSON. Put each file back at
   `R:\MindAttic\Capture\{Repo}\{name}.mp4`.
2. Regenerate the sidecars and galleries: the sidecar's fields come from the metadata plus
   `ffprobe` (duration, size) and a sha256 of the file; the eight gallery shots are taken from the mp4
   exactly as in step 2. The `master` field keeps the old path, which may no longer exist; nothing
   downstream needs it.
3. Rebuild the YouTube ledger without re-uploading: `ytstudio sync` reads the channel and matches
   each video's `mindattic-source:` line to the local files by sha256, or restore
   `data/youtube-ledger.json` from the Auto.YouTubeStudio repo. Only videos missing from the channel
   are uploaded again by `ytstudio upload-all`.
4. `projects.json` is in this repo, so descriptions survive. Run the publish command from step 5;
   the pages, shots and upload all follow from the files above.

If the YouTube channel is gone too, `ytstudio upload-all` re-uploads every mp4 and writes a new
ledger, and the next deploy embeds the new video ids.
