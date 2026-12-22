# 一键升级

[English](README.md) · [繁體中文](README.zh-TW.md) · [简体中文](README.zh-CN.md)

**一个文件、点一下，就从 Windows 10 升级到 Windows 11。** 文件、程序和账户都会保留。Windows 直接从微软下载，使用前会先核对。

**[下载 onestep_upgrade.exe](https://github.com/bestkakkoii/Flyoobe/releases/latest/download/onestep_upgrade.exe)** · 免费、开源

![一键升级的开始画面](docs/images/start_zh-CN.png)

## 使用方法

1. 保存工作，并备份重要文件。
2. 接通电源，打开 `onestep_upgrade.exe`。Windows 询问时点**是**。
3. 选择语言，点**升级到 Windows 11**。

程序会下载约 9 GB 并安装 Windows 11，需要一到数小时，电脑会自动重启数次。登录后，程序会告诉您已经完成。之后 10 天内，都可以在**设置 > 系统 > 恢复 > 返回**回到 Windows 10。

**Windows 出现蓝色警告？** 这个文件还没有付费签名，所以 Windows 不认识它。如果是从本页下载的，请点**更多信息**，再点**仍要运行**。智能应用控制可能会完全拦截它；请不要只为了本程序关闭这项保护。

## 需要什么

- Windows 10 版本 2004 或更新版本（家庭版、专业版或专业工作站版）。更旧的 Windows 10 请先安装更新。
- 64 位电脑、4 GB 内存、两个处理器核心，C: 盘有 45 GB 可用空间。程序可以帮您清除 Windows 的临时文件。
- 网络连接。

## 请先了解

- **激活。** 程序安装的是 *Windows 11 专业工作站版*。没有该版本的许可证时，Windows 会显示“未激活”。您可以在**更多选项**中改为保留当前的版本。本程序不含任何许可证，也不会绕过激活。
- **较旧的电脑。** 如果电脑不符合微软对 Windows 11 的要求，程序会在开始前告诉您。升级仍可能成功，但微软不提供支持，也可能不提供更新。
- **语言。** 支持微软为 Windows 11 提供的全部 38 种语言。与当前不同的语言会在升级后添加。
- **让 Windows 11 更轻快。** 一个开关就能停止后台程序、Edge 预先加载和 Windows 内的广告。每一项都会说明改了什么、代价是什么，点一下即可全部还原。在 Windows 11 上打开本程序，也能只使用这部分。Defender、防火墙、更新和还原点都保持开启。

## 如果停止了

窗口会用一句话说明发生了什么，以及接下来该怎么做。**技术细节**有完整记录，可以交给协助您的人；其中的链接、密钥和密码已经移除。

## 来源与许可

本项目是 [builtbybel/Flyoobe](https://github.com/builtbybel/Flyoobe) 的分支，不是它的官方版本。感谢原作者的成果（[上游说明](docs/upstream_readme.md)）。采用 [MIT 许可](LICENSE)，并依 [GPL](xeon_upgrade/vendor/fido_license.txt) 内含 [Fido](https://github.com/pbatard/Fido)。Windows 是微软的商标；本程序并非由微软提供。

开发者请看：[运作方式与构建](xeon_upgrade/README.md)（英文）。
