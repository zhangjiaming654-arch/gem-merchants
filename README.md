# Gem Merchants

An offline strategy card game for Windows and Android, built with Godot and Rust. Collect gems, buy permanent discounts, and race to 15 prestige. In a duel, you can ask a coach to explain a move, play it for you, or show how your position changed over the last few turns.

**Game language** · Simplified Chinese, including the tutorial, card names and coaching explanations. This repository and its guides are in English.

[Windows x64 ZIP](https://github.com/zhangjiaming654-arch/gem-merchants/releases/download/v1.15.0/GemMerchants-Windows-x64.zip) · [Android ARM64 APK](https://github.com/zhangjiaming654-arch/gem-merchants/releases/download/v1.15.0/GemMerchants-Android-arm64.apk) · [Release notes and checksums](https://github.com/zhangjiaming654-arch/gem-merchants/releases/tag/v1.15.0)

![A duel showing the gem supply, market, player discounts and coaching panel](docs/images/duel.png)

## Start a game

- **Windows x64** — Extract the entire ZIP, then launch `GemMerchants.exe`. Leave the `backend` and `licenses` folders beside it. The runtime is included.
- **Android 7.0 or later, ARM64** — Install the signed APK and play in landscape. The two neural models run locally. The APK does not request internet access.

On the main menu, choose the number of seats, your turn order and the opponent difficulty. The large gold button starts a match. The adjacent button opens the skippable tutorial.

## Your turn

Take gems, buy a development card, or reserve one for later. A bought card permanently discounts future purchases of its color. Prices stay fixed on the cards. A bright border means you can afford the card now. Select it to see what you would pay after discounts, or drag it into the workshop.

When a player reaches 15 prestige, everyone finishes the current round. The highest score wins. Tied leaders compare purchased card counts, with fewer cards winning. If both counts are equal, they share the result.

## Practice with a coach

Duel opponents and coaches are selected independently. Try a Normal opponent with an Expert coach, then replay the same deal from the opposite seat. Three- and four-seat games use Easy, Normal and Hard.

| Duel level | How it plays |
| --- | --- |
| Easy | Favors inexpensive cards and varies its gem choices. |
| Normal | Collects gems toward a target and weighs discounts, prestige and nobles. |
| Hard | Uses a learned position evaluation to compare plausible moves. |
| Expert | Uses an eight-simulation search budget and checks tactical finishes. |
| Legend | Allocates extra search to close decisions and checks for forced finishes as second player. |

Press **H** on Windows or tap the left coaching panel to see a suggestion. The adjacent action button plays the recommendation. Choose Expert or Legend coaching for optional win estimates and a turn-by-turn review.

| Coaching | Match review |
| --- | --- |
| ![Choosing a coach and viewing the proposed reservation](docs/images/odds-coach.png) | ![A win estimate chart with a selected turn](docs/images/review-curve.png) |

The percentage estimates your chance of a win. Draws do not count as wins. Unknown cards, the opponent’s decisions and actual refills can change the estimate sharply. The review compares alternative moves on the same sampled refills. It cannot tell you with certainty which move would have won.

## Explore the source

- [Build and test](docs/BUILD.md) covers the Windows runtime, the Android native library and verification.
- [AI implementation](docs/AI.md) explains the model inputs, search and replay comparisons.
- [Third-party notices](docs/NOTICES.md) lists the bundled components and their licenses.
- [Release history](CHANGELOG.md) tracks player-facing changes.

The repository contains the game, artwork, audio, model weights, native workers and integration tests. Large toolchains, private signing material and training runs are excluded.
