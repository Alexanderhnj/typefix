# Contributing to Typefix

Thanks for helping. Typefix is a small project, so the simplest contributions help the most.

## Report a typo Typefix gets wrong

This is the most useful thing you can do. [Open an issue](https://github.com/Alexanderhnj/typefix/issues/new/choose)
with the "Wrong fix or missed typo" form and give:

- the sentence, as close to what you typed as you are happy to share (change names and anything private),
- the word, what Typefix did (nothing, red underline, wrong suggestion, wrong automatic fix), and what you meant,
- the app you were typing in.

Good reports become rows in the test sets in `phase0/testsets`, so the same mistake is caught from then on.

## Report an app Typefix does not work in

Name the app and its version, and say what happens: no underlines, underlines in the wrong place, fixes that do not
go in. Apps that do not expose their text over Accessibility (some Electron and web views, terminals) can only be
supported as far as they allow.

## Work on the code

1. Fork the repository and make a branch.
2. Build the app and run the tests as described in the [README](README.md#build-from-source).
3. Keep the change small and focused. One fix or feature per pull request.
4. Open a pull request against `main` and fill in the template.

### What a pull request needs

- **Tests pass:** `swift test --package-path app/Packages/TypefixEngine`. CI runs them on every pull request.
- **A test for the change** when it touches the engine: a sentence in `RulesTests`, `CheckerTests` or `EngineTests`
  that fails before your change and passes after it.
- **Numbers for anything that changes ranking or automatic fixes.** Run `typefix-bench appeval --lm` and
  `typefix-bench near --lm --split test` before and after, and paste both in the pull request. A change that makes
  more automatic fixes must not lower their precision or change correct text.
- **Tune on dev, report on test.** Thresholds are chosen with `typefix-bench tune` (dev rows only). Never tune on
  `near_user_en`, `en_user`, `correct_en` or a `*_holdout` set, or the numbers stop meaning anything.
- **The app is tested by hand.** Nothing that needs Accessibility runs in CI, so say which apps you tried.
  For a bug that only shows in everyday use (the caret ending up in the wrong place, a fix that is not made), turn
  the trace on with `defaults write dk.typefix.app debugLog -bool YES`, restart Typefix and read
  `~/Library/Logs/Typefix/debug.log`. It holds the words you typed, so it stays on your Mac, starts over at every
  launch, and should be switched off again (`defaults delete dk.typefix.app debugLog`).

### Code style

- Swift, following the code around it. Comments say why, in plain words, with an example of the text they are
  about ("the the", "dont").
- No new dependencies without talking about it in an issue first. The app must keep working offline and must
  never send what the user types anywhere.
- The Xcode project is generated from `app/project.yml`; change that, then run `xcodegen` in `app/`.

## Adding a language

The engine is English first, with Danish recognised and partly corrected. A new language needs a Hunspell
dictionary with a license that allows shipping it, a word-frequency list, language detection in `Language.swift`,
and test sets (typos and correct text, with dev and test splits). Open an issue first so the work can be split up.

## Privacy

Test sets are public. Never commit text you did not write or that names real people without their consent.

## License

By contributing you agree that your contribution is released under the [MIT License](LICENSE).
