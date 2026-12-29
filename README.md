# Uncork

Runs Windows games on Apple Silicon Macs (macOS 14 or newer). Drop in a game, press Play.

## Install

1. Download `Uncork.dmg` from [Releases](https://github.com/kzopal/uncork/releases/latest), open it
   and drag Uncork into Applications.
2. Open Uncork. It isn't signed by Apple, so macOS may block it the first time: go to
   System Settings > Privacy & Security and click **Open Anyway**.
3. Click **Set Up** (a one-time 440 MB download).

## Add a game

Bring your own games; none are included. Drop any of these onto the window:

- **a `.zip` of the game's folder**. If it has more than one program, Uncork asks which one is the game
- the game's folder
- the game's `.exe`, or its installer (`.exe` or `.msi`)

Press Play. The gear has the graphics settings. Uncork picks the renderer from the game's files: DXMT
for DirectX 10/11, Apple's D3DMetal for DirectX 12, Wine's own for DirectX 9. Each game gets its own Windows
environment in `~/Library/Application Support/Uncork`.

## Packages: a zip with settings

A package is a game zip that also says how to run the game, so nobody has to set anything up.
Make one from a game's settings with **Make Package…**, or by hand: put this `uncork.json` next to
the game's folder and zip both (`.zip` works too, and so does dropping the unzipped folder).

    {
      "name": "My Game",
      "exe": "game/MyGame.exe",
      "arguments": "-windowed",
      "components": ["vcrun2022"],
      "graphics": { "renderer": "d3dmetal", "fpsCap": 60, "rayTracing": true }
    }

Only `exe` is required. Renderers: `automatic`, `dxmt`, `d3dmetal`, `dxvk`, `wined3d`. Other graphics
switches: `metalFXUpscaling`, `dlssToMetalFX`, `retina`, `performanceHUD`. `components` are Winetricks
names, installed before the first start. `environment`, `msync`, `advertiseAVX` and `fastX87` (the
speed-up for old 32-bit games) work as well.

Games with a mod loader can have switches for their mods, which show up under Mods in the game's
settings. Each one is a line in the loader's settings file; off puts a `;` in front of it:

    "mods": [
      { "name": "Better Camera", "on": true, "file": "game/ModLoader.ini", "line": "Camera=Camera.dll" },
      { "name": "Old Camera", "file": "game/ModLoader.ini", "line": "Old=Old.dll", "excludes": ["Better Camera"] }
    ]

A package holds the game's folder, not registry entries, so games that need their installer to have
run may not work from one.

## Troubleshooting

If a game won't start, try another renderer in its settings, then Show Log. From Terminal:
`/Applications/Uncork.app/Contents/MacOS/uncork-cli doctor` and `uncork-cli run game.exe`.

Games with kernel anti-cheat (Valorant, Fortnite and similar) can't work.

## Build it yourself

Needs `xcode-select --install`, not full Xcode. `./build.sh` puts Uncork in `~/Applications`.

## Credits and license

GPL-3.0. The engine recipe and launch environment come from
[Highball](https://github.com/gauthierpiarrette/highball), and the `.exe` reader follows
[Whisky](https://github.com/frankea/Whisky) (both GPL-3.0). Downloaded, not included:
Highball's build of CrossOver's Wine (LGPL), libraries from
[Sikarugir](https://github.com/Sikarugir-App), [x87sidecar](https://github.com/athei/x87sidecar),
[DXMT](https://github.com/3Shain/dxmt), DXVK and d9vk, MoltenVK, Winetricks, and Apple's D3DMetal
(free, under Apple's Game Porting Toolkit license).
