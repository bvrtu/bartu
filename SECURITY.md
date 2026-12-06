# Security

Bartu reads Notification Center through Accessibility, keeps an optional
clipboard history and exposes a local socket for tools. Security issues
matter here.

## Reporting a vulnerability

Please **don't** open a public issue. Use GitHub's
[private vulnerability reporting](https://github.com/bvrtu/bartu/security/advisories/new)
with steps to reproduce and the affected version. You'll get a reply as
soon as possible, and credit in the release notes if you want it.

## Scope

- The activity socket (`docs/INTEGRATION_SECURITY.md`): token handling,
  code-signing binding, replay protection.
- Clipboard storage and encryption.
- Anything that sends notification, clipboard or screenshot content off
  the Mac (it should never happen).
