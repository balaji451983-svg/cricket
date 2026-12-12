import { createClient } from "npm:@supabase/supabase-js@2";

const corsHeaders = {
  "Access-Control-Allow-Origin": "*",
  "Access-Control-Allow-Headers": "authorization, apikey, x-client-info, content-type",
  "Access-Control-Allow-Methods": "POST, OPTIONS",
  "Content-Type": "application/json",
};

function json(status: number, body: Record<string, unknown>) {
  return new Response(JSON.stringify(body), { status, headers: corsHeaders });
}

function formatValue(value: unknown) {
  if (value === null || value === undefined || value === "") return "Not recorded";
  return String(value);
}

function formatDuration(minutesValue: unknown) {
  const minutes = Number(minutesValue);
  if (!Number.isFinite(minutes) || minutes <= 0) return "Not recorded";
  if (minutes === 3.5) return "3 minutes 30 seconds";
  if (minutes === 1440) return "1 day";
  if (minutes === 4320) return "3 days";
  if (minutes === 2880) return "48 hours";
  if (minutes >= 60 && Number.isInteger(minutes) && minutes % 60 === 0) return `${minutes / 60} hours`;
  return `${minutes} minutes`;
}

function emailText(payload: Record<string, any>, adminDashboardUrl: string) {
  const lines = [
    "A new Cricket FindTeam account suspension appeal was submitted.",
    "",
    `Appeal ID: ${formatValue(payload.appeal_reference || payload.appeal_id)}`,
    `User ID: ${formatValue(payload.user_id)}`,
    `Username: ${formatValue(payload.username)}`,
    `Registered email: ${formatValue(payload.registered_email)}`,
    `Suspension reference: ${formatValue(payload.suspension_reference)}`,
    `Suspension reason: ${formatValue(payload.suspension_reason)}`,
    `Violation category: ${formatValue(payload.violation_category)}`,
    `Suspension duration: ${formatDuration(payload.suspension_duration_minutes)}`,
    `Suspension start: ${formatValue(payload.suspension_starts_at)}`,
    `Suspension expiry: ${formatValue(payload.suspension_expires_at)}`,
    `Warning count: ${formatValue(payload.warning_count)}`,
    `Violation count: ${formatValue(payload.violation_count)}`,
    `Appeal submitted: ${formatValue(payload.appeal_submitted_at)}`,
    "",
    "Appeal explanation:",
    formatValue(payload.appeal_explanation),
  ];
  if (adminDashboardUrl) {
    lines.push("", `Admin dashboard: ${adminDashboardUrl}`);
  }
  return lines.join("\n");
}

