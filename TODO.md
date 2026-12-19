# TODO

- **The first draw of long diffs is slow.** Five diffs of 2,000 fully rewritten words take
  about 1.8 s to lay out. Text selection is about half of that in an isolated layout test
  (2.0 s with it, 1.1 s without), and the results list is not lazy on purpose. Only shows with
  large texts.
- **No tests for the app layer.** All tests are in Core. These fixes were checked outside the
  running app or not at all, and still need a look on screen: the panel staying on top after
  losing the keyboard, "Retry longer" raising the cap, turning a preset off cancelling its
  request, saving a key while the Keychain cannot be read, and the clipboard snapshot running
  off the main thread.
