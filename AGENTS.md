# AGENTS.md

- Never commit directly to `main`; use `feature/…` or `fixbug/…` branches and open a PR.
- Run `swift build && swift test` before committing.
- User-facing changes go in `CHANGELOG.md`; wording follows `Docs/GLOSSARY.md`.
- New UI strings: English source text is the key; add the zh-Hans and fr translations to `Resources/{zh-Hans,fr}.lproj/Localizable.strings` (`LocalizationTests` checks they match).
- Settings keys / Keychain / Bundle ID use the `org.hdcola.peektran` prefix.
- Backends implement `TextTranslator` (PeekTranCore); never reference a concrete backend from the panel.
- Code adapted from Cida keeps its attribution header and is listed in `NOTICE`.

- Commits and PRs carry no AI attribution (no `Co-Authored-By`, no "Generated with" lines, no session links).
