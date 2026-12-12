// The smoke run's gateway check, apart from the script so a test can hold it
// to its rule. Never imported by a function.

/**
 * Judges the answer to an empty body posted with the key on `apikey` only.
 * Each function refuses `{}` with its own 400 `bad_request` before any
 * attest or rate code runs, so that answer is the only one that proves the
 * gateway let the key through. Returns null for it, and otherwise the error
 * to print: a 401 is the gateway refusing the key; anything else (a 404 for
 * a wrong URL or a missing function, a 5xx, a 200) proves nothing.
 */
export function gatewayVerdict(name: string, status: number, json: unknown): string | null {
  if (status === 400 && (json as { error?: unknown } | null)?.error === 'bad_request') return null;
  if (status === 401) {
    return `GATEWAY REFUSED the key on apikey for ${name} (HTTP 401). Fallback: verify_jwt = false for both ` +
      'functions plus a check of the apikey header in code (supabase/README.md, "Contract").';
  }
  return `unexpected HTTP ${status} from ${name}: expected its own 400 bad_request, so the gateway check proves nothing`;
}
