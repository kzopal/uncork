# Uncork

Runs Windows games on Apple Silicon Macs (macOS 14 or newer). Drop in an `.exe`, press Play.

Build it on the Mac (needs `xcode-select --install`, not full Xcode):

    ./build.sh

The first start downloads the engine (270 MB). Each game gets its own Windows environment in
`~/Library/Application Support/Uncork`. Uncork picks the renderer from the game's files:
DXMT for DirectX 10/11, Apple's D3DMetal for DirectX 12, d9vk for DirectX 9.

## Packages

A `.uncork` package is a zip with a game and its settings in one file. Drop it in and press Play.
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
names, installed before the first start. `environment`, `msync` and `advertiseAVX` work as well.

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
`~/Applications/Uncork.app/Contents/MacOS/uncork-cli doctor` and `uncork-cli run game.exe`.

Games with kernel anti-cheat (Valorant, Fortnite and similar) can't work.

## Credits and license

GPL-3.0. The engine recipe and launch environment come from
[Highball](https://github.com/gauthierpiarrette/highball), and the `.exe` reader follows
[Whisky](https://github.com/frankea/Whisky) (both GPL-3.0). Downloaded, not included:
Wine built by [Sikarugir](https://github.com/Sikarugir-App) (LGPL),
[DXMT](https://github.com/3Shain/dxmt), DXVK and d9vk, MoltenVK, Winetricks, and Apple's D3DMetal
(free, under Apple's Game Porting Toolkit license).
