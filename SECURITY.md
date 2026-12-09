# Security Policy

## Supported versions

Only the latest release of Kalmor gets security fixes. Kalmor checks GitHub for updates, so please update to the [latest release](https://github.com/YldzBerkay/kalmor/releases/latest) before reporting.

| Version | Supported |
| ------- | --------- |
| Latest 1.0.x release | ✅ |
| Older releases | ❌ |

## Reporting a vulnerability

Please **do not open a public issue** for security problems.

Report it privately through GitHub instead: open the [Security tab](https://github.com/YldzBerkay/kalmor/security) of this repository and click **Report a vulnerability**. Only the maintainer can see the report.

Please include:
- your Kalmor version and macOS version
- what an attacker could do, and the steps to reproduce it
- any logs or proof of concept that help

You should get a reply within 7 days. Once the issue is confirmed, a fixed release ships as soon as possible, and you'll be credited in the release notes unless you'd rather not be.

## What is in scope

Kalmor holds Accessibility and Input Monitoring permissions and keeps a local clipboard history, so these are the most important areas:
- anything that lets another app or a website use Kalmor's permissions
- clipboard history leaking off the Mac or into a place other apps can read
- the update check being tricked into installing or opening something it shouldn't
- problems with the signed and notarized release builds

Bugs that need an attacker who already has full control of your Mac or your user account are out of scope.
