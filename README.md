<p align="center">
    <a href="README.ru.md">🇷🇺 Русский</a>
</p>

# ReVanced Extended Module

This project builds patched APKs and Magisk/KernelSU modules for YouTube and
YouTube Music from the ReVanced Extended and Reseam ecosystem.

Get the [latest CI release](https://github.com/Tenn888/revanced-extended-module/releases).

## Included builds

- ReVanced Extended YouTube:
  - `21.39.525`
  - `21.13.164`
  - `20.05.46`
- ReVanced Extended YouTube Music:
  - `9.40.51`
  - `9.15.51`
  - `8.30.54`
- Reseam YouTube: latest supported version
- Reseam YouTube Music: latest supported version

The Extended builds use `anddea/revanced-patches` and the Reseam builds use
`Reseam/patches`. The builder is implemented with the Reseam CLI and creates both
APK and root-module variants, where applicable.

Use [**zygisk-detach**](https://github.com/j-hc/zygisk-detach) to prevent the Play
Store from replacing or updating the stock apps when using root modules.

## Installation

<details>
<summary><big>Non-root APKs</big></summary>

1. Install [Reseam GmsCore](https://github.com/Reseam/gmscore/releases). It is required to sign in to a Google account and use Google services in patched apps.
2. Download and install the matching APK from [Releases](https://github.com/Tenn888/revanced-extended-module/releases/).
3. To update, install the newer APK over the existing version.

</details>

<details>
<summary><big>Root modules</big></summary>

1. Flash the module ZIP through Magisk or KernelSU and reboot the device.
2. In KernelSU, open **Superuser**, select YouTube or YouTube Music, and disable **Unmount modules**. If the **Custom** section is available, change the setting there.
3. To update, use the root manager's update function or flash the newer ZIP over the existing module.
4. To prevent Google Play from replacing the stock app, install [zygisk-detach](https://github.com/j-hc/zygisk-detach/releases) and detach YouTube or YouTube Music.

</details>

## Troubleshooting the classic module mount method

For example:
- **"Reflash needed"** errors after rebooting
- **"Suspicious mount detected"** warnings from root detection apps

Consider using [rvmm-zygisk-mount](https://github.com/j-hc/rvmm-zygisk-mount),
which can provide a Zygisk-based mount and improve compatibility with modern
root setups.

## Building Locally

### Requirements

- Linux x86_64
- Java 21
- `curl`, `git`, `jq`, `unzip`, and `zip`

### On Linux
```console
$ git clone https://github.com/Tenn888/revanced-extended-module --depth 1
$ cd revanced-extended-module
$ ./build.sh
```

## Automated builds

The GitHub Actions CI workflow checks for patch and app updates daily at 21:00 UTC.
When updates are found, it creates a numbered release, publishes APK and module
ZIP files, and updates the module update JSON files on the `update` branch.
