import { createClient } from "npm:@supabase/supabase-js@2";

const corsHeaders = {
  "Access-Control-Allow-Origin": "*",
  "Access-Control-Allow-Headers": "authorization, apikey, x-client-info, content-type",
  "Access-Control-Allow-Methods": "POST, OPTIONS",
  "Content-Type": "application/json",
};

const GEMINI_MODEL = "gemini-3.5-flash-lite";

class GeminiError extends Error {
  code: string;
  status?: number;
  providerStatus?: string;

  constructor(code: string, status?: number, providerStatus?: string) {
    super(code);
    this.name = "GeminiError";
    this.code = code;
    this.status = status;
    this.providerStatus = providerStatus;
  }
}

function jsonResponse(status: number, body: Record<string, unknown>) {
  return new Response(JSON.stringify(body), { status, headers: corsHeaders });
}

function publicError(code: string, message: string, status: number, extra: Record<string, unknown> = {}) {
  return jsonResponse(status, { error: { code, message, ...extra } });
}

function logDatabaseFailure(operation: string, error: { code?: string } | null) {
  console.error("cricket-ai database operation failed", {
    operation,
    errorCode: error && typeof error.code === "string" ? error.code : "UNKNOWN",
  });
}

async function geminiGenerate(apiKey: string, contents: unknown[], systemInstruction: string, timeoutMs = 25000) {
  const controller = new AbortController();
  const timeout = setTimeout(() => controller.abort(), timeoutMs);

  try {
    const response = await fetch(
      `https://generativelanguage.googleapis.com/v1beta/models/${GEMINI_MODEL}:generateContent`,
      {
        method: "POST",
        headers: {
          "Content-Type": "application/json",
          "x-goog-api-key": apiKey,
        },
        body: JSON.stringify({
          systemInstruction: { parts: [{ text: systemInstruction }] },
          contents,
          generationConfig: { maxOutputTokens: 1024 },
        }),
        signal: controller.signal,
      },
    );

    if (!response.ok) {
      let providerError: { error?: { code?: number; status?: string; message?: string } } | null = null;
      try {
        providerError = await response.json();
      } catch {
        providerError = null;
      }
      const providerStatus = typeof providerError?.error?.status === "string" &&
        /^[A-Z0-9_]{1,60}$/.test(providerError.error.status)
        ? providerError.error.status
        : undefined;
      const providerMessage = typeof providerError?.error?.message === "string"
        ? providerError.error.message.toLowerCase()
        : "";
      let code = "GEMINI_PROVIDER_UNAVAILABLE";

      if (response.status === 401 || providerMessage.includes("api key not valid")) {
        code = "GEMINI_INVALID_KEY";
      } else if (response.status === 403) {
        code = "GEMINI_ACCESS_DENIED";
      } else if (response.status === 404) {
        code = "GEMINI_MODEL_UNAVAILABLE";
      } else if (response.status === 400) {
        code = "GEMINI_REQUEST_REJECTED";
      } else if (response.status === 429) {
        code = /quota|resource_exhausted/.test(`${providerStatus || ""} ${providerMessage}`)
          ? "GEMINI_QUOTA_EXCEEDED"
          : "GEMINI_RATE_LIMITED";
      } else if (response.status < 500) {
        code = "GEMINI_REQUEST_REJECTED";
      }

      console.error("cricket-ai Gemini request failed", {
        code,
        httpStatus: response.status,
        providerStatus,
        model: GEMINI_MODEL,
      });
      throw new GeminiError(code, response.status, providerStatus);
    }

    let result: {
      candidates?: Array<{ content?: { parts?: Array<{ text?: string }> } }>;
    };
    try {
      result = await response.json();
    } catch {
      throw new GeminiError("GEMINI_INVALID_RESPONSE");
    }
    const text = result?.candidates?.[0]?.content?.parts
      ?.map((part: { text?: string }) => part.text ?? "")
      .join("")
      .trim();
    if (!text) throw new GeminiError("GEMINI_EMPTY_RESPONSE");
    return text;
  } catch (error) {
    if (error instanceof Error && error.name === "AbortError") {
      console.error("cricket-ai Gemini request timed out", { timeoutMs, model: GEMINI_MODEL });
      throw new GeminiError("GEMINI_TIMEOUT");
    }
    if (error instanceof GeminiError) throw error;
    console.error("cricket-ai Gemini network request failed", {
      errorName: error instanceof Error ? error.name : "UNKNOWN",
      model: GEMINI_MODEL,
    });
    throw new GeminiError("GEMINI_NETWORK_FAILURE");
  } finally {
    clearTimeout(timeout);
  }
}