Deno.serve(async (request: Request) => {
  if (request.method === "OPTIONS") return new Response("ok", { headers: corsHeaders });
  if (request.method !== "POST") return json(405, { error: { code: "METHOD_NOT_ALLOWED", message: "Use POST." } });

  const supabaseUrl = Deno.env.get("SUPABASE_URL");
  const anonKey = Deno.env.get("SUPABASE_ANON_KEY");
  const serviceRoleKey = Deno.env.get("SUPABASE_SERVICE_ROLE_KEY");
  if (!supabaseUrl || !anonKey || !serviceRoleKey) {
    return json(503, { error: { code: "BACKEND_MISCONFIGURED", message: "Email worker is not configured." } });
  }

  const authorization = request.headers.get("Authorization");
  if (!authorization) return json(401, { error: { code: "UNAUTHORIZED", message: "Sign in required." } });

  let payload: { appealId?: string };
  try {
    payload = await request.json();
  } catch {
    return json(400, { error: { code: "INVALID_REQUEST", message: "Invalid JSON body." } });
  }
  const appealId = String(payload.appealId || "").trim();
  if (!/^[0-9a-f]{8}-[0-9a-f]{4}-[1-8][0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$/i.test(appealId)) {
    return json(400, { error: { code: "INVALID_APPEAL_ID", message: "A valid appeal ID is required." } });
  }

  const userClient = createClient(supabaseUrl, anonKey, {
    global: { headers: { Authorization: authorization } },
    auth: { persistSession: false, autoRefreshToken: false },
  });
  const { data: authData, error: authError } = await userClient.auth.getUser();
  if (authError || !authData.user) {
    return json(401, { error: { code: "UNAUTHORIZED", message: "Your session is invalid or expired." } });
  }
  const caller = authData.user;
  const admin = createClient(supabaseUrl, serviceRoleKey, {
    auth: { persistSession: false, autoRefreshToken: false },
  });

  const { data: appeal, error: appealError } = await admin
    .from("suspension_appeals")
    .select("id,user_id")
    .eq("id", appealId)
    .maybeSingle();
  if (appealError || !appeal) {
    return json(404, { error: { code: "APPEAL_NOT_FOUND", message: "Appeal not found." } });
  }

  const isOwner = appeal.user_id === caller.id;
  let isSupervisor = false;
  if (!isOwner && caller.email) {
    const { data: supervisor } = await admin
      .from("supervisor_emails")
      .select("email")
      .eq("email", caller.email.toLowerCase())
      .maybeSingle();
    isSupervisor = Boolean(supervisor);
  }
  if (!isOwner && !isSupervisor) {
    return json(403, { error: { code: "FORBIDDEN", message: "Not authorized for this appeal email job." } });
  }

  const { data: logs, error: logsError } = await admin
    .from("moderation_email_logs")
    .select("id,recipient_email,subject,payload,status,attempt_count")
    .eq("appeal_id", appealId)
    .in("status", ["queued", "failed"])
    .order("created_at", { ascending: true });
  if (logsError) return json(503, { error: { code: "EMAIL_LOG_LOAD_FAILED", message: "Could not load queued appeal emails." } });
  if (!logs?.length) return json(200, { ok: true, processed: 0 });

  const smtpHost = Deno.env.get("SMTP_HOST") || "";
  const smtpUser = Deno.env.get("SMTP_USER") || "";
  const smtpPass = Deno.env.get("SMTP_PASS") || "";
  const smtpFrom = Deno.env.get("SMTP_FROM") || Deno.env.get("ADMIN_EMAIL") || Deno.env.get("ADMIN_SUPPORT_EMAIL") || smtpUser;
  const adminDashboardUrl = Deno.env.get("APP_URL") || Deno.env.get("ADMIN_DASHBOARD_URL") || "";
  const envRecipient = (Deno.env.get("ADMIN_EMAIL") || "").trim().toLowerCase();

  let sent = 0;
  let failed = 0;

  if (!smtpHost || !smtpUser || !smtpPass || !smtpFrom) {
    for (const log of logs) {
      await admin.from("moderation_email_logs").update({
        status: "failed",
        error_message: "SMTP is not configured (SMTP_HOST/SMTP_USER/SMTP_PASS/SMTP_FROM).",
        attempt_count: Number(log.attempt_count || 0) + 1,
        updated_at: new Date().toISOString(),
      }).eq("id", log.id);
      failed++;
    }
    return json(200, { ok: false, queued: true, sent, failed, error: "SMTP not configured; appeal email remains logged for retry." });
  }

  const { default: nodemailer } = await import("npm:nodemailer@6");
  const transporter = nodemailer.createTransport({
    host: smtpHost,
    port: Number(Deno.env.get("SMTP_PORT") || 587),
    secure: (Deno.env.get("SMTP_SECURE") || "false") === "true",
    auth: { user: smtpUser, pass: smtpPass },
  });

  for (const log of logs) {
    const configuredRecipient = String(log.recipient_email || "").trim();
    const recipient = configuredRecipient.includes("@") ? configuredRecipient : envRecipient;
    const attemptCount = Number(log.attempt_count || 0) + 1;
    if (!recipient.includes("@")) {
      await admin.from("moderation_email_logs").update({
        status: log.status === "queued" ? "skipped" : log.status,
        error_message: "No supervisor email recipient is configured.",
        attempt_count: attemptCount,
        updated_at: new Date().toISOString(),
      }).eq("id", log.id);
      failed++;
      continue;
    }
    try {
      const info = await transporter.sendMail({
        from: smtpFrom,
        to: recipient,
        subject: String(log.subject || "Cricket FindTeam — New Account Suspension Appeal"),
        text: emailText((log.payload || {}) as Record<string, any>, adminDashboardUrl),
      });
      await admin.from("moderation_email_logs").update({
        status: "sent",
        provider_message_id: info?.messageId || null,
        error_message: null,
        attempt_count: attemptCount,
        updated_at: new Date().toISOString(),
      }).eq("id", log.id);
      sent++;
    } catch (error) {
      await admin.from("moderation_email_logs").update({
        status: "failed",
        error_message: error instanceof Error ? error.message.slice(0, 500) : "Email delivery failed.",
        attempt_count: attemptCount,
        updated_at: new Date().toISOString(),
      }).eq("id", log.id);
      failed++;
    }
  }

  return json(200, { ok: failed === 0, sent, failed, processed: logs.length });
});
