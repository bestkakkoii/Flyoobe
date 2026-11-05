针对 **Intel Xeon E5-2680 v4 / 32 GB / x64 简体中文 Windows** 的 Flyoobe 分支预发布版。

下载 `flyoobe_xeon_upgrade.exe`，打开后点击「一键升级」，允许 Windows 管理员授权。正常流程自动获取微软官方最新版简体中文 x64 ISO、验证官网 SHA256 和微软数字签名、配置 CPU/TPM 检查绕过、检查兼容性，随后保留文件、应用及现有账户升级。安装会自动重启，运行前请保存工作并备份重要文件。

**不强制注册或切换 Microsoft 账户，保留原有账户密码/PIN。** 不提供全新安装或格式化路径；遇到无法保留应用、驱动阻挡或镜像验证失败会停止。

验证结果：Release 构建 0 警告、0 错误；Windows PowerShell 5.1 的 17 项防护检查通过；PSScriptAnalyzer 0 警告/错误；简体中文单按钮界面已实际渲染检查；开发机预检正确拒绝非目标 CPU。

**已知限制：** 初次 Fido 请求成功取得微软官方简体中文 ISO 地址；随后实测微软返回 `Sentinel marked this request as rejected`，因此某些网络可能无法自动下载。完整 ISO 下载/签名验证、目标 Xeon 的实际安装、重启后账号行为尚未验证。本版是预发布测试版本，不能承诺无条件无干预成功；不受支持硬件的更新与兼容性不获微软保证。程序未代码签名，Windows 可能显示信誉或管理员提示。

本分支不是 builtbybel 官方发行。Flyoobe 保留 MIT 授权，内嵌未修改的 Fido v1.72 使用 GPL-3.0-or-later（包含其上游声明）；完整对应源码及许可证可从本 Release 下方的 Source code 下载，EXE 内也包含许可证资源。ZIP 提供 EXE、说明及许可证/第三方脚本。无 Windows ISO 再分发。

详细实现与可重现验证见 [使用说明](https://github.com/bestkakkoii/Flyoobe/blob/main/xeon_upgrade/README.md) 和 [验证记录](https://github.com/bestkakkoii/Flyoobe/blob/main/xeon_upgrade/verification.md)。
