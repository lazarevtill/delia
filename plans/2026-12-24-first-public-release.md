# First public release

**Status:** open. Delia has source builds and package tooling; no public GitHub
release or tag is published at the time of this plan. Do not add download buttons
for unverified artifacts, and do not present planned or source-only capabilities
as shipped.

The user journey to prove is simple: find Delia, understand privacy, download a
supported package, install normally, record a short consented or synthetic call,
find the resulting note, and export it. The [README](../README.md) separates
current source availability from future published installers.

## Before publishing

- [ ] Choose the exact first release version and only the platforms/architectures
  with the necessary native checks. Document unsupported devices honestly.
- [ ] Build packages from the reviewed commit using [Build](../docs/operations/build.md).
  Verify contents, license notices and expected version, and run applicable
  [hardware tests](../docs/development/hardware-tests.md) and owner checks.
- [ ] Verify a normal install and first launch on a clean supported system,
  including OS permissions, model download, manual recording, audio/transcript
  correspondence, note recovery, summary engine choice and Markdown export;
  document failures and how to retry. Check uninstall behavior and retained user data.
- [ ] Decide and verify appropriate package signing and macOS distribution
  acceptance before advertising an ordinary-user installer. Don't instruct users
  to disable security controls to install Delia.
- [ ] Verify relevant Linux formats on the distribution/architecture and real
  audio/device boundary advertised, not just a successful build. See the
  [Linux qualification matrix](../docs/platforms/linux.md#packages-and-compatibility).
- [ ] Exercise actual local-only behavior and selected external-engine,
  automatic-summary, webhook and calendar options using synthetic data. Verify
  disclosures, no unexpected calls, and no real user data in test artifacts.
- [ ] Capture real screenshots from the verified release build using fictional
  meetings only: first Record screen, a ready note with transcript/summary, and
  Settings privacy/destination controls. Never use mockups as evidence of shipping.
- [ ] Prepare plain-language release notes, minimum OS requirements and exact
  installer names, known limitations, troubleshooting and checksums.
- [ ] Obtain owner approval for the exact published packages and tag. Publish only
  approved verified builds and validate all release links. Then update the README
  availability section to direct, platform-specific downloads.

## What counts as ready

A new non-developer can follow the download and setup path without a compiler,
private build knowledge or weakening OS security. A clear "not released yet" is
preferable to a download that does not exist. A working source build and CI are
necessary evidence, not sufficient proof that an installer is suitable for the
general public.
