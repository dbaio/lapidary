# Lapidary

Write in any language, and let Lapidary polish it.

Lapidary is a macOS menu bar app that fixes your grammar and improves your writing with an LLM.
Select a text, press a shortcut, and get it back in several styles at once: corrected, simple,
casual, professional, or a style of your own. Pick the one you like and it replaces your text.

A lapidary cuts and polishes gemstones. This one does it to your words.

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/images/results-dark.png">
  <img alt="The Lapidary panel: a sentence and five rewrites of it, the first one with its changes marked" src="docs/images/results-light.png" width="720">
</picture>

## Styles

Each style is a preset. Five come with the app:

| Preset | What you get |
|---|---|
| Fix grammar | Only the errors fixed, with each change marked |
| Simplify | Simpler words and shorter sentences |
| Simplify for IRC | Casual and lowercase, for chat |
| Improve writing | Better clarity and flow |
| Make professional | A formal tone, for work |

You can edit them, add your own, and import or export them in Settings.

## Languages

Write in any language your model knows. The result stays in the language you wrote in, even when
you mix two. To get it in another language, pick one in the panel. Settings has the list of
languages to show there.

## Requirements

- macOS 26 or later, on Apple silicon
- Xcode 27, for its Swift 6.4 toolchain
- An API key for at least one provider, or a local server such as Ollama

## Install

There is no download: you build it yourself. The app is not notarized by Apple, so macOS would
block a downloaded copy. One you build on your own Mac opens normally.

```sh
git clone https://github.com/dbaio/lapidary.git
cd lapidary
make setup-signing   # once: creates a local signing identity in your login keychain
make install         # builds, signs and installs ~/Applications/Lapidary.app
```

macOS ties the Accessibility permission to the app's signing identity. The local identity
keeps it stable, so the permission survives a rebuild. To skip that step, install with an
ad-hoc signature and grant the permission again after each build:

```sh
make install IDENTITY=-
```

To update, run `git pull` and `make install` again. macOS may ask once to let the new build read
your keys from the Keychain.

## Use

1. Open Settings from the menu bar icon and add a provider key. Keys are stored in the
   Keychain.
2. Select text in any app and press Control-Option-L. The shortcut can be changed in Settings.
3. Pick a result with the arrow keys and press Return to replace the selection, or Command-C
   to copy it. Esc closes the panel.

Reading the selection needs the Accessibility permission. Without it, paste the text into the
panel, or use "Open in Lapidary" from the Services menu.

## Providers

Anthropic, OpenAI, Google Gemini, xAI, Groq, Mistral, DeepSeek, OpenRouter, Ollama, and any
server that speaks the chat completions format.

Text goes from your Mac to the provider you chose, with your key. There is no Lapidary server,
no analytics and no history.

## Command line

The same engine runs from a terminal, with keys read from the environment:

```sh
echo "some text to fix" | swift run --package-path Packages/Core lapidary --preset "Fix grammar"
swift run --package-path Packages/Core lapidary --help
```

## Development

```sh
make test   # the Core package's tests: no network, no keys
```

The images above come from the app itself. To draw every state of the panel again:

```sh
swift run Lapidary --render-states <folder>
```

`docs/design/core.md` describes the Core package. `TODO.md` lists known problems.

## Uninstall

Turn off "Launch at login" in Settings if you use it, quit the app, and then:

```sh
rm -rf ~/Applications/Lapidary.app
rm -rf ~/Library/Application\ Support/Lapidary                              # presets
defaults delete io.github.dbaio.lapidary                                    # settings
security delete-generic-password -s io.github.dbaio.lapidary -a providers   # API keys
tccutil reset Accessibility io.github.dbaio.lapidary                        # permission
./scripts/setup-signing.sh --remove                                         # signing identity
```

## License

BSD 2-Clause. See `LICENSE`. The shortcut recorder is
[KeyboardShortcuts](https://github.com/sindresorhus/KeyboardShortcuts), under the MIT license.
