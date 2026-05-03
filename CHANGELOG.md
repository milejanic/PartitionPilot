# Changelog

All notable changes to PartitionPilot are documented here.

The format is based on [Keep a Changelog](https://keepachangelog.com/en/1.1.0/),
and this project adheres to [Semantic Versioning](https://semver.org/spec/v2.0.0.html).

## [0.1.0] - 2026-05-02

### Added
- Initial release.
- Auto-detection of 5 partitioning scenarios:
  - **A** Clone Expand — free space at end, right after C:
  - **B** Recovery Blocks — Recovery partition behind C: blocks expansion
  - **C** Multi Partition — disk already has multiple partitions
  - **D** Empty Disk — uninitialized
  - **E** Other — manual mode
- Interactive wizard with 6-option main menu and 7-option advanced submenu.
- Auto-suggested split rules based on disk size:
  - ≤ 500 GB → all to system
  - 500–1000 GB → 50/50
  - \> 1000 GB → 500 GB system + remainder
- Recovery partition relocation procedure (`reagentc` + `diskpart` GPT attributes).
- `-DryRun` switch for safe preview.
- Self-elevation via UAC if not run as Administrator.
- Per-run log files in `C:\ProgramData\PartitionTool\logs\`.
- Parameters: `-DiskNumber`, `-SystemSizeGB`, `-DataLetter`, `-DataLabel`, `-Scenario`, `-AutoConfirm`, `-DryRun`.
- Bilingual documentation: English (`README.md`) + Serbian (`README.sr.md`).

### Known limitations
- Prompts and log entries are mostly Serbian; English UI is on the v0.2 list.
- Confirmation word is hardcoded to `da` / `OBRISI` — will be configurable in v0.2.
- BitLocker-encrypted volumes are not auto-detected; resize will fail with a generic error if the volume is locked.
- No detection of Storage Spaces pool members.
