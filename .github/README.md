# TGHub for iOS

Unofficial Telegram client for iPhone, based on the official [Telegram-iOS](https://github.com/TelegramMessenger/Telegram-iOS) source, version 13.5.

TGHub is not affiliated with Telegram. It talks only to Telegram's servers: no telemetry, crash reports or remote
configuration.

## Source and licence

This repository is the source of every TGHub iOS build, as the licence of the official source (GPL) requires.
The branch `tghub` is the official commit `4334a025` with TGHub's own commits on top,
one per change, each titled `TGHub: …`. Everything TGHub changes: [`4334a025...tghub`](https://github.com/rozovm3/tghub-ios/compare/4334a025cfdfcbf10ed5d98d5f07914797e7c19f...tghub).

TGHub adds no `api_id`, `api_hash`, signing keys or other secrets to the repository. A build needs your own `api_id` and
`api_hash` from [my.telegram.org](https://my.telegram.org).

## Building

See [`tghub/README.md`](../tghub/README.md): the IPA is built by the `TGHub IPA` workflow (GitHub Actions) or on
Codemagic (`codemagic.yaml`) and installed with AltStore.

The official project's own README is [`README.md`](../README.md) in the repository root.
