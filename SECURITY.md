# Security policy

## Reporting a vulnerability

Please do not open a public issue. Report it privately through GitHub: **Security → Report a vulnerability** on this
repository (private vulnerability reporting). Include the app version and build (Settings shows both), the iOS version,
and steps to reproduce.

You will get a reply within a week. Fixes ship through TestFlight from `main`; the advisory is published once a fixed
build is available.

## Scope

- The iOS app, its widgets and share extension in this repository.
- How the app stores credentials (Keychain) and talks to a Hermes server.

The Hermes server (hermes-agent) is a separate project: report its issues there.

## Supported versions

Only the latest TestFlight build is supported.
