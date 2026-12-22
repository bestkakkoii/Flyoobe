# OneStep Upgrade

[English](README.md) · [繁體中文](README.zh-TW.md) · [简体中文](README.zh-CN.md)

**One file, one click: from Windows 10 to Windows 11.** Your files, programs and accounts stay. Windows itself comes straight from Microsoft and is checked before use.

**[Download onestep_upgrade.exe](https://github.com/bestkakkoii/Flyoobe/releases/latest/download/onestep_upgrade.exe)** · free and open source

![The start page of OneStep Upgrade](docs/images/start_en.png)

## How to use it

1. Save your work and make a backup of your important files.
2. Plug in the charger and open `onestep_upgrade.exe`. When Windows asks for permission, click **Yes**.
3. Choose the language and click **Upgrade to Windows 11**.

The program downloads about 9 GB and installs Windows 11. This takes one to several hours, and the computer restarts by itself several times. After you sign in, the program tells you that it is done. For the next 10 days you can return to Windows 10 in **Settings > System > Recovery > Go back**.

**Windows shows a blue warning?** The file has no paid signature yet, so Windows does not know it. If you downloaded it from this page, click **More info** and then **Run anyway**. Smart App Control may block it completely; please do not switch off that protection only for this program.

## What you need

- Windows 10 version 2004 or newer (Home, Pro or Pro for Workstations). An older Windows 10 needs its updates first.
- A 64-bit computer with 4 GB of memory, two processor cores and 45 GB of free space on drive C:. The program can remove temporary files of Windows for you.
- An internet connection.

## Good to know

- **Activation.** The program installs *Windows 11 Pro for Workstations*. Without a licence for that edition, Windows shows “not activated”. Under **More choices** you can keep your present edition instead. The program contains no licence and bypasses no activation.
- **Older computers.** If your computer does not meet Microsoft's requirements for Windows 11, the program tells you before it starts. The upgrade can still work, but Microsoft does not support it and may hold back updates.
- **Language.** All 38 languages that Microsoft offers for Windows 11. A language other than your present one is added after the upgrade.
- **Lighter Windows 11.** One switch stops background apps, the preloading of Edge and advertising in Windows. You see each change and what you lose, and one button puts everything back. Open the program on Windows 11 to use only this part. Defender, the firewall, updates and restore points stay on.

## If it stops

The window says in one sentence what happened and what to do next. **Technical details** has the full record for a helper; links, keys and passwords are removed from it.

## Origin and licences

This repository is a fork of [builtbybel/Flyoobe](https://github.com/builtbybel/Flyoobe) and is not an official version of it. Thanks to its author, whose work showed the way ([upstream readme](docs/upstream_readme.md)). [MIT licence](LICENSE). [Fido](https://github.com/pbatard/Fido) is included under the [GPL](xeon_upgrade/vendor/fido_license.txt). Windows is a trademark of Microsoft; this program does not come from Microsoft.

For developers: [how it works and how to build it](xeon_upgrade/README.md).
