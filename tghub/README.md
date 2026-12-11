# TGHub for iOS

Unofficial Telegram client based on the official [Telegram-iOS](https://github.com/TelegramMessenger/Telegram-iOS) source.

- Branch `tghub` = the official release commit pinned in [`pins.json`](pins.json) plus TGHub's own commits on top.
  Everything TGHub changes: `git log <telegram_commit>..tghub`.
- Project notes, feature specs and install guide: [rozovm3/tghub](https://github.com/rozovm3/tghub).
- Builds: workflow `TGHub IPA` (`.github/workflows/tghub-ipa.yml`), driven by [`build.py`](build.py).
  It builds the official commit ("clean") and this branch ("tghub") side by side.
  The IPA is encrypted because it contains the build's api_id/api_hash.
