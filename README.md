# Potato Check

**Did your last update make your Roblox game heavier for low-end phones, and what caused it?**

A free Roblox Studio plugin. Press **Scan** and get a score out of 100, the things that cost the most points, and what changed since your last scan. It only reads your place and never changes it.

[Bahasa Indonesia](#bahasa-indonesia)

<img src="screenshot.png" width="364" alt="Potato Check panel showing 88 out of 100, 12 points lower than the last scan, with a list of what costs points">

## What it does

- **Score out of 100** for the whole place, with a plain verdict.
- **Before and after.** Every scan is compared to the last one, even after you restart Studio. Use **Set as baseline** to compare against a version you choose.
- **Reads your scripts.** Finds loops that may never pause, and `GetDescendants` or `Instance.new` running on every frame. Click one to open the script at that line.
- **Click a problem** to select those objects.
- **Report** you can copy to a teammate or an AI assistant.
- English and Bahasa Indonesia.

## Install

1. Download `PotatoCheck.lua` from [Releases](../../releases/latest).
2. In Studio, open the **Plugins** tab and click **Plugins Folder**.
3. Put the file in that folder. If the plugin does not show up, restart Studio.
4. Click **Potato Check** in the Plugins tab.

## How the score works

The score starts at 100. Nothing is lost up to the first number, and the most is lost at the second.

| Check | No loss up to | Full loss at | Most points |
| --- | ---: | ---: | ---: |
| Parts in Workspace | 5,000 | 30,000 | 15 |
| Unanchored parts, not counting characters | 100 | 1,500 | 12 |
| Lights with shadows | 10 | 60 | 12 |
| Particles alive at once (Rate × longest Lifetime) | 400 | 4,000 | 12 |
| Different textures | 100 | 600 | 10 |
| See-through parts | 200 | 2,000 | 8 |
| Precise mesh collisions | 30 | 400 | 8 |
| Lights that are on | 80 | 400 | 6 |
| Tiny parts casting shadows | 400 | 4,000 | 6 |
| Highlights that are on | 5 | 30 | 4 |
| StreamingEnabled off with more than 5,000 parts | | | 10 |
| Script problems (10 per endless loop, 5 for the others) | | | 30 |

A place with an endless loop never scores above 50, because that can freeze the game.

80 and up looks safe, 60 is okay, 40 is heavy, below that is likely to lag.

## Limits

- **It is an estimate, not an FPS test.** The numbers above are rules of thumb I picked, not Roblox limits. Always try a real phone.
- It only sees what is in the place while editing, not things your scripts create during play.
- Script checks look at the text of each script. They can miss problems or flag code that is fine.
- An unpublished place is remembered by its file name, so two with the same name share a history.

To see exactly which objects cost draw calls, [Performance Heatmap](https://github.com/mattqdev/Performance-Heatmap) goes deeper and works well next to this.

## Bahasa Indonesia

Plugin Roblox Studio gratis buat ngecek seberapa berat game kamu di HP kentang. Tekan **Cek**, nanti muncul nilai dari 100, penyebab terbesarnya, dan apa yang berubah sejak pengecekan terakhir. Plugin ini cuma membaca, nggak mengubah game kamu.

**Cara pasang**

1. Download `PotatoCheck.lua` dari [Releases](../../releases/latest).
2. Di Studio, buka tab **Plugins**, klik **Plugins Folder**.
3. Taruh filenya di folder itu. Kalau belum muncul, buka ulang Studio.
4. Klik **Potato Check** di tab Plugins. Tombol **ID** mengganti bahasa.

Nilainya perkiraan, bukan tes FPS. Tetap coba di HP asli.

## Development

Edit the files in `src/`, then run `bash build.sh` to rebuild `PotatoCheck.lua`. Run the tests with [Luau](https://github.com/luau-lang/luau/releases): `luau tests/run.luau`.

## License

[MIT](LICENSE)
