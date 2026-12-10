# Test fixtures

## `attestation.json`

Not in the repo, and not required: `attest_test.ts` skips the two tests that read it when the file is absent, or when
the suite runs without `--allow-read` (which is how CI runs it).

An assertion can be built in a test from a generated key. An attestation cannot: its chain ends at Apple's App Attest
root. The only honest test of the full attestation path is a real attestation from a real build, captured once.

To capture one, run a debug build on a physical iPhone (the Simulator cannot attest), have the app print the
registration body it sends to `wsie_nearby` (`op: "attest"`), and save it here with a `capturedAt` field:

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
deno test --allow-net --allow-env --allow-read supabase/functions/_shared_wsie/
```

Nothing in the file is secret, but a fixture pinned to one device and one week rots, so it stays out of the repo by
default.
