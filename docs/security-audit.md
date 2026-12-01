# Windows security audit — P0 (open)
Baseline: main tree ec531599dfdd02e14ce68efd8c0d2dcb439894a5; 2026-12-01.
Scope: software-only DualSense Bluetooth bridge, Windows 11 x64. No controller firmware changes, external dongle or security-feature disablement.

## Verified observations
- SEC-001 High: packaging/windows/install_dependencies.ps1:103,126,145–185,292–323,340–365 resolves latest releases dynamically; SHA-256 is optional when the API omits the digest; Authenticode checks validity but does not constrain publisher identity. Install rechecks signature but not the pinned digest. Existing installations are accepted without version validation. Require reviewed versions, mandatory pinned hashes and expected publisher, including revalidation immediately before elevation/execution.
- SEC-002 Critical release gate: usbip-win2 installer certificate-store effects and driver trust have not been verified. Inspect exact dependency artifacts and installer source before approval. Do not add public test-signing roots, enable test signing or disable Memory Integrity.
- SEC-003 High: .github/workflows/build-all.yaml:27–38 uses workflow-wide contents: write and mutable action tags. Pin reviewed action SHAs, restrict write permissions to release job, separate build and publish, protect release credentials.
- SEC-004 High: install_service.ps1 creates automatic service without explicit account (SCM defaults to LocalSystem for new service). Verify MSI service settings, required privileges and protected executable/config/log directories; reduce privileges where compatible.
- SEC-005 High: src/platform/win32/vds_usbip.cc:942 and vdsd.cc:2287 create named pipes with null security attributes and no explicit PIPE_REJECT_REMOTE_CLIENTS. Audit effective DACL and command authorization, reject remote clients and restrict internal pipe access. Preserve legitimate local user CLI access only as needed. Exploitability not established.
- Positive: src/platform/win32/vds_usbip.cc:889–893 binds USB/IP listener to 127.0.0.1; local client authorization still requires review.
- CMakeLists.txt:204–205 uses process-scoped PowerShell ExecutionPolicy Bypass. Review call sites and script integrity; not itself evidence of malware.

## Remaining release gates
Full Windows C++ and installer source review; dependency and license inventory; vulnerability and static analysis; exact driver signature/hash verification; clean Windows VM build/install/uninstall and process/network monitoring; Defender scan of locally built artifacts; hardware audio/input tests and anti-cheat compatibility. No binaries have been executed or scanned. No malware-free claim is warranted. No functional source changes yet. Do not publish or install until P0 is resolved.
