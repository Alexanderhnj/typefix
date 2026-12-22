<p align="center">
  <img src="docs/images/hero.png" alt="Typefix: typos fix themselves. A spell fixer for macOS that works in every app and runs entirely on your Mac." width="100%">
</p>

<p align="center">
  <a href="https://github.com/Alexanderhnj/typefix/releases/latest"><img src="https://img.shields.io/badge/download-macOS%2014%2B-d63c1e?logo=apple&logoColor=white" alt="Download for macOS 14 or later"></a>
  <a href="https://github.com/Alexanderhnj/typefix/actions/workflows/test.yml"><img src="https://github.com/Alexanderhnj/typefix/actions/workflows/test.yml/badge.svg" alt="Tests"></a>
  <a href="LICENSE"><img src="https://img.shields.io/badge/license-MIT-34c759" alt="MIT license"></a>
  <img src="https://img.shields.io/badge/Apple%20silicon-only-1d1d1f" alt="Apple silicon">
  <img src="https://img.shields.io/badge/Swift-6.2-1d1d1f?logo=swift&logoColor=white" alt="Swift 6.2">
</p>

<p align="center">
  <b><a href="https://github.com/Alexanderhnj/typefix/releases/latest">Download</a></b> ·
  <a href="#how-it-works">How it works</a> ·
  <a href="#build-from-source">Build from source</a> ·
  <a href="CONTRIBUTING.md">Contribute</a>
</p>

## What is Typefix?

Typefix is a free spell fixer for the Mac. It lives in the menu bar and checks each word the moment you finish it,
in whatever app you are typing in: Mail, Messages, Notes, Slack, your browser and more.
Clear typos are fixed for you. Anything it is less sure about is underlined, so you stay in charge.

<p align="center"><img src="docs/images/demo.gif" alt="Typing in a note: &quot;hafe&quot; is fixed to &quot;have&quot; the moment the word is finished, then Control-Option-W on &quot;nolege&quot; opens the word card with &quot;knowledge&quot;, which replaces it." width="100%"></p>

<p align="center"><img src="docs/images/marks.png" alt="The four marks: a blue line under a word Typefix fixed, a red wavy line under a probable typo, amber dots under a real word in the wrong place, and a yellow wavy line under a grammar slip." width="100%"></p>

## Why you might like it

- **Works in every app.** It reads the text field you are in through macOS Accessibility, so it is not tied to one editor.
- **Private by design.** Everything runs on your Mac. No account, no server, no analytics. Nothing you type leaves your computer.
- **Smart, not just a dictionary.** A small AI model on your Mac reads the sentence, so "I hafe a car" becomes "I have", not "I hate".
- **Finds the wrong word, not just the misspelled one.** "I can't bare it", "she has went home" and "depends of" are
  all spelled right. Typefix reads the sentence and marks most of them, often before you have finished it.
- **English and Danish,** and sentences that mix the two. A Danish word in an English sentence is not called a typo.
- **Leaves code alone.** Links, email addresses, `@handles`, `#tags`, file names, camelCase and code in backticks are skipped.
- **Learns from you.** A fix you pick comes first next time. Change a fix back and Typefix learns your word on the spot. Words you keep using are learned too.
- **Other words, one press away.** Press and hold a word for half a second to see words that mean the same and fit
  the sentence. Or press <kbd>⌃⌥W</kbd>, which also finds spellings by how they sound ("nolege" finds "knowledge")
  and completes a half-typed word. Or double-click a word and pick **Other words**. Nothing changes until you pick.
- **Easy to undo.** Point at a fixed word to undo it, or press <kbd>⌃⌥Z</kbd>.
- **Keyboard shortcuts.** <kbd>⌃⌥F</kbd> fixes the underlined word nearest the cursor, <kbd>⌃⌥S</kbd> fixes the whole sentence you just typed.
- **Free and open source,** under the MIT license.

## Install

