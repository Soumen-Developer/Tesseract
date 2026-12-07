# Attribution

Tesseract is licensed under the [GNU General Public License v3.0 only](LICENSE)
(`GPL-3.0-only`). It learns from, and in later stages will build on, the open-source projects
below. Thank you to their authors.

> **Stage 1 (v0.1, live wallpapers) contains no code from any of these projects.** They are
> listed now because they shape the design of the stages to come. When code from one of them is
> brought in, the copied files keep their original copyright and licence headers, and the entry
> below is updated to name those files.

| Project | Author | Licence | How Tesseract uses it | Stage |
|---|---|---|---|---|
| [Mac Duo](https://github.com/DhananjayBhosale/MacDuo) | Dhananjay Bhosale | MIT | Reference for the lid-closing effect: the approach of capturing the screen and animating it as the lid closes. Tesseract's effect is written fresh. | 2 (lid effects) |
| [LidAngleSensor](https://github.com/samhenrigold/LidAngleSensor) | Sam Henri Gold | Apache-2.0 | His documentation of the MacBook lid-angle HID sensor report. Tesseract's sensor reader is written for Tesseract from that documented report layout. | 2 (lid effects) |
| [Atoll](https://github.com/Ebullioscopic/Atoll) | Ebullioscopic | GPL-3.0 | Reference for the notch island: window placement, states and activities. Pieces may be borrowed, with credit. | 3 (notch island) |
| [DynamicNotch](https://github.com/jackson-storm/DynamicNotch) | jackson-storm | GPL-3.0 | Reference for the notch island's shape and animation. Pieces may be borrowed, with credit. | 3 (notch island) |
| [mediaremote-adapter](https://github.com/ungive/mediaremote-adapter) | ungive | BSD-3-Clause | Planned for Now Playing: reads what's playing on macOS 15.4 and later. Its script and framework will be bundled with its licence. | 3 (notch island) |

## Licence compatibility

- **GPL-3.0** (Atoll, DynamicNotch): the same licence as Tesseract.
- **MIT** (Mac Duo) and **BSD-3-Clause** (mediaremote-adapter): permissive licences that are
  compatible with GPL-3.0. Their copyright notice and licence text must travel with any code
  taken from them.
- **Apache-2.0** (LidAngleSensor): compatible with GPL-3.0. Its notice must be kept with any code
  taken from it.

## Also built with

Apple's Swift, SwiftUI, AppKit, AVFoundation and SF Symbols. Badges in the README come from
[shields.io](https://shields.io).

## Adding an entry

If you bring code into Tesseract from another project:

1. Keep the original copyright and licence header at the top of every copied file, and add a
   line saying what was changed.
2. Add a row to the table above: project, author, licence, what was taken (name the files), and
   the stage.
3. Make sure the licence is compatible with GPL-3.0-only before merging.
