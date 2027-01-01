# Mars — Windows External Blockers

1. **No local Windows desktop hardware in this session**:
   - Host is macOS Apple Silicon (`Darwin 27.3.0 arm64`).
   - Mitigation: Cross-compile Rust backend locally (`cargo check --target x86_64-pc-windows-msvc`), run full Rust + C# + WinUI builds and automated tests on GitHub Actions `windows-latest` runners, and provide reproducible Windows physical verification scripts (`scripts/windows-verify.ps1`).
   - Physical UI screenshots, Narrator/DPI scaling checks, ConPTY interactive feel, GPU CUDA/Vulkan benchmarks, and physical sleep/wake stability require a real Windows 11 machine.

2. **Windows Authenticode Code-Signing Certificate (EV / Azure Trusted Signing)**:
   - Not present in this environment or repository secrets.
   - Mitigation: CI fails closed on stable Windows production releases when `WINDOWS_SIGN_CERT_PFX` / `AZURE_SIGNING_*` credentials are absent; development/CI builds are clearly marked unsigned preview builds.

3. **WinGet Community Repository PR Approval**:
   - Manifests are generated and validated (`packaging/winget/`), but publication requires PR acceptance in `microsoft/winget-pkgs` after a signed stable release is published.

4. **Paid Cloud Provider API Keys & Live OAuth Consent**:
   - Protocol and mock-server tests run deterministically in CI; live authenticated provider checks remain credential-blocked unless configured by the owner.
