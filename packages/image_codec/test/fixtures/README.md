# Asset catalog test fixtures

Everything here is either made for xcross (same license as xcross), encoded
by local tools from synthetic images made for xcross, or third-party
material under a permissive license listed below. Nothing here may embed
Apple (or other non-redistributable) fonts, artwork or icons.

| Path | Source | License |
| --- | --- | --- |
| `pdf/shapes.*`, `pdf/gradient.*`, `pdf/image.pdf` | synthetic; PDFs from the `.svg` via `rsvg-convert -f pdf`, references via `sips` | same as xcross |
| `pdf/fax_*` | synthetic bitmap, CCITT G3/G4 encoded locally | same as xcross |
| `pdf/text_fonts.pdf` | built by `pdf/make_text_fonts.py` from a renamed subset ("XTSans") of Fira Code Regular | embedded font: SIL Open Font License 1.1, (c) The Fira Code Project Authors; rest same as xcross |
| `fonts/box.*` | "RasterTest", hand-made two-glyph font | same as xcross |
| `svg/*.svg` (top level) | written for xcross; references from `rsvg-convert` | same as xcross |
| `svg/actool/` | see `svg/actool/README.md` (Feather MIT, Heroicons MIT, Material Symbols Apache-2.0, own files) | per file |
| `heif/`, `color/` | synthetic gradients/patterns (`heif/src_*.png`), encoded with `sips`, `avifenc`, `ffmpeg`; references from `sips`/ImageIO and FFmpeg | same as xcross |
| `hevc/`, `av1/` | synthetic content encoded locally (x265 / libaom); expected hashes from FFmpeg / dav1d decodes | same as xcross |

The `sips`-made HEIC/PNG files carry Apple's standard ICC color profiles
(Display P3 etc.) as image metadata, as every image written by macOS does.