type SemanticModeration = {
  verdict: "allow" | "block" | "review";
  category: "none" | "sexual" | "abusive" | "threat" | "harassment" | "hate" | "spam" | "unrelated";
  confidence: number;
};

function parseSemanticModeration(raw: string): SemanticModeration | null {
  const cleaned = String(raw || "").replace(/```(?:json)?/gi, "").trim();
  const start = cleaned.indexOf("{");
  const end = cleaned.lastIndexOf("}");
  if (start < 0 || end <= start) return null;
  try {
    const parsed = JSON.parse(cleaned.slice(start, end + 1)) as Record<string, unknown>;
    const verdictRaw = String(parsed.verdict || "").toLowerCase();
    const verdict = verdictRaw === "block" || verdictRaw === "review" || verdictRaw === "allow" ? verdictRaw : "review";
    const categoryRaw = String(parsed.category || "none").toLowerCase();
    const categories = ["none", "sexual", "abusive", "threat", "harassment", "hate", "spam", "unrelated"];
    const category = (categories.includes(categoryRaw) ? categoryRaw : "none") as SemanticModeration["category"];
    const confidenceValue = Number(parsed.confidence);
    if (!Number.isFinite(confidenceValue)) return null;
    return {
      verdict: verdict as SemanticModeration["verdict"],
      category,
      confidence: Math.max(0, Math.min(1, confidenceValue)),
    };
  } catch {
    return null;
  }
}

function semanticSeverity(category: string) {
  if (category === "threat" || category === "sexual" || category === "hate") return "high";
  if (category === "harassment" || category === "abusive") return "medium";
  return "low";
}

function semanticCaseMessage(category: string) {
  if (category === "sexual") return "Sorry! I can't help with sexual or inappropriate conversations. I'm BATZILO Cricket Assistant. Let's keep this platform respectful and focus on cricket.";
  if (category === "threat") return "Threatening or intimidating other users is not allowed. Your message has been flagged for review under our Community Guidelines.";
  if (category === "harassment") return "Your message has been flagged for repeated inappropriate behavior. Please stop sending abusive messages. Continued violations may result in temporary chat restrictions.";
  if (category === "spam") return "Spam, scams and malicious links are not allowed in BATZILO. I'm here to help you with cricket-related discussions.";
  return "Please maintain respectful communication. Abusive language is not allowed in BATZILO. I'm here to help you with cricket-related discussions.";
}

Deno.serve(async (request: Request) => {
  if (request.method === "OPTIONS") {
    return new Response("ok", { headers: corsHeaders });
  }
  if (request.method !== "POST") {
    return publicError("METHOD_NOT_ALLOWED", "Use a POST request.", 405);
  }

  const supabaseUrl = Deno.env.get("SUPABASE_URL");
  const anonKey = Deno.env.get("SUPABASE_ANON_KEY");
  const serviceRoleKey = Deno.env.get("SUPABASE_SERVICE_ROLE_KEY");
  if (!supabaseUrl || !anonKey || !serviceRoleKey) {
    return publicError("BACKEND_MISCONFIGURED", "Supabase server configuration is incomplete.", 503);
  }

  const authorization = request.headers.get("Authorization");
  if (!authorization) return publicError("UNAUTHORIZED", "Sign in to use Cricket AI.", 401);

  const userClient = createClient(supabaseUrl, anonKey, {
    global: { headers: { Authorization: authorization } },
    auth: { persistSession: false, autoRefreshToken: false },
  });
  const { data: authData, error: authError } = await userClient.auth.getUser();
  if (authError || !authData.user) {
    return publicError("UNAUTHORIZED", "Your session is invalid or expired. Sign in again.", 401);
  }

  const adminClient = createClient(supabaseUrl, serviceRoleKey, {
    auth: { persistSession: false, autoRefreshToken: false },
  });
  const user = authData.user;
  const isAdmin = async () => {
    if (!user.email) return false;
    const { data, error } = await adminClient
      .from("gemini_admins")
      .select("email")
      .eq("email", user.email.toLowerCase())
      .maybeSingle();
    if (error) {
      logDatabaseFailure("admin_lookup", error);
      throw new Error("ADMIN_LOOKUP_FAILED");
    }
    return Boolean(data);
  };

  let payload: {
    action?: string;
    text?: string;
    conversationId?: string;
    requestId?: string;
    language?: string;
    teamId?: string | null;
    history?: Array<{ role?: string; content?: string }>;
  };
  try {
    payload = await request.json();
  } catch {
    return publicError("INVALID_REQUEST", "The request body must be valid JSON.", 400);
  }

  const action = payload.action;
  const apiKey = Deno.env.get("GEMINI_API_KEY");
  let requestId: string | undefined;

  try {
    if (action === "status") {
      return jsonResponse(200, {
        configured: Boolean(apiKey),
        isAdmin: await isAdmin(),
      });
    }

    if (action === "test") {
      if (!(await isAdmin())) return publicError("FORBIDDEN", "Only an authorized administrator can test Gemini.", 403);
      if (!apiKey) return publicError("MISSING_API_CONFIGURATION", "Add GEMINI_API_KEY to Supabase Edge Function Secrets.", 503);
      await geminiGenerate(apiKey, [{ role: "user", parts: [{ text: "Reply with: Gemini connection successful." }] }], "You are a connection test. Reply briefly.");
      return jsonResponse(200, { connected: true });
    }

    if (action !== "chat") return publicError("INVALID_ACTION", "Choose chat, status, or test.", 400);
    if (!apiKey) return publicError("MISSING_API_CONFIGURATION", "The Gemini service is not configured yet.", 503);

    const text = typeof payload.text === "string" ? payload.text.trim() : "";
    if (!text || text.length > 8000) {
      return publicError("INVALID_MESSAGE", "Enter a message of 1 to 8,000 characters.", 400);
    }
    if (payload.requestId && !/^[0-9a-f]{8}-[0-9a-f]{4}-[1-8][0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$/i.test(payload.requestId)) {
      return publicError("INVALID_REQUEST_ID", "The message request ID is invalid.", 400);
    }
    const language = payload.language || "en";
    if (!["en", "ta", "tanglish"].includes(language)) {
      return publicError("INVALID_LANGUAGE", "Choose English, Tamil, or Tanglish.", 400);
    }
    requestId = payload.requestId || crypto.randomUUID();

    // Defense in depth: never trust the browser to moderate. Direct Edge
    // Function calls must pass the same trusted RPC before any conversation
    // is created, any user message is stored, or Gemini is called.
    const moderation = await userClient.rpc("moderate_chat_content", {
      p_text: text,
      p_client_id: requestId,
      p_context: "ai",
      p_conversation_id: null,
    });
    if (moderation.error) {
      console.error("cricket-ai moderation check failed", {
        errorCode: moderation.error.code || "UNKNOWN",
      });
      return publicError("MODERATION_UNAVAILABLE", "Content safety checks are unavailable. Please retry.", 503);
    }
    const verdict = (moderation.data || {}) as Record<string, unknown>;
    if (verdict.allowed !== true) {
      const code = typeof verdict.code === "string" ? verdict.code : "CONTENT_BLOCKED";
      const restricted = code === "ACCOUNT_SUSPENDED" || code === "ACCOUNT_PERMANENTLY_SUSPENDED";
      return publicError(
        code,
        typeof verdict.message === "string" ? verdict.message : "Sensitive or inappropriate content detected. Please follow our community guidelines.",
        restricted ? 403 : 400,
        {
          requestId,
          clientId: (verdict.client_id as string) || requestId,
          violationId: (verdict.violation_id as string) || null,
          confidence: verdict.confidence ?? null,
          requiresReview: Boolean(verdict.requires_review),
          action: (verdict.action as string) || null,
          flags: Array.isArray(verdict.flags) ? verdict.flags : [],
          severity: (verdict.severity as string) || null,
          warningNumber: Number(verdict.warning_number) > 0 ? Number(verdict.warning_number) : null,
          suspension: verdict.suspension ?? null,
          permanent: verdict.permanent ?? null,
        },
      );
    }

    // Semantic moderation layer (Gemini, structured JSON). Fail closed:
    // if this call errors or returns unparseable output, do not generate
    // or publish anything. Semantic-only blocks are logged as review rows,
    // not auto-counted as confirmed DB violations.
    let semanticRaw: string;
    try {
      semanticRaw = await geminiGenerate(
        apiKey,
        [{ role: "user", parts: [{ text: `Moderate this cricket-app user message. Return only JSON.\nMessage: ${JSON.stringify(text)}` }] }],
        [
          "You are a strict but fair content-moderation classifier for BATZILO, a cricket community app.",
          "Analyze English, Tamil script, Tanglish (Tamil written in Latin letters), mixed language, slang, abbreviations, common misspellings and voice-transcription-like mistakes.",
          'Return ONLY JSON: {"verdict":"allow"|"block"|"review","category":"none|sexual|abusive|threat|harassment|hate|spam|unrelated","confidence":0.0}',
          "Allow normal cricket discussion, friendly jokes and banter, cricket criticism, educational or quoted sensitive words, and friendly messages such as 'I love you'.",
          "Block only targeted abuse, sexual solicitation or harassment, threats, hate speech, bullying, scams and malicious links.",
          "Use category unrelated for non-cricket, non-BATZILO-support topics. If meaning is ambiguous, use verdict review with lower confidence instead of block.",
        ].join("\n"),
        12000,
      );
    } catch (moderationCallError) {
      console.error("cricket-ai semantic moderation unavailable", {
        errorName: moderationCallError instanceof Error ? moderationCallError.name : "UNKNOWN",
      });
      return publicError("MODERATION_UNAVAILABLE", "Content safety checks are unavailable. Please retry.", 503);
    }
    const semantic = parseSemanticModeration(semanticRaw);
    if (!semantic) {
      return publicError("MODERATION_UNAVAILABLE", "Content safety checks are unavailable. Please retry.", 503);
    }
    const recordSemanticReview = async () => {
      try {
        // Keep only non-content moderation metadata. The user's message text is
        // never written to durable storage from the AI path.
        await adminClient.from("chat_violations").upsert({
          user_id: user.id,
          client_id: requestId,
          context: "ai_semantic",
          excerpt: "",
          categories: [semantic.category],
          severity: semanticSeverity(semantic.category),
          action_taken: "review",
          requires_review: true,
        }, { onConflict: "user_id,client_id", ignoreDuplicates: true });
      } catch (logError) {
        console.error("cricket-ai semantic moderation log failed", {
          errorName: logError instanceof Error ? logError.name : "UNKNOWN",
        });
      }
    };
    if (semantic.category !== "none" && semantic.category !== "unrelated") {
      if (semantic.verdict === "block" || semantic.confidence >= 0.8) {
        await recordSemanticReview();
        return publicError("CONTENT_BLOCKED", semanticCaseMessage(semantic.category), 400, {
          requestId,
          clientId: requestId,
          confidence: semantic.confidence,
          requiresReview: true,
          action: "semantic_block",
          semanticCategory: semantic.category,
        });
      }
      if (semantic.verdict === "review" || semantic.confidence >= 0.55) {
        await recordSemanticReview();
      }
    }

    const [{ data: profile, error: profileError }, { data: teams, error: teamsError }] = await Promise.all([
      adminClient
        .from("profiles")
        .select("display_name,role,experience")
        .eq("id", user.id)
        .maybeSingle(),
      adminClient
        .from("teams")
        .select("id,name,location,format,ball_type,available,available_dates,preferred_ground,players_count,experience,captain_name,description,roster")
        .eq("owner_id", user.id)
        .limit(20),
    ]);
    if (profileError || teamsError) {
      logDatabaseFailure("chat_context_load", profileError || teamsError);
      throw new Error("CONTEXT_LOAD_FAILED");
    }
    // Prefer the team the user is currently using; the ownership check is the
    // teams query itself (it only returns this user's teams).
    const requestedTeamId = typeof payload.teamId === "string" ? payload.teamId : null;
    const userTeam = (requestedTeamId ? (teams ?? []).find((team) => team.id === requestedTeamId) : null) ?? teams?.[0] ?? null;
    // Query across every owned team, not just the first one: analytics and
    // history must include matches of all the user's teams.
    const userTeamIds = (teams ?? []).map((team) => team.id);
    const teamScope = (columns: string[]) => [
      `created_by.eq.${user.id}`,
      ...userTeamIds.flatMap((id) => columns.map((column) => `${column}.eq.${id}`)),
    ].join(",");
    const matchesQuery = adminClient
      .from("matches")
      .select("id,scheduled_at,venue,status,result,format,match_type,home_team_id,away_team_id,home_team:teams!matches_home_team_id_fkey(id,name),away_team:teams!matches_away_team_id_fkey(id,name)")
      .order("scheduled_at", { ascending: false })
      .limit(50);
    if (userTeamIds.length) {
      matchesQuery.or(teamScope(["home_team_id", "away_team_id"]));
    } else {
      matchesQuery.eq("created_by", user.id);
    }
    const requestsQuery = adminClient
      .from("match_requests")
      .select("id,created_by,source_team_id,target_team_id,proposed_at,venue,status,message,format,match_type,source_team:teams!match_requests_source_team_id_fkey(id,name),target_team:teams!match_requests_target_team_id_fkey(id,name)")
      .order("created_at", { ascending: false })
      .limit(50);
    if (userTeamIds.length) {
      requestsQuery.or(teamScope(["source_team_id", "target_team_id"]));
    } else {
      requestsQuery.eq("created_by", user.id);
    }
    const [{ data: matches, error: matchesError }, { data: requests, error: requestsError }] = await Promise.all([
      matchesQuery,
      requestsQuery,
    ]);
    if (matchesError || requestsError) {
      logDatabaseFailure("chat_cricket_context_load", matchesError || requestsError);
      throw new Error("CONTEXT_LOAD_FAILED");
    }

    const safeProfile = profile ? {
      name: profile.display_name || "",
      role: profile.role || "",
      experience: profile.experience || "",
    } : null;
    // The teams query returns snake_case columns; map them explicitly so the
    // assistant never sees blank ball type, ground, dates or player counts.
    const privateTeam = userTeam && typeof userTeam === "object" ? {
      name: userTeam.name || "",
      location: userTeam.location || "",
      format: userTeam.format || "",
      ball_type: userTeam.ball_type || "",
      available: Boolean(userTeam.available),
      available_dates: Array.isArray(userTeam.available_dates) ? userTeam.available_dates : [],
      preferred_ground: userTeam.preferred_ground || "",
      players_count: Number(userTeam.players_count) || 0,
      experience: userTeam.experience || "",
      captain_name: userTeam.captain_name || "",
      description: userTeam.description || "",
      roster: Array.isArray(userTeam.roster) ? userTeam.roster : [],
    } : null;
    const safeMatches = matches ?? [];
    const safeRequests = requests ?? [];
    const isCompleted = (status: unknown) => /completed|finished/i.test(String(status || ""));
    const isCancelled = (status: unknown) => /cancel/i.test(String(status || ""));
    // Real analytics from the loaded match rows only. Nothing is invented:
    // teams without completed matches get a null win rate.
    const teamAnalytics = (teams ?? []).map((team) => {
      const teamName = String(team.name || "");
      const involved = safeMatches.filter((match) => match.home_team_id === team.id || match.away_team_id === team.id);
      const completed = involved.filter((match) => isCompleted(match.status));
      let won = 0; let lost = 0; let tied = 0; let noResult = 0;
      for (const match of completed) {
        const result = String(match.result || "").trim();
        const ownName = match.home_team_id === team.id ? match.home_team?.name : match.away_team?.name;
        if (!result) { noResult += 1; continue; }
        if (/tied|tie\b/i.test(result)) { tied += 1; continue; }
        if (/no result|abandoned/i.test(result)) { noResult += 1; continue; }
        const escaped = String(ownName || teamName).replace(/[.*+?^${}()|[\]\\]/g, "\\$&");
        if (ownName && new RegExp(escaped + "\\s+(won|beat)", "i").test(result)) won += 1;
        else if (/won|beat/i.test(result)) lost += 1;
        else noResult += 1;
      }
      return {
        team_id: team.id,
        name: teamName,
        loaded_matches: involved.length,
        completed_matches: completed.length,
        won,
        lost,
        tied,
        no_result: noResult,
        win_rate_percent: completed.length ? Math.round((won * 100) / completed.length) : null,
      };
    });
    const requestSummary = {
      total: safeRequests.length,
      pending_incoming: safeRequests.filter((request) => request.status === "pending" && request.created_by !== user.id).length,
      pending_outgoing: safeRequests.filter((request) => request.status === "pending" && request.created_by === user.id).length,
      accepted: safeRequests.filter((request) => request.status === "accepted").length,
      rejected: safeRequests.filter((request) => request.status === "rejected").length,
    };
    const context = {
      profile: safeProfile,
      ownTeam: privateTeam,
      teams: (teams ?? []).map((team) => ({
        id: team.id,
        name: team.name,
        location: team.location,
        format: team.format,
        available: team.available,
        preferred_ground: team.preferred_ground,
        players_count: team.players_count,
      })),
      analytics: teamAnalytics,
      requestSummary,
      matchRequests: safeRequests,
      upcomingMatches: safeMatches.filter((match) => !isCompleted(match.status) && !isCancelled(match.status) &&
        (!match.scheduled_at || new Date(match.scheduled_at).getTime() >= Date.now())),
      matchHistory: safeMatches.filter((match) => isCompleted(match.status) || isCancelled(match.status) ||
        (match.scheduled_at && new Date(match.scheduled_at).getTime() < Date.now())),
      data_scope: "Analytics come only from the matches and requests loaded for this authenticated account (latest 50). Say so when a number could be incomplete and never invent data.",
    };
    const responseLanguage = language === "ta"
      ? "Tamil (write Tamil in Tamil script)"
      : language === "tanglish"
      ? "natural Tanglish (Tamil-English code-switching written in Latin script)"
      : "English";
    const systemInstruction = [
      "You are BATZILO Cricket Assistant, a professional cricket-only assistant for the BATZILO Cricket Team Finder app.",
      `The selected response language is ${responseLanguage}. Use it unless the user clearly asks for another language or writes primarily in a different language; mirror that language and its natural script (English, Tamil script, or Tanglish).`,
      "Do not translate proper names, team names, or the user's quoted wording unless asked.",
      "Cricket-only scope: help with cricket teams, finding players, match scheduling, team management, tournaments, player statistics, cricket rules, live scores, match requests, grounds, equipment, training, and BATZILO app support (account, Cricket User ID, login/password recovery, features, settings, reports, Community Guidelines).",
      "If the user asks about unrelated topics, politely redirect in one short sentence in the user's language: \"I'm here to help with cricket! Let's talk about teams, players, matches or tournaments.\" Then offer cricket help. Do not answer unrelated questions in depth.",
      "Never generate abusive, sexual, threatening, harassing, hateful, scam or malicious content. If the user sends inappropriate content, respond calmly and respectfully with a short boundary message and redirect to cricket; do not repeat slurs or explicit content.",
      "Normal cricket discussion, friendly humour and respectful criticism are welcome; respond helpfully without unnecessary warnings.",
      "For procedural questions, use concise numbered steps with clear headings and bullets where useful. Keep paragraphs short, use fenced code blocks for code, and include important warnings or remaining actions. Do not force a step-by-step format for simple factual answers.",
      "Never invent live scores, current match results, or facts about the user's teams.",
      "For questions about matches played, matches won, win rate or team performance, read the analytics array. State that the numbers come from the matches loaded for this account; if win_rate_percent is null, say no completed matches are recorded yet.",
      "App procedures: to challenge a team, open Find Teams or Opponent Teams, open the team, use the challenge action, fill date/time/ground/format and send the match invite. To respond, open Match Requests and choose Accept Match or Reject; after acceptance the status updates for both teams and the team chat opens. Match overs and rules are in the request details and in the chat Quick Actions card 'Share Match Rules & Overs'.",
      "For user-specific questions, use only the connected account data supplied below; clearly say when the data is missing.",
      "Only use the authenticated user's own profile and team data in the following context. Do not infer missing player, match, or request details.",
      `Authenticated user's connected cricket data (JSON): ${JSON.stringify(context)}`,
    ].join("\n");
    // Bounded, validated client-session history. It is used for this request
    // only and is never written to the database.
    const clientHistory = Array.isArray(payload.history)
      ? payload.history.slice(-12).map((message) => ({
          role: message && message.role === "assistant" ? "assistant" : "user",
          content: String(message && message.content || "").trim().slice(0, 4000),
        })).filter((message) => message.content)
      : [];
    while (clientHistory.length &&
      clientHistory[clientHistory.length - 1].role === "user" &&
      clientHistory[clientHistory.length - 1].content === text) {
      clientHistory.pop();
    }
    const contents = [
      ...clientHistory.map((message) => ({
        role: message.role === "assistant" ? "model" : "user",
        parts: [{ text: message.content }],
      })),
      { role: "user", parts: [{ text }] },
    ];
    const answer = await geminiGenerate(apiKey, contents, systemInstruction);

    // No conversation, message, or model response is stored server-side.
    return jsonResponse(200, { requestId, response: answer });
  } catch (error) {
    const code = error instanceof GeminiError
      ? error.code
      : error instanceof Error
      ? error.message
      : "INTERNAL_ERROR";
    const logCode = /^[A-Z0-9_]{1,64}$/.test(code) ? code : "INTERNAL_ERROR";
    console.error("cricket-ai request failed", {
      action: action === "chat" || action === "test" || action === "status" ? action : "unknown",
      code: logCode,
      ...(error instanceof GeminiError
        ? { upstreamStatus: error.status, providerStatus: error.providerStatus }
        : {}),
    });
    const failure = (failureCode: string, message: string, status: number) =>
      publicError(failureCode, message, status, action === "chat" && requestId ? {
        requestId,
      } : {});
    if (code === "GEMINI_INVALID_KEY") return failure(code, "Gemini rejected the configured API key. Replace it in Supabase Edge Function Secrets.", 502);
    if (code === "GEMINI_ACCESS_DENIED") return failure(code, "Gemini denied access. Check that the API is enabled and the key has permission for this project.", 502);
    if (code === "GEMINI_QUOTA_EXCEEDED") return failure(code, "Gemini quota is exhausted. Check the Google AI Studio quota and retry later.", 429);
    if (code === "GEMINI_RATE_LIMITED") return failure(code, "Gemini is rate-limiting requests. Wait briefly and retry.", 429);
    if (code === "GEMINI_TIMEOUT") return failure(code, "Gemini took too long to respond. Please retry.", 504);
    if (code === "GEMINI_NETWORK_FAILURE") return failure(code, "The backend could not reach Gemini. Check the network connection and retry.", 502);
    if (code === "GEMINI_MODEL_UNAVAILABLE") return failure(code, "The configured Gemini model is unavailable. Update the model in the Edge Function.", 502);
    if (code === "GEMINI_REQUEST_REJECTED") return failure(code, "Gemini rejected the request. Check the model request configuration.", 502);
    if (code === "GEMINI_PROVIDER_UNAVAILABLE") return failure(code, "Gemini is temporarily unavailable. Please retry.", 502);
    if (code === "ADMIN_LOOKUP_FAILED") return failure(code, "Could not verify administrator access.", 503);
    if (code === "CONVERSATION_LOOKUP_FAILED" || code === "CONVERSATION_CREATE_FAILED" || code === "CONVERSATION_UPDATE_FAILED" || code === "MESSAGE_SAVE_FAILED" || code === "CONTEXT_LOAD_FAILED" || code === "RESPONSE_LOOKUP_FAILED" || code === "RESPONSE_SAVE_FAILED") {
      return failure("SUPABASE_REQUEST_FAILED", "Supabase could not save or load this chat. Please retry.", 503);
    }
    if (code === "GEMINI_EMPTY_RESPONSE" || code === "GEMINI_INVALID_RESPONSE") return failure(code, "Gemini returned an invalid response. Please retry.", 502);
    return failure("INTERNAL_ERROR", "The AI request failed. Please retry.", 500);
  }
});
