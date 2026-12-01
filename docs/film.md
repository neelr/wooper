# Film tab

Film is available on both regular iPhones and Flippy, folded or expanded. It uses
PhotosPicker (selected-item access, current encoding) or Files, applies a default
look, and saves a new full-resolution sRGB JPEG via add-only Photos access. No
photo is uploaded. Live Photos are imported as stills; unsupported RAW decoders
report an error without replacing the current edit. This is an import/editor
feature, not a live camera.

Three scene-oriented looks keep the choice small:

- **Astia 100F / everyday**: softer color for people and ordinary scenes.
- **Velvia 50 / nature**: vivid color for foliage, skies and landscapes.
- **Superia 800 / night**: stronger cool/green shadow color and warm highlights.

These are existing Fuji film emulations from the RawTherapee/G'MIC collection,
applied at 100% by default. No additional custom color grade, grain or glow is
enabled by default. They are community emulations, not Fujifilm's proprietary
in-camera algorithms. We did not bundle the unrelated X-Trans Classic Chrome
downloads whose redistribution permission is unclear.

Light and strength are visible. Warmth, grain and glow live under Fine Tune. Hold
Compare to view the original. The last source and recipe survive reopening. Reset
restores the selected look. Importing a valid new photo replaces the local draft;
the source in Photos/Files is never modified. Photo save requests occur only on
Save Photo, with inline success/error feedback.

## Research and licensing

Reviewed December 1, 2026:

- [Chromagraph](https://apps.apple.com/us/app/chromagraph-camera/id6803329435):
  curated rendering from RAW, then limited color/exposure/texture adjustments.
  Its proprietary color science is not used or reproduced here.
- [Dazz Cam](https://apps.apple.com/us/app/dazz-cam-vintage-camera/id1422471180)
  and [NOMO](https://apps.apple.com/us/app/nomo-cam-point-and-shoot/id1362548649):
  immediate finished looks rather than a large editing workflow. US ratings at
  review were roughly 116k and 48k, a popularity proxy rather than install counts.
- [RawTherapee](https://github.com/RawTherapee/RawTherapee),
  [darktable](https://github.com/darktable-org/darktable), and
  [AgX Emulsion/Spektrafilm](https://github.com/andreavolpato/spektrafilm):
  established open-source references. Their app/engine code is not bundled.
- [RawTherapee film profiles](https://rawpedia.pixls.us/film_simulation/): the
  three adapted LUT data files are CC BY-SA 4.0, credited separately in
  `Wooper/Film/Looks`. The in-app About Film view exposes their attribution.
  `scripts/prepare-film-looks.py` reproduces their Hald-to-cube conversion.
- [Community feedback](https://www.reddit.com/r/Rawtherapee/comments/1o3763x/whose_cluts_do_i_trust_film_simulation/)
  recommends this collection for consistency, while acknowledging that its
  profiles are approximations. [Fujifilm's guide](https://www.fujifilm-x.com/en-gb/learning-centre/get-to-grips-with-film-simulation-modes/)
  describes Astia's softer contrast and Velvia's vivid, nature-oriented palette.
- [Apple CIRAWFilter](https://developer.apple.com/documentation/coreimage/cirawfilter)
  and [color cubes](https://developer.apple.com/documentation/coreimage/cicolorcubewithcolorspace)
  supply the native decoding and GPU rendering path.

## Rendering and verification

The same Core Image graph powers previews and export: exposure/white balance,
an sRGB color cube, strength interpolation, optional thresholded highlight glow,
and optional monochrome grain. RAW preserves camera white balance with reduced local
tone mapping. Preview decode is capped at 2000 pixels and materialized once in
half-float linear color; original source resolution is used for saving. Serial
actor ownership and cancellable/debounced preview requests keep expensive work
off the main thread and prevent stale previews from replacing newer edits.

Run `bash scripts/test-film.sh` on macOS to check neutral rendering, profile
loading, grain/glow bounds, EXIF orientation, atomic draft replacement/recovery,
recipe persistence, unchanged source bytes and export dimensions. UI checks use
the actual Film sources in a small iOS host to avoid the device-only DS library.
Also verified a Nikon NEF at 4256×2832 through import and full-resolution export.
