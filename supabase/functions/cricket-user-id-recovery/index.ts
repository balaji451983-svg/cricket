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

const NEUTRAL = { ok: true };   // never reveal whether an account exists

Deno.serve(async (req) => {
  if (req.method === "OPTIONS") return new Response("ok", { headers: CORS });
  if (req.method !== "POST") return json(NEUTRAL, 405);
  try {
    const body = await req.json().catch(() => ({}));
    const email = String(body.email || "").trim().toLowerCase();
    if (!email || !email.includes("@")) return json(NEUTRAL);

    const supabaseUrl = Deno.env.get("SUPABASE_URL") || "";
    const serviceRoleKey = Deno.env.get("SUPABASE_SERVICE_ROLE_KEY") || "";
    const smtpHost = Deno.env.get("SMTP_HOST") || "";
    const smtpUser = Deno.env.get("SMTP_USER") || "";
    const smtpPass = Deno.env.get("SMTP_PASS") || "";
    const smtpFrom = Deno.env.get("SMTP_FROM") || Deno.env.get("ADMIN_SUPPORT_EMAIL") || smtpUser;
    if (!supabaseUrl || !serviceRoleKey || !smtpHost || !smtpUser || !smtpPass || !smtpFrom) return json(NEUTRAL);

    const admin = createClient(supabaseUrl, serviceRoleKey, {
      auth: { persistSession: false, autoRefreshToken: false },
    });
    const profileResult = await admin
      .from("profiles")
      .select("id,email,cricket_user_id")
      .eq("email", email)
      .not("cricket_user_id", "is", null)
      .maybeSingle();
    if (profileResult.error || !profileResult.data?.email || !profileResult.data?.cricket_user_id) return json(NEUTRAL);

    // Require verified ownership before revealing a Cricket User ID.
    const userResult = await admin.auth.admin.getUserById(profileResult.data.id);
    if (userResult.error || !userResult.data.user?.email_confirmed_at) return json(NEUTRAL);

    const { default: nodemailer } = await import("npm:nodemailer@6");
    const transporter = nodemailer.createTransport({
      host: smtpHost,
      port: Number(Deno.env.get("SMTP_PORT") || 587),
      secure: (Deno.env.get("SMTP_SECURE") || "false") === "true",
      auth: { user: smtpUser, pass: smtpPass },   // server secret only
    });
    await transporter.sendMail({
      from: smtpFrom,
      to: email,
      subject: "Your BATZILO Cricket User ID",
      text:
        "A Cricket User ID recovery request was received.\n\n" +
        `Cricket User ID: ${profileResult.data.cricket_user_id}\n\n` +
        "If you did not request this, ignore this email. No password or private profile data is included.",
    });
  } catch (_) { /* neutral response; never reveal account details */ }
  return json(NEUTRAL);
});
