# TGHub for iOS

Unofficial Telegram client based on the official [Telegram-iOS](https://github.com/TelegramMessenger/Telegram-iOS) source.

- Branch `tghub` = the official release commit pinned in [`pins.json`](pins.json) plus TGHub's own commits on top.
  Everything TGHub changes: `git log <telegram_commit>..tghub`.
- Builds: workflow `TGHub IPA` (`.github/workflows/tghub-ipa.yml`), driven by [`build.py`](build.py).
  A push builds this branch ("tghub"); the official commit alone ("clean") is built when started by hand.
  The IPA is encrypted because it contains the build's api_id/api_hash.
- Self-test: workflow `TGHub self-test` (`.github/workflows/tghub-selftest.yml`), started by hand: TGHub's own checks in
  an iOS simulator, without an app, an account or secrets.
