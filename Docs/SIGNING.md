# Stable code-signing identity

macOS (TCC) ties Screen Recording / Accessibility / Input Monitoring grants to
the app's code-signing identity. An ad-hoc signature has no certificate, so the
identity is the binary's cdhash, which changes on every build and forces the
user to re-grant every permission after each rebuild.

`Scripts/build_app.sh` therefore picks its identity in this order and prints
which one it used (plus `codesign -dv` output):

1. `SIGN_IDENTITY`, if set. `SIGN_IDENTITY=-` forces ad-hoc; an unknown name is an error.
2. `OmniVoice Dev Signing` — the self-signed certificate already in the owner's login keychain, shared with OmniVoice on purpose. Grants stay per app, because the bundle ID differs (`org.hdcola.peektran`).
3. Ad-hoc, with a warning (contributors and CI without the certificate).

Notes:
- The first build signed this way still resets PeekTran's permissions once; later rebuilds keep them.
- Stale entries: `tccutil reset All org.hdcola.peektran`.
- Not Developer ID signing or notarization; Gatekeeper still warns on first launch.
- If the certificate is ever replaced, users must re-grant permissions once more; back up the `.p12`.