1. Download `Typefix.dmg` from the [latest release](https://github.com/Alexanderhnj/typefix/releases/latest),
   open it and drag **Typefix** to Applications. It is signed and notarized by Apple, so it opens like any app.
2. Typefix asks for **Accessibility** access, which is how it reads and fixes the text in other apps.
   It opens the right pane in System Settings for you.
3. For the best fixes, download the AI model in Settings (about 335 MB, from Hugging Face:
   [`mlx-community/Qwen3-0.6B-Base-4bit`](https://huggingface.co/mlx-community/Qwen3-0.6B-Base-4bit), pinned to
   one revision and checked file by file). Without it, Typefix works with its dictionaries alone.

Requires macOS 14 Sonoma or later on a Mac with Apple silicon (M1 or newer). Typefix keeps itself up to date: it
asks before installing a new version, and you can switch the check off in Settings > About.

## How it works

<p align="center"><img src="docs/images/how-it-works.png" alt="How it works in five steps: read the field, check each word, find possible fixes, pick the best fit with the on-device model, then fix it or ask you." width="100%"></p>

In short: when you type a space or a full stop, Typefix reads the word you just finished, looks it up in the
dictionaries, and if it is not a word, collects the words you most likely meant. A small language model running on
your Mac (Qwen3 0.6B, 4-bit, about 335 MB) reads the sentence around it and picks the one that fits best. If the
winner is clearly ahead, the word is fixed. If not, it is underlined and you choose.

<details>
<summary><b>The full pipeline, step by step</b></summary>
<br>

```
 keystroke ─► TextMonitor ─► Checker ─────────────────────────────────────────► Coordinator ─► the field
 (any app)    reads the      1. tokenize, skip code, links, handles               draws the underlines,
              field over     2. dictionary check (Hunspell en_US, en_GB, da_DK)    makes the sure fixes
              Accessibility  3. candidates: SymSpell + sound-alikes + keyboard      after a short quiet
                             4. rank without the model ─► partial result (~3 ms)    moment, keeps the undo
                             5. rank with the model    ─► final result (~40 ms)     history
```

**Reading the text.** `TextMonitor` follows the focused field through the macOS Accessibility API (`AXUIElement`).
A space, a stop or Return triggers a read 30 ms later, so a word is checked as soon as it is finished, not when you
stop typing. Apps that do not expose their text (some Electron and web views) are read as far as they allow.

**Finding typos.** The engine (`app/Packages/TypefixEngine`) splits the text into words and leaves alone anything
that is not prose: URLs, email addresses, `@handles`, `#tags`, file names, numbers, camelCase, snake_case, code in
backticks, and lines that read as code. Every other word goes through Hunspell with the US, UK and Danish
dictionaries, plus a list of tech words and the user's own dictionary. Each sentence's language is judged from its
other words, so a Danish word in an English sentence is not called a typo, and the other way round.

**Finding fixes.** For an unknown word the engine collects candidates from
[SymSpell](https://github.com/wolfgarbe/SymSpell) (up to two edits), from words that sound alike (Metaphone),
from missing apostrophes ("dont"), missing spaces ("wantto"), a table of common misspellings, and words the
document itself uses more than once. Every candidate gets a **keyboard-aware edit cost**: hitting a neighbouring key,
swapping two letters or dropping a doubled letter is cheap, and an unrelated letter is expensive.

**Ranking.** Candidates are scored by edit cost, word frequency and sound. When the dictionary's best fix is far
ahead (about a third of typos), that is the answer. Otherwise the top 4 candidates go to the model: Qwen3 0.6B reads
up to 400 characters to the left and 3 words to the right, and scores how well each candidate fits, all in one batch
that shares the sentence's KV cache. If the model's top two are close, it reads 8 candidates instead.

**Fixing on its own, or asking.** A fix is made automatically only with a clear lead over the next best word and
over leaving the word as typed. Short words need a bigger lead, names and words the document uses twice are never
changed, and nothing inside a Danish sentence is changed without the model. Everything else is underlined.

**The wrong word, spelled right.** For each correctly spelled English word the engine lists what may have been meant:
known mix-ups ("bare" and "bear", in `mixups_en.txt`), other forms of the word ("went" and "gone"), words that sound
the same, words one slip away, and small words with a similar job ("of" and "on"). The model reads the sentence once
and drops every alternative that cannot stand there, for all words together. Only the two or three that are left are
read in full. A word is marked when another one fits clearly better. The last two words of an unfinished sentence need
a bigger lead, and are never changed on their own. Only sure mix-ups, slips and word forms are fixed for you. Small words
like "on" and "in" are only ever suggested.

**Learning.** A fix you pick is shown first next time, and after two picks it is made on its own. A fix you take
back is never made automatically again. If no dictionary knows the word you put back, it joins your own dictionary
at once. If it is a real word ("there"), only that one fix is left out from then on. A word you leave as typed in three
different messages is added too, unless it looks like a typo. Only the words are kept, never the text around them.

**Grammar.** Fixed rules, not the model, handle repeated words ("the the"), "a" or "an", missing apostrophes,
pronoun and verb agreement ("I has"), pairs that only go together when one word was mixed up ("your welcome",
"should of", "better then me"), missing capitals, spaces before stops and missing spaces after them.

**Word help.** <kbd>⌃⌥W</kbd>, or press and hold, opens a card under the word, and never fixes on its own. Spellings come
from sound codes (Metaphone, plus common respellings such as "ph" for "f" and "c" for "ch") and from dictionary
words the typed letters start; synonyms come from [WordNet](https://wordnet.princeton.edu) 3.1, shipped with the app
and ordered by how often each word is used in that meaning. With the model installed, the words that fit the
sentence best go first.

</details>

## Privacy

- Typefix reads only the text field you are typing in, and only to check it.
- Checking happens on your Mac. Nothing is sent anywhere, and there are no analytics or crash reporters.
- The only downloads are the optional AI model, from Hugging Face, checked against a fixed fingerprint, and
  updates, from this repository's releases, checked against Typefix's own signature. The update check sends
  only the app's version, and you can turn it off.
- What it learns (your picks and your own words) stays on your Mac, as words only, never the sentences around them.
- You can turn Typefix off in any app, or pause it from the menu bar.

## How good is it?

Measured with `typefix-bench` on test sets that were never used for tuning:

| | Dictionaries only | With the AI model |
|---|---|---|
| Right fix suggested first (English, 1,541 typos) | 83% | **97%** |
| Typos fixed automatically, and how often that fix is right | 30% at 99.8% | **91% at 99.1%** |
| Right fix suggested first (Danish, 1,497 typos) | | 65% |
| Wrong word found when every word is spelled right (English, 144 sentences) | | **84%** |
| Words wrongly changed in 1,500 correct English sentences | 0 | **0** |
| Right words underlined by mistake in those sentences (12,490 words) | | 35 |
| Time to check the text after a word (p50 / p95, M-series Mac) | 2 / 3 ms | 49 / 118 ms |

## Build from source

You need Xcode 26 and an Apple silicon Mac.

```bash
git clone https://github.com/Alexanderhnj/typefix.git
cd typefix/app
xcodebuild -project Typefix.xcodeproj -scheme Typefix -configuration Release \
  -derivedDataPath ~/Developer/typefix-build/app -skipPackagePluginValidation \
  CODE_SIGN_IDENTITY=- CODE_SIGN_STYLE=Manual DEVELOPMENT_TEAM= ENABLE_HARDENED_RUNTIME=NO build
open ~/Developer/typefix-build/app/Build/Products/Release/Typefix.app
```

The overrides on the last line sign the app locally (ad hoc) instead of with the maintainer's team, and leave
out the hardened runtime, which would refuse to load the ad-hoc-signed Sparkle framework. Builds from source
never update themselves. An ad-hoc
build needs its own Accessibility grant, and a new one after every rebuild, so remove the old Typefix entry in
System Settings if it stops working. Keep build folders out of `~/Desktop` and `~/Documents`: iCloud and
file-provider syncing slow builds down and can break them, and out of `~/Library/Caches`, which macOS empties when
disk space runs low.

The Xcode project is generated from `app/project.yml` with [XcodeGen](https://github.com/yonaskolb/XcodeGen)
(`cd app && xcodegen`). Edit `project.yml`, not the project file.

Releases are signed, notarized and published by `scripts/release.sh`, which CI runs for every `v*` tag. See
[docs/releasing.md](docs/releasing.md).

### Tests

```bash
swift test --package-path app/Packages/TypefixEngine
```

The tests run the same `Checker` pipeline as the app, including accuracy floors on the test sets in
`phase0/testsets`. CI runs them on every pull request. Set `TYPEFIX_MODEL_TESTS=1` to include the test that needs
the installed model. The app target and anything that needs Accessibility are not covered, so test those by hand.

<details>
<summary><b>Benchmarks</b></summary>
<br>

`typefix-bench` measures the app's pipeline. Build it in Release, because debug timings mean nothing.

```bash
cd app/Packages/TypefixEngine && xcodebuild -scheme typefix-bench -configuration Release \
  -destination 'platform=macOS,arch=arm64' -derivedDataPath ~/Developer/typefix-build/bench \
  -skipPackagePluginValidation build
~/Developer/typefix-build/bench/Build/Products/Release/typefix-bench appeval --lm --sample 400
```

| Command | What it reports |
|---|---|
| `appeval [--lm] [--sample N]` | Accuracy on every test set, and automatic changes to correct text |
| `near [--lm] [--split dev\|test\|all] [--lang en\|da]` | Near-miss typos (`near_en`, `near_user_en`, or the Danish `near_da`, `near_user_da`) by kind of slip and word length |
| `wrongword --lm [--split dev\|test]` | Real words that are wrong in their sentence, by kind of mistake, and false alarms on correct text |
| `tune [--lm] [--shortlists 4,6] [--widen 0,1.0] [--far 4,8]` | Auto-fix thresholds, how many words the model reads, and the short-word lead, on the dev sets only |
| `sure [--split dev\|test]` | Which fixes are safe to make without the model |
| `candidates [--split dev\|test]` | How often the right word is among the candidates, and among those the model reads |
| `grammar [--sets a,b]` | Grammar alarms on correct text (each one is a false alarm) |
| `missingspace` | Missing spaces between words |
| `scenarios [--lm] [file]` | What happens to the sentences in `phase0/testsets/scenarios.txt` |
| `help [--lm] [--synonyms]` | Word help: hard spellings found by sound (`hard_en`), and other words for a word |
| `speed [--lm]` | Time per check while typing |
| `paste [--lm]` | A long text pasted in at once, then typed on: how long the first check and the next ones take |
| `load` | Start-up time and memory, without the model |
| `memory` | Memory with the model, including under memory pressure |

`--testsets` and `--model` point it at other folders. Tune only on `dev` rows: `near_user_en`, `en_user`,
`correct_en` and every `*_holdout` set are held out to keep the numbers honest.

</details>

### Repository layout

| Folder | What |
|---|---|
| `app/Typefix/` | The macOS app (SwiftUI + AppKit): text monitoring, overlay, menu bar, settings |
| `app/Packages/TypefixEngine/` | The engine as a Swift package: dictionaries, candidates, ranking, model, grammar, learning |
| `app/Packages/TypefixEngine/Sources/typefix-bench/` | The benchmark tool |
| `phase0/` | The Python harness that chose the approach and the model, and builds the test sets. See `phase0/README.md` |
| `phase0/testsets/` | Test sets (JSONL), with dev and test splits |

## Contributing

Bug reports, typos Typefix gets wrong, new languages and apps it does not work in are all welcome.
See [CONTRIBUTING.md](CONTRIBUTING.md) for how to report a missed typo, run the tests and benchmarks, and open a
pull request.

## Credits and licenses

Typefix is [MIT licensed](LICENSE). It builds on:

- [Hunspell](https://hunspell.github.io) 1.7.2 (MPL 1.1), compiled in unmodified.
- English dictionaries from [SCOWL](http://wordlist.aspell.net) (en_US) and the
  [LibreOffice British English dictionary](https://github.com/marcoagpinto/aoo-mozilla-en-dict) (en_GB),
  and the Danish dictionary from [Stavekontrolden](https://www.stavekontrolden.dk) (GPL 2.0 / LGPL 2.1 / MPL 1.1).
  Each keeps its license, next to it in `Resources/Dictionaries`.
- [WordNet](https://wordnet.princeton.edu) 3.1 (WordNet License) for the synonyms in word help.
- [Sparkle](https://sparkle-project.org) (MIT) for updates.
- English word frequencies from [SymSpell](https://github.com/wolfgarbe/SymSpell)'s frequency dictionary (MIT).
- [MLX Swift](https://github.com/ml-explore/mlx-swift) and [swift-transformers](https://github.com/huggingface/swift-transformers) (MIT, Apache 2.0).
- The [Qwen3](https://huggingface.co/Qwen/Qwen3-0.6B-Base) 0.6B base model (Apache 2.0), in MLX's 4-bit version.
  It is downloaded at runtime and is not part of this repository.
