// Production wiring for the wsie_ functions: the service-role client and the
// database-backed halves of GuardDeps and AttestDeps.
//
// Only the `import.meta.main` block of each function calls into this file, so
// tests never reach it. SUPABASE_URL and SUPABASE_SERVICE_ROLE_KEY are
// injected by the platform. Every object touched here is a wsie_ one.

import { createClient, type SupabaseClient } from 'https://esm.sh/@supabase/supabase-js@2.56.0';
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
    async consumeRate(key, window, limit) {
      const { data, error } = await serviceClient().rpc('wsie_consume_rate', {
        p_key: key,
        p_window: window,
        p_limit: limit,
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
      if (!data) return null;
      return {
        key_id: data.key_id,
        install_id: data.install_id,
        rp_id: data.rp_id,
        public_key: data.public_key,
        counter: Number(data.counter ?? 0),
      };
    },
    async putAttestKey(row) {
      const { error } = await serviceClient().from('wsie_attest_keys').upsert(row, { onConflict: 'key_id' });
      if (error) throw new Error(error.message);
    },
    async touchAttestKey(keyId, counter) {
      // Only ever moves the counter forward, so two requests that land out of
      // order cannot wind it back.
      const { error } = await serviceClient()
        .from('wsie_attest_keys')
        .update({ counter, last_seen_at: new Date().toISOString() })
        .eq('key_id', keyId)
        .lt('counter', counter);
      if (error) throw new Error(error.message);
    },
  };
}
