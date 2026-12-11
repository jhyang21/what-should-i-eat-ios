// Production wiring for the wsie_ functions: the service-role client and the
// database-backed halves of GuardDeps and AttestDeps.
//
// Only the `import.meta.main` block of each function calls into this file, so
// tests never reach it. SUPABASE_URL and SUPABASE_SERVICE_ROLE_KEY are
// injected by the platform. Every object touched here is a wsie_ one.

// npm:, not esm.sh: esm.sh rebuilds a module on its own schedule, so the bytes
// behind one URL change and the lock file's hash stops matching. An npm
// tarball never changes once published.
import { createClient, type SupabaseClient } from 'npm:@supabase/supabase-js@2.56.0';
import { verifyAssertion, verifyAttestation } from './attest.ts';
import type { AttestDeps, GuardDeps } from './guard.ts';

let cachedClient: SupabaseClient | null = null;

export function serviceClient(): SupabaseClient {
  if (!cachedClient) {
    const url = Deno.env.get('SUPABASE_URL');
    const key = Deno.env.get('SUPABASE_SERVICE_ROLE_KEY');
    if (!url || !key) throw new Error('SUPABASE_URL / SUPABASE_SERVICE_ROLE_KEY must be present');
    cachedClient = createClient(url, key, { auth: { persistSession: false } });
  }
  return cachedClient;
}

export function productionGuardDeps(): GuardDeps {
  return {
    env: (key) => Deno.env.get(key),
    now: () => new Date(),
    async consumeRate(key, window, limit, cost) {
      const { data, error } = await serviceClient().rpc('wsie_consume_rate', {
        p_key: key,
        p_window: window,
        p_limit: limit,
        p_cost: cost,
      });
      if (error) throw new Error(error.message);
      return data === true;
    },
  };
}

export function productionAttestDeps(): AttestDeps {
  return {
    verifyAttestation,
    verifyAssertion,
    async getAttestKey(keyId) {
      const { data, error } = await serviceClient()
        .from('wsie_attest_keys')
        .select('key_id, install_id, rp_id, public_key, counter')
        .eq('key_id', keyId)
        .maybeSingle();
      if (error) throw new Error(error.message);
      return data ? { ...data, counter: Number(data.counter ?? 0) } : null;
    },
    async insertAttestKey(row) {
      // ON CONFLICT DO NOTHING: an existing key is never overwritten, so its
      // counter cannot be reset. Only an inserted row comes back.
      const { data, error } = await serviceClient()
        .from('wsie_attest_keys')
        .upsert(row, { onConflict: 'key_id', ignoreDuplicates: true })
        .select('key_id');
      if (error) throw new Error(error.message);
      return Array.isArray(data) && data.length === 1;
    },
    async advanceAttestCounter(keyId, counter, at) {
      // One UPDATE ... WHERE counter < $counter RETURNING key_id. Of two
      // requests carrying the same counter, only the first changes a row.
      const { data, error } = await serviceClient()
        .from('wsie_attest_keys')
        .update({ counter, last_seen_at: at.toISOString() })
        .eq('key_id', keyId)
        .lt('counter', counter)
        .select('key_id');
      if (error) throw new Error(error.message);
      return Array.isArray(data) && data.length === 1;
    },
  };
}
