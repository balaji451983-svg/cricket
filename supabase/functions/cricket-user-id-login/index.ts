import { createClient } from "https://esm.sh/@supabase/supabase-js@2";

const CORS = {
  "Access-Control-Allow-Origin": "*",
  "Access-Control-Allow-Headers": "authorization, x-client-info, apikey, content-type",
  "Access-Control-Allow-Methods": "POST, OPTIONS",
};

function json(body: unknown, status = 200) {
  return new Response(JSON.stringify(body), {
    status,
    headers: { ...CORS, "Content-Type": "application/json" },
  });
}

const GENERIC_ERROR = { error: { message: "Invalid Cricket User ID or password." } };

Deno.serve(async (req) => {
  if (req.method === "OPTIONS") return new Response("ok", { headers: CORS });
  if (req.method !== "POST") return json(GENERIC_ERROR, 405);

  try {
    const body = await req.json().catch(() => ({}));
    const cricketUserId = String(body.cricket_user_id || "").trim();
    const password = String(body.password || "");
    if (!cricketUserId || !password) return json(GENERIC_ERROR, 401);

    const supabaseUrl = Deno.env.get("SUPABASE_URL") || "";
    const serviceRoleKey = Deno.env.get("SUPABASE_SERVICE_ROLE_KEY") || "";
    const publishableKey = Deno.env.get("SUPABASE_PUBLISHABLE_KEY") ||
      Deno.env.get("SUPABASE_ANON_KEY") || "";
    if (!supabaseUrl || !serviceRoleKey || !publishableKey) return json(GENERIC_ERROR, 500);

    // Trusted server-only admin client. The registered email is never returned.
    const admin = createClient(supabaseUrl, serviceRoleKey, {
      auth: { persistSession: false, autoRefreshToken: false },
    });
    const lookup = await admin.rpc("get_cricket_user_id_login_email", {
      p_cricket_user_id: cricketUserId,
    });
    const email = typeof lookup.data === "string" ? lookup.data.trim().toLowerCase() : "";
    if (!email || lookup.error) return json(GENERIC_ERROR, 401);

    const authClient = createClient(supabaseUrl, publishableKey, {
      auth: { persistSession: false, autoRefreshToken: false },
    });
    const signedIn = await authClient.auth.signInWithPassword({ email, password });
    if (signedIn.error || !signedIn.data.session) return json(GENERIC_ERROR, 401);

    const session = signedIn.data.session;
    // Return only tokens + non-private session metadata required by supabase-js.
    return json({
      session: {
        access_token: session.access_token,
        refresh_token: session.refresh_token,
        expires_in: session.expires_in,
        expires_at: session.expires_at,
        token_type: session.token_type,
        provider_token: null,
        provider_refresh_token: null,
        user: {
          id: session.user.id,
          aud: session.user.aud,
          role: session.user.role,
          email: "",   // never disclose private email in this Cricket User ID response
          email_confirmed_at: session.user.email_confirmed_at,
          phone: "",
          confirmed_at: session.user.confirmed_at,
          last_sign_in_at: session.user.last_sign_in_at,
          app_metadata: {},
          user_metadata: {},
          identities: [],
          created_at: session.user.created_at,
          updated_at: session.user.updated_at,
        },
      },
    });
  } catch (_) {
    return json(GENERIC_ERROR, 401);
  }
});
