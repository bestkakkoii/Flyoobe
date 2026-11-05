# Flyoobe Xeon edition: authority entry

The owner requested a fork of builtbybel/Flyoobe that performs an in-place upgrade to the current official Simplified Chinese Windows 11 ISO on an Intel Xeon E5-2680 v4 / 32 GB / x64 computer, with CPU/TPM workarounds and no mandatory Microsoft-account enrollment. Keep existing account sign-in. Publishing this edition to this fork's GitHub Releases is authorized. Installing Windows on the development computer is not part of that authorization.

Read [xeon_upgrade/README.md](xeon_upgrade/README.md) for architecture, safety boundaries, validation and limitations. Original source and MIT notices remain intact. The custom entry point is `xeon_upgrade/xeon_upgrade.csproj`; it does not build the full upstream toolbox or its NuGet dependencies.

Build with the pinned installed .NET SDK. Use Windows PowerShell 5.1 to verify the worker, because that is the deployed runtime. Preserve the UTF-8 BOM in worker/test scripts for PowerShell 5.1 Chinese decoding. Do not claim successful Windows installation without a completed target-device run.

Owner clarification: do not use VMs; the development machine cannot afford them. The owner requests a small upstream specialization without additional installation testing. Limit remaining verification to the necessary build and release checks; do not make a real OS upgrade or a VM run a release prerequisite. Existing light-check results may be reported accurately.
