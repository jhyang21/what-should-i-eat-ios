# Test fixtures

## `attestation.json`

Not in the repo, and not required: `attest_test.ts` skips the two tests that read it when the file is absent, or when
the suite runs without `--allow-read` (which is how CI runs it).

Every check in `verifyAttestation` already runs in CI against a test chain that `attest_test.ts` builds under its own
root. What only a real attestation proves is that Apple's own certificates parse and verify under the embedded Apple
root. So capture one real attestation, once.

The build must attest in Apple's **production** environment. `verifyAttestation` refuses a development key
(`bad_aaguid`), and a debug build run from Xcode attests in the development environment unless told otherwise. Use
either:

- a TestFlight build, which Apple always attests in production (Apple's "Establishing your app's integrity" page), or
- a debug build whose entitlements set `com.apple.developer.devicecheck.appattest-environment` to `production`.

Run it on a physical iPhone (the Simulator cannot attest), have the app print the registration body it sends to
`wsie_nearby` (`op: "attest"`), and save it here with a `capturedAt` field:

```json
{
  "keyId": "...",
  "attestation": "...",
  "installId": "...",
  "timestamp": 1765360000,
  "capturedAt": "2026-12-10T18:20:00Z"
}
```

`capturedAt` is the moment the chain is judged against; Apple's leaf certificate is short-lived. Then run:

```sh
deno test --frozen --allow-env --allow-read supabase/functions/_shared_wsie/
```

Nothing in the file is secret, but a fixture pinned to one device and one week rots, so it stays out of the repo by
default.
