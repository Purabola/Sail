# Sail

Sail is a small web browser for the Mac, with Spaces and tabs in a sidebar like Arc. It is written in Swift and uses WebKit, the engine in Safari.

## Install

You need macOS 15.4 or later. Sail runs on Macs with Apple silicon and on Intel Macs.

1. Download the `.dmg` file from the [latest release](https://github.com/Purabola/Sail/releases/latest).
2. Open it and drag Sail onto Applications.
3. Open Sail. macOS blocks it, because Sail is not registered with Apple. Click **Done**, not Move to Trash.
4. Open System Settings › Privacy & Security, scroll down and click **Open Anyway** next to Sail. Confirm with your password or Touch ID.

Sail then opens with a short setup. You can import from Arc, make Sail your default browser and allow notifications. You can skip every step.

## Updates

From version 0.2.1, Sail looks for new versions each day and offers to install them. To look now, choose Sail › Check for Updates… Your tabs, Spaces and passwords stay. macOS may ask once more to let Sail use your keychain. Click **Always Allow**.

Version 0.2.0 and older can't update themselves. Download the newest `.dmg` once and replace Sail in Applications.

## What does not work

Passkeys, Apple Pay and iCloud Keychain need a paid Apple developer account, so Sail does not have them. Use Safari for those sites.

## Build it yourself

You need the Xcode Command Line Tools.

```bash
scripts/bundle.sh            # makes build/Sail.app
scripts/bundle.sh --install  # also copies it to /Applications
```

[PLAN.md](PLAN.md) describes how each part works.
