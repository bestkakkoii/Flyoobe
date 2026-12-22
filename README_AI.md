# Entry for agents

This fork publishes **OneStep Upgrade** (`xeon_upgrade/`), a one-file upgrader from Windows 10 to Windows 11 for people without computer knowledge. Read [xeon_upgrade/README.md](xeon_upgrade/README.md) for the design and [xeon_upgrade/verification.md](xeon_upgrade/verification.md) for what was and was not run. The other directories are the preserved upstream project; do not change them.

## Rules

- Windows 10 2004 or newer to Windows 11 only. No older start.
- Never start Setup or an upgrade on a development computer. Settings are applied and put back only in the test hive of `verify_assistant.ps1`.
- The path from discovery to Setup and its arguments come from `7f25e38`, proven by a real upgrade. `verify_worker.ps1` pins the arguments; a change needs a new real upgrade.
- Windows comes only from Microsoft and passes hash, signature and image checks. Read the release from the page; never fix a release or build in code. Stop when the service refuses; do not work around it.
- No activation, no licence bypass, no key of ours, no bundled Windows file.
- A change to Windows needs a source, a put-back and a sentence on what the user loses. Defender, firewall, UAC, Windows Update and restore points stay on. Memory integrity stays off the default list.
- Every stop has a code in `error_codes.csv` and its two sentences in `ui_text.csv` in all three languages. Keep original errors, causes and exit codes in the record; a failed log write never hides the first cause.
- Show only measured progress. No invented percentage.
- Everything the user must know stands on one page with one confirmation.
- Settings of a user go to the SID that started the program, also from SYSTEM hooks. Use backslashes behind `Registry::`; the provider finds nothing with `/` there.
- Stay on net48 and Windows PowerShell 5.1. Scripts keep their UTF-8 BOM.
- The repository is public: no name, address, path or computer detail of a person.
- Keep the MIT and GPL notices.
