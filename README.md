# Flyoobe

> **本分支：Windows 11 26H2 專業工作站版升級工具（非上游官方發行）**。目前原始碼版本為 **0.2.0**，依實際 amd64／CPU 指令能力支援多種 Intel、AMD 處理器，保留應用程式、檔案及既有帳號，並提供可追查錯誤與可還原設定。[使用與建置說明](xeon_upgrade/README.md) · [本次變更](xeon_upgrade/release_notes.md) · [驗證紀錄](xeon_upgrade/verification.md)。**尚未發布 0.2.0 安裝檔；現有 `xeon-v0.1.1` 發行檔仍有 Xeon 型號限制。** 以下保留上游 README；其中下載連結屬於 builtbybel 的上游產品。

> [!CAUTION]
> **SECURITY ALERT: Fake websites and repositories are impersonating Flyoobe.**
>
> `flyoobe.com` and the GitHub account `github.com/flyoobe` are **not affiliated with this project**. Do not download Flyoobe from either location. Official releases are published only through [`github.com/builtbybel/Flyoobe`](https://github.com/builtbybel/Flyoobe/releases). Read the original community report in [Discussion #491](https://github.com/builtbybel/Flyoobe/discussions/491).

**Flyoobe is a focused Windows setup companion for people who want to make deliberate choices instead of clicking through somebody else's defaults.**

> [!IMPORTANT]
> **Flyoobe 3 has begun rolling out, and the project has changed substantially.** The application was rebuilt around a smaller, cleaner core. The refactored 3.x source is still being prepared for publication, so the source currently visible in this repository represents the previous generation. It will be replaced as soon as the new structure is ready to be maintained in public, not merely uploaded in a hurry.

[Official downloads](#official-downloads) · [Read the changelog](CHANGELOG.md) · [Explore the documentation](docs/README.md)

## Official downloads

<p align="center">
  <a href="https://github.com/builtbybel/Flyoobe/releases/latest">
    <img width="100%" src="assets/flyoobe-3-release-banner.png" alt="Download Flyoobe 3">
  </a>
</p>

<h3 align="center">Flyoobe 3</h3>

<p align="center">
  <a href="https://github.com/builtbybel/Flyoobe/releases/latest"><img src="https://img.shields.io/badge/CURRENT-Flyoobe_3-0078D4?style=for-the-badge&amp;logo=windows11&amp;logoColor=white" alt="Flyoobe 3 is current"></a>
  <a href="https://github.com/builtbybel/Flyoobe/releases/latest"><img src="https://img.shields.io/badge/DOWNLOAD-LATEST-7B5CFA?style=for-the-badge&amp;logo=github&amp;logoColor=white" alt="Download the latest release"></a>
</p>

<p align="center">
  <strong>The current generation and the version receiving active development.</strong><br>
  Set up Windows, review recommendations, choose apps, remove unwanted packages,<br>
  reuse recipes and add optional Setup Actions from one focused application.
</p>

<p align="center"><strong><a href="https://github.com/builtbybel/Flyoobe/releases/latest">⬇️ Download the latest Flyoobe release</a></strong></p>

<details>
<summary><strong>Looking for an older version?</strong> Flyoobe 2.4 and Flyby11 Classic are still available.</summary>

### Flyoobe 2.4

The previous complete Flyoobe application with its original OOBE customization, debloating and upgrade workflow.

**[⬇️ Download Flyoobe 2.4.854](https://github.com/builtbybel/Flyoobe/releases/download/2.4.854/FlyoobeApp.zip)**

### Flyby11 Classic

The small legacy tool for the familiar Windows 10 → 11 in-place upgrade on unsupported hardware. Choose this only when the classic upgrade workflow is all you need.

**[⬇️ Download Flyby11 Classic](https://github.com/builtbybel/Flyoobe/releases/download/2.4.854/Flyby11-classic-deprecated.zip)**

These versions remain available for deliberate legacy use, but neither represents active development.

</details>

## How a small bypass became Flyoobe

This project started as **Flyby11**, a deliberately small answer to a very specific problem: perfectly usable PCs being stopped at the Windows 11 hardware checks.

Flyby11 helped people get through the installation door. But once they were inside, the more interesting questions began: Which defaults should stay? Which apps are useful? What should be removed? How can the same setup be repeated without turning the whole thing into an unreadable script?

That became **Flyoobe**.

Flyoobe 2 grew into an ambitious OOBE and upgrade toolbox. It proved the idea, but it also accumulated several ways of doing the same job. Flyoobe 3 is the reset: the useful ideas kept, the accidental complexity removed, and the workflow rebuilt around a simple overview of recommendations and personal choices.

Apparently software grows up much like people do: it stops trying to impress everyone at once and develops strong opinions about sensible defaults and tidy folders.

## What Flyoobe is now

Flyoobe 3 treats Windows setup as a short, understandable review instead of a maze of tweak pages.

- Check the PC against transparent, file-based recommendations.
- Separate real differences from choices that are simply personal.
- Configure accounts, networking, browsers, apps, personalization and Windows Update from one setup flow.
- Review and remove preinstalled apps only after confirmation.
- Export repeatable recipes without embedding opaque code in them.
- Extend the post-install workflow with optional, local **Setup Actions**.
- Open the Windows upgrade path when the machine and scenario call for it.

The interface intentionally uses native Windows controls. It is modern where that helps, but it borrows some clarity, colour and friendliness from Windows 7, the last Windows version that seemed to know where everything lived.

## Current repository status

| Part | Status |
|---|---|
| Flyoobe 3 releases | Active |
| Refactored Flyoobe 3 source | Being prepared; coming soon |
| Source currently on the default branch | Previous Flyoobe generation |
| Setup Actions | New optional extension model |
| Flyby11 | Historical predecessor; retained but no longer actively maintained |
| Flyoobe Extensions | Retired and replaced by Setup Actions |

This temporary split is intentional. A large refactor deserves a source tree that can be understood after the release-day coffee has worn off.

## Optional Setup Actions

Setup Actions add small PowerShell-based jobs without turning Flyoobe itself into a collection of hard-coded utilities. Actions can provide descriptions, selectable commands, live output and recipe integration in explicitly approved cases.

They are optional and disabled by default.

### Install the Actions asset

1. Download the **Actions** asset from the [release page](https://github.com/builtbybel/Flyoobe/releases/latest).
2. Extract the included `Actions` folder into Flyoobe's `Data` folder. The resulting path should look like `Data\Actions\<action-id>\action.ini`.
3. Open **Settings > Advanced** in Flyoobe and enable **Setup Actions**.

The packages maintained for the optional asset live in [`Actions`](Actions). The complete authoring and safety guide is in [`docs/setup-actions.md`](docs/setup-actions.md).

> [!CAUTION]
> Setup Actions are PowerShell. Read an action before running it, especially when it requests administrator rights or downloads code. Flyoobe never runs an action merely because the package exists.

## Flyby11 and the old source

Flyby11 remains in the repository because it is where this project began and because the classic upgrader still explains an important part of Flyoobe's history. It is now legacy software and is not actively maintained.

The same applies to the previous Flyoobe implementation currently present in the source tree. It remains available during the transition, but new development targets the refactored Flyoobe 3 codebase. See [`docs/legacy.md`](docs/legacy.md) for the exact distinction.

## A note about unsupported Windows upgrades

Hardware-check workarounds do not turn unsupported hardware into supported hardware. Microsoft can change setup behavior or update eligibility, and newer Windows releases may introduce requirements that software cannot bypass. Keep backups and understand the trade-off before upgrading.

---

## Keep the bee flying 🐝

<p align="center">
  <strong>Flyoobe is built independently and shared freely.</strong><br>
  If it saved you time or kept a good PC useful for longer, you can help me continue developing it.<br><br>
  <a href="https://www.paypal.com/donate?hosted_button_id=MY7HX4QLYR4KG"><strong>❤️ Support Flyoobe development</strong></a>
</p>

<p align="center"><em>Thank you for testing, reporting the strange corners of Windows setup, and giving this little bee far more places to fly than I expected when Flyby11 began.</em></p>
