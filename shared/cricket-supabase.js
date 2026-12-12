(function () {
  if (window.CricSupabaseIntegration) return;

  const config = window.CRIC_SUPABASE_CONFIG;
  if (!config || !window.supabase) {
    console.error("Supabase client or public configuration is unavailable.");
    return;
  }

  const client = window.CRIC_SUPABASE_CLIENT || window.supabase.createClient(config.url, config.publishableKey, {
    auth: { persistSession: true, autoRefreshToken: true, detectSessionInUrl: true },
  });
  window.CRIC_SUPABASE_CLIENT = client;
  let modal;
  let authMode = "signin";

  function ensureModal() {
    if (modal) return modal;
    modal = document.createElement("div");
    modal.id = "cric-auth-modal";
    modal.className = "hidden fixed inset-0 z-[100] bg-slate-950/50 backdrop-blur-sm items-center justify-center p-4";
    modal.innerHTML = `
      <section role="dialog" aria-modal="true" aria-labelledby="cric-auth-title" class="w-full max-w-md rounded-2xl bg-white p-6 shadow-2xl">
        <div class="flex items-start justify-between gap-4">
          <div>
            <h2 id="cric-auth-title" class="text-xl font-bold text-slate-900">Sign in to BATZILO</h2>
            <p data-auth-description class="mt-1 text-sm text-slate-600">Use the same account on BATZILO and Cricket AI Assistant.</p>
          </div>
          <button type="button" data-auth-close aria-label="Close sign in" class="inline-flex h-10 w-10 items-center justify-center rounded-full text-lg text-slate-500 hover:bg-slate-100">×</button>
        </div>
        <form data-auth-form class="mt-5 flex flex-col gap-3">
          <label for="cric-auth-email" class="text-sm font-semibold text-slate-700">Email address</label>
          <input id="cric-auth-email" type="email" required autocomplete="email" class="rounded-xl border border-slate-300 px-4 py-3 text-slate-900 focus:border-[#526F96] focus:outline-none focus:ring-2 focus:ring-[#C6D8EB]" placeholder="you@example.com">
          <label data-auth-phone-field class="hidden text-sm font-semibold text-slate-700" for="cric-auth-phone">Phone number</label>
          <input data-auth-phone-field id="cric-auth-phone" type="tel" autocomplete="tel" class="hidden rounded-xl border border-slate-300 px-4 py-3 text-slate-900 focus:border-[#526F96] focus:outline-none focus:ring-2 focus:ring-[#C6D8EB]" placeholder="Phone number with country code">
          <label for="cric-auth-password" class="text-sm font-semibold text-slate-700">Password</label>
          <div class="relative">
            <input id="cric-auth-password" type="password" required autocomplete="current-password" class="w-full rounded-xl border border-slate-300 px-4 py-3 pr-12 text-slate-900 focus:border-[#526F96] focus:outline-none focus:ring-2 focus:ring-[#C6D8EB]" placeholder="At least 8 characters">
            <button type="button" data-password-toggle data-password-target="cric-auth-password" aria-label="Show password" aria-pressed="false" class="absolute inset-y-0 right-2 inline-flex w-9 items-center justify-center rounded-full text-slate-500 hover:bg-slate-100 hover:text-[#211832]">
              <span class="material-symbols-outlined" aria-hidden="true">visibility</span>
            </button>
          </div>
          <label data-auth-confirm-field class="hidden text-sm font-semibold text-slate-700" for="cric-auth-confirm-password">Confirm password</label>
          <div data-auth-confirm-field class="relative hidden">
            <input id="cric-auth-confirm-password" type="password" autocomplete="new-password" class="w-full rounded-xl border border-slate-300 px-4 py-3 pr-12 text-slate-900 focus:border-[#526F96] focus:outline-none focus:ring-2 focus:ring-[#C6D8EB]" placeholder="Re-enter your password">
            <button type="button" data-password-toggle data-password-target="cric-auth-confirm-password" aria-label="Show confirm password" aria-pressed="false" class="absolute inset-y-0 right-2 inline-flex w-9 items-center justify-center rounded-full text-slate-500 hover:bg-slate-100 hover:text-[#211832]">
              <span class="material-symbols-outlined" aria-hidden="true">visibility</span>
            </button>
          </div>
          <button data-auth-submit type="submit" class="rounded-xl bg-[#3F5F86] px-4 py-3 font-semibold text-white hover:bg-[#526F96]">Sign in</button>
          <button data-auth-toggle type="button" class="text-sm font-semibold text-[#3F5F86] hover:underline">Create an account</button>
          <button data-auth-magic type="button" class="text-sm text-slate-600 hover:underline">Email me a sign-in link instead</button>
          <p data-auth-message role="status" aria-live="polite" class="min-h-5 text-sm text-slate-600"></p>
        </form>
      </section>`;
    document.body.appendChild(modal);
    modal.querySelector("[data-auth-close]").addEventListener("click", closeAuth);
    modal.addEventListener("click", (event) => {
      if (event.target === modal) closeAuth();
    });
    modal.querySelector("[data-auth-form]").addEventListener("submit", submitAuthForm);
    modal.querySelectorAll("[data-password-toggle]").forEach((toggle) => {
      toggle.addEventListener("click", () => {
        const input = modal.querySelector(`#${toggle.dataset.passwordTarget}`);
        const visible = input.type === "password";
        input.type = visible ? "text" : "password";
        toggle.setAttribute("aria-pressed", String(visible));
        const confirmPassword = toggle.dataset.passwordTarget === "cric-auth-confirm-password";
        toggle.setAttribute("aria-label", confirmPassword
          ? (visible ? "Hide confirm password" : "Show confirm password")
          : (visible ? "Hide password" : "Show password"));
        toggle.querySelector(".material-symbols-outlined").textContent = visible ? "visibility_off" : "visibility";
      });
    });
    modal.querySelector("[data-auth-toggle]").addEventListener("click", () => {
      setAuthMode(authMode === "signin" ? "signup" : "signin");
    });
    modal.querySelector("[data-auth-magic]").addEventListener("click", sendSignInLink);
    return modal;
  }

  function setAuthMode(mode) {
    authMode = mode;
    const root = ensureModal();
    const signup = mode === "signup";
    root.querySelector("#cric-auth-title").textContent = signup ? "Create your BATZILO account" : "Sign in to BATZILO";
    root.querySelector("[data-auth-description]").textContent = signup
      ? "Your account works across BATZILO and Cricket AI Assistant."
      : "Use the same account on BATZILO and Cricket AI Assistant.";
    root.querySelector("#cric-auth-password").autocomplete = signup ? "new-password" : "current-password";
    root.querySelector("#cric-auth-password").minLength = signup ? 8 : 1;
    root.querySelectorAll("[data-password-toggle]").forEach((toggle) => {
      const input = root.querySelector(`#${toggle.dataset.passwordTarget}`);
      input.type = "password";
      toggle.setAttribute("aria-pressed", "false");
      toggle.setAttribute("aria-label", toggle.dataset.passwordTarget === "cric-auth-password" ? "Show password" : "Show confirm password");
      toggle.querySelector(".material-symbols-outlined").textContent = "visibility";
    });
    root.querySelector("#cric-auth-phone").required = signup;
    root.querySelector("#cric-auth-confirm-password").required = signup;
    root.querySelectorAll("[data-auth-phone-field], [data-auth-confirm-field]").forEach((field) => {
      field.classList.toggle("hidden", !signup);
    });
    root.querySelector("[data-auth-submit]").textContent = signup ? "Create account" : "Sign in";
    root.querySelector("[data-auth-toggle]").textContent = signup ? "Already have an account? Sign in" : "Create an account";
    root.querySelector("[data-auth-magic]").classList.toggle("hidden", signup);
    root.querySelector("[data-auth-message]").textContent = "";
  }

  function openAuth(message) {
    const root = ensureModal();
    setAuthMode(authMode);
    root.classList.remove("hidden");
    root.classList.add("flex");
    const status = root.querySelector("[data-auth-message]");
    status.textContent = message || (window.location.protocol === "file:"
      ? "Shared sign-in requires both pages to be served from the same HTTP origin. Run py -m http.server 8000 from the project folder."
      : "");
    root.querySelector("#cric-auth-email").focus();
  }

  function closeAuth() {
    if (!modal) return;
    modal.classList.add("hidden");
    modal.classList.remove("flex");
  }

  async function submitAuthForm(event) {
    event.preventDefault();
    const root = ensureModal();
    const email = root.querySelector("#cric-auth-email").value.trim();
    const password = root.querySelector("#cric-auth-password").value;
    const phone = root.querySelector("#cric-auth-phone").value.trim();
    const confirmation = root.querySelector("#cric-auth-confirm-password").value;
    const status = root.querySelector("[data-auth-message]");
    const button = root.querySelector("[data-auth-submit]");
    if (window.location.protocol === "file:") {
      status.textContent = "Open both pages from the same HTTP origin first. From the project folder, run py -m http.server 8000.";
      return;
    }
    if (authMode === "signup") {
      const phoneDigits = phone.replace(/\D/g, "");
      if (password.length < 8) {
        status.textContent = "Use a password with at least 8 characters.";
        return;
      }
      if (password !== confirmation) {
        status.textContent = "The passwords do not match.";
        root.querySelector("#cric-auth-confirm-password").focus();
        return;
      }
      if (phoneDigits.length < 8 || phoneDigits.length > 15) {
        status.textContent = "Enter a valid phone number with 8 to 15 digits.";
        root.querySelector("#cric-auth-phone").focus();
        return;
      }
    }
    button.disabled = true;
    status.textContent = authMode === "signup" ? "Creating your account…" : "Signing in…";
    try {
      if (authMode === "signup") {
        const { data, error } = await client.auth.signUp({
          email,
          password,
          options: {
            emailRedirectTo: window.location.href.split("#")[0],
            data: { phone },
          },
        });
        if (error) throw error;
        status.textContent = data.session
          ? "Account created and signed in."
          : "Account created. Check your email to confirm the address, then sign in.";
      } else {
        const { error } = await client.auth.signInWithPassword({ email, password });
        if (error) throw error;
        status.textContent = "Signed in.";
      }
    } catch (error) {
      status.textContent = error.message || "Authentication failed. Check your details and retry.";
    } finally {
      button.disabled = false;
    }
  }

  async function sendSignInLink() {
    const root = ensureModal();
    const email = root.querySelector("#cric-auth-email").value.trim();
    const status = root.querySelector("[data-auth-message]");
    const button = root.querySelector("[data-auth-magic]");
    if (window.location.protocol === "file:") {
      status.textContent = "Open both pages from the same HTTP origin first. From the project folder, run py -m http.server 8000.";
      return;
    }
    if (!email) {
      status.textContent = "Enter your email address first.";
      root.querySelector("#cric-auth-email").focus();
      return;
    }
    button.disabled = true;
    status.textContent = "Sending sign-in link…";
    try {
      const { error } = await client.auth.signInWithOtp({
        email,
        options: { emailRedirectTo: window.location.href.split("#")[0] },
      });
      if (error) throw error;
      status.textContent = "Check your inbox for the sign-in link.";
    } catch (error) {
      status.textContent = error.message || "Could not send the sign-in link. Check Supabase Auth settings and retry.";
    } finally {
      button.disabled = false;
    }
  }

  async function getSession() {
    const { data, error } = await client.auth.getSession();
    if (error) throw error;
    return data.session;
  }

  async function requireUser() {
    try {
      const session = await getSession();
      if (session && session.user) return session.user;
    } catch (error) {
      console.error("Could not read the Supabase session.", error);
    }
    openAuth("Sign in before starting an AI conversation.");
    return null;
  }

  async function invoke(action, body) {
    const { data, error } = await client.functions.invoke("cricket-ai", {
      body: Object.assign({ action: action }, body || {}),
    });
    if (error) {
      let payload = null;
      if (error.context && typeof error.context.json === "function") {
        try { payload = await error.context.json(); } catch (_) {}
      }
      const details = payload && payload.error;
      const failure = new Error(details && details.message ? details.message : error.message);
      failure.code = details && details.code ? details.code : "EDGE_FUNCTION_ERROR";
      if (details && details.conversationId) failure.conversationId = details.conversationId;
      throw failure;
    }
    if (data && data.error) {
      const failure = new Error(data.error.message || "The request failed.");
      failure.code = data.error.code || "REQUEST_FAILED";
      if (data.error.conversationId) failure.conversationId = data.error.conversationId;
      throw failure;
    }
    return data;
  }

  function safeStamp(value) {
    return new Date(value).toLocaleString([], { month: "short", day: "numeric", hour: "numeric", minute: "2-digit" });
  }

  async function refreshHistory() {
    const user = await requireUser();
    if (!user) return [];
    const { data: conversations, error: conversationError } = await client
      .from("ai_conversations")
      .select("id, title, created_at, updated_at")
      .eq("user_id", user.id)
      .order("updated_at", { ascending: false })
      .limit(50);
    if (conversationError) throw conversationError;
    const ids = (conversations || []).map((conversation) => conversation.id);
    let messages = [];
    if (ids.length) {
      const result = await client
        .from("ai_messages")
        .select("conversation_id, role, content, created_at")
        .in("conversation_id", ids)
        .eq("user_id", user.id)
        .order("created_at", { ascending: true })
        .limit(1000);
      if (result.error) throw result.error;
      messages = result.data || [];
    }
    const history = (conversations || []).map((conversation) => ({
      id: conversation.id,
      title: conversation.title,
      updatedAt: conversation.updated_at,
      messages: messages
        .filter((message) => message.conversation_id === conversation.id)
        .map((message) => ({ role: message.role === "assistant" ? "ai" : "user", text: message.content, stamp: safeStamp(message.created_at) })),
    }));
    window.dispatchEvent(new CustomEvent("cric-ai-history-loaded", { detail: history }));
    return history;
  }

  async function getAdminStatus() {
    const user = await requireUser();
    if (!user) return null;
    return invoke("status");
  }

  async function testGemini() {
    const status = await invoke("test");
    return status;
  }

  async function checkSupabase() {
    const user = await requireUser();
    if (!user) return false;
    const { data: profile, error } = await client.from("profiles").select("id").eq("id", user.id).maybeSingle();
    if (error) throw error;
    if (profile) return true;

    const { error: insertError } = await client.from("profiles").insert({
      id: user.id,
      email: user.email || null,
      display_name: user.user_metadata && user.user_metadata.display_name
        ? String(user.user_metadata.display_name)
        : "",
    });
    if (insertError && insertError.code !== "23505") throw insertError;

    const { data: verifiedProfile, error: verifyError } = await client
      .from("profiles")
      .select("id")
      .eq("id", user.id)
      .maybeSingle();
    if (verifyError) throw verifyError;
    if (!verifiedProfile) throw new Error("Could not create or load your Supabase profile.");
    return true;
  }

  async function loadCricketProfile() {
    const user = await requireUser();
    if (!user) return null;

    let { data: profile, error } = await client
      .from("profiles")
      .select("id, email, display_name, phone, role, gender, age, experience, bio, preferences, app_state")
      .eq("id", user.id)
      .maybeSingle();
    if (error) throw error;

    if (!profile) {
      const { error: insertError } = await client.from("profiles").insert({
        id: user.id,
        email: user.email || null,
        display_name: String(user.user_metadata?.display_name || ""),
      });
      if (insertError && insertError.code !== "23505") throw insertError;

      const result = await client
        .from("profiles")
        .select("id, email, display_name, phone, role, gender, age, experience, bio, preferences, app_state")
        .eq("id", user.id)
        .maybeSingle();
      if (result.error) throw result.error;
      profile = result.data;
    }

    if (!profile) throw new Error("Your BATZILO profile could not be loaded.");
    return { user, profile };
  }

  async function saveCricketState(appState, expectedUserId) {
    const user = await requireUser();
    if (!user) return false;
    if (expectedUserId && user.id !== expectedUserId) {
      throw new Error("The signed-in account changed before these changes could be saved.");
    }
    const { data, error } = await client
      .from("profiles")
      .update({ app_state: appState, updated_at: new Date().toISOString() })
      .eq("id", user.id)
      .select("id")
      .maybeSingle();
    if (error) throw error;
    if (!data) throw new Error("Your BATZILO state was not saved.");
    return true;
  }

  async function saveCricketProfile(profile, preferences, expectedUserId) {
    const user = await requireUser();
    if (!user) return false;
    if (expectedUserId && user.id !== expectedUserId) {
      throw new Error("The signed-in account changed before these profile changes could be saved.");
    }
    // Merge rather than replace: a profile save must not silently discard
    // saved theme, accessibility or other preferences the caller omitted.
    const prefsResult = await client
      .from("profiles")
      .select("preferences")
      .eq("id", user.id)
      .maybeSingle();
    if (prefsResult.error) throw prefsResult.error;
    const currentPreferences = prefsResult.data && prefsResult.data.preferences && typeof prefsResult.data.preferences === "object"
      ? prefsResult.data.preferences
      : {};
    const mergedPreferences = Object.assign({}, currentPreferences, preferences || {});
    const optionalAge = (value) => {
      if (value === null || value === undefined || value === "") return null;
      const age = Number(value);
      if (!Number.isInteger(age) || age < 1 || age > 120) {
        throw new Error("Age values must be whole numbers from 1 to 120.");
      }
      return age;
    };
    const age = optionalAge(profile.age);
    const { data, error } = await client
      .from("profiles")
      .update({
        display_name: String(profile.display_name || "").trim(),
        phone: String(profile.phone || "").trim(),
        role: String(profile.role || "").trim(),
        gender: String(profile.gender || "").trim(),
        age,
        experience: String(profile.experience || "").trim(),
        bio: String(profile.bio || "").trim(),
        preferences: mergedPreferences,
        updated_at: new Date().toISOString(),
      })
      .eq("id", user.id)
      .select("id")
      .maybeSingle();
    if (error) throw error;
    if (!data) throw new Error("Your profile changes were not saved.");
    return true;
  }

  async function updateAccountEmail(email, expectedUserId) {
    const user = await requireUser();
    if (!user) throw new Error("Sign in before updating your email address.");
    if (expectedUserId && user.id !== expectedUserId) {
      throw new Error("The signed-in account changed before the email update.");
    }
    const requestedEmail = String(email || "").trim().toLowerCase();
    const { data, error } = await client.auth.updateUser({ email: requestedEmail });
    if (error) throw error;
    const currentEmail = String(data.user?.email || user.email || "");
    return {
      currentEmail,
      confirmationPending: currentEmail.toLowerCase() !== requestedEmail,
    };
  }

  window.CricSupabaseIntegration = {
    client,
    requireUser,
    getSession,
    openAuth,
    invoke,
    refreshHistory,
    getAdminStatus,
    testGemini,
    checkSupabase,
    loadCricketProfile,
    saveCricketState,
    saveCricketProfile,
    updateAccountEmail,
    async updatePreferences(preferences, expectedUserId) {
      const loaded = await loadCricketProfile();
      if (!loaded) return false;
      if (expectedUserId && loaded.user.id !== expectedUserId) {
        throw new Error("The signed-in account changed before these preferences could be saved.");
      }
      const current = loaded.profile.preferences && typeof loaded.profile.preferences === "object"
        ? loaded.profile.preferences
        : {};
      const { data, error } = await client
        .from("profiles")
        .update({
          preferences: Object.assign({}, current, preferences || {}),
          updated_at: new Date().toISOString(),
        })
        .eq("id", loaded.user.id)
        .select("id")
        .maybeSingle();
      if (error) throw error;
      if (!data) throw new Error("Your preferences were not saved.");
      return true;
    },
    async sendMessage(text, conversationId, requestId, language) {
      const user = await requireUser();
      if (!user) return null;
      const loaded = await loadCricketProfile();
      const preferences = loaded?.profile?.preferences || {};
      // Server-side moderation BEFORE any content is forwarded to Gemini.
      const moderationRequestId = requestId ||
        (window.crypto && typeof window.crypto.randomUUID === "function" ? window.crypto.randomUUID() : null);
      const moderation = await client.rpc("moderate_chat_content", {
        p_text: String(text || ""),
        p_client_id: moderationRequestId,
        p_context: "ai",
        p_conversation_id: conversationId || null,
      });
      if (moderation.error) {
        const message = moderation.error.message || "";
        if (/ACCOUNT_SUSPENDED/.test(message)) {
          const failure = new Error("Your account is temporarily suspended.");
          failure.code = "ACCOUNT_SUSPENDED";
          throw failure;
        }
        const failure = new Error("Content safety checks are unavailable. Please retry.");
        failure.code = "MODERATION_UNAVAILABLE";
        throw failure;   // fail closed; never forward unchecked content
      }
      const verdict = moderation.data || {};
      if (verdict.allowed !== true) {
        const failure = new Error(verdict.message || "Sensitive or inappropriate content detected. Please follow our community guidelines. Repeated violations may result in temporary account suspension.");
        failure.code = "MODERATION_BLOCKED";
        failure.categories = verdict.flags || [];
        throw failure;
      }
      const result = await invoke("chat", {
        text,
        conversationId: conversationId || null,
        requestId,
        language: language || preferences.language || "en",
      });
      // Safe output validation before anything is rendered.
      const replyText = typeof result?.response === "string" ? result.response : "";
      if (replyText) {
        const outputCheck = await client.rpc("validate_chat_output", { p_text: replyText });
        if (outputCheck.error) {
          const failure = new Error("AI output could not be safety-checked. Please retry.");
          failure.code = "MODERATION_UNAVAILABLE";
          throw failure;   // fail closed
        }
        if (outputCheck.data !== true) {
          return Object.assign({}, result, {
            response: "I can’t provide that response because it isn’t safe or appropriate. I can help with cricket, team formation, match rules, training, bookings or a respectful question instead."
          });
        }
      }
      return result;
    },
    async deleteConversation(conversationId) {
      const user = await requireUser();
      if (!user) return false;
      const { error } = await client
        .from("ai_conversations")
        .delete()
        .eq("id", conversationId)
        .eq("user_id", user.id);
      if (error) throw error;
      return true;
    },
    async signOut() {
      const { error } = await client.auth.signOut();
      if (error) throw error;
      window.dispatchEvent(new CustomEvent("cric-auth-change", { detail: null }));
    },
  };

  client.auth.onAuthStateChange((_event, session) => {
    const user = session && session.user ? session.user : null;
    if (user) closeAuth();
    window.setTimeout(() => {
      window.dispatchEvent(new CustomEvent("cric-auth-change", { detail: user }));
    }, 0);
    if (session && session.user) {
      window.setTimeout(() => {
        refreshHistory().catch((error) => console.error("Could not load saved AI chats.", error));
      }, 0);
    }
  });

  const settingsObserver = new MutationObserver(() => {
    const panel = document.getElementById("gemini-admin-panel");
    if (panel && !panel.dataset.initialized) {
      panel.dataset.initialized = "true";
      initializeAdminPanel(panel);
    }
  });
  settingsObserver.observe(document.body, { childList: true, subtree: true });

  async function initializeAdminPanel(panel) {
    const status = panel.querySelector("[data-gemini-status]");
    const testButton = panel.querySelector("[data-gemini-test]");
    const setup = panel.querySelector("[data-gemini-setup]");
    const supabaseStatus = document.querySelector("[data-supabase-status]");
    if (supabaseStatus) {
      try {
        const connected = await checkSupabase();
        supabaseStatus.textContent = connected ? "Connected — signed-in Supabase session is active." : "Sign in to check Supabase.";
      } catch (error) {
        supabaseStatus.textContent = error.message || "Supabase connection failed. Check project URL and publishable key.";
      }
    }
    try {
      const result = await getAdminStatus();
      if (!result) return;
      if (!result.isAdmin) {
        panel.classList.add("hidden");
        panel.classList.remove("flex");
        return;
      }
      panel.classList.remove("hidden");
      panel.classList.add("flex");
      status.textContent = result.configured ? "Gemini API key is configured; test required." : "Not connected — GEMINI_API_KEY is missing from Edge Function Secrets.";
      status.dataset.ready = String(result.configured);
      setup.classList.toggle("hidden", result.configured);
    } catch (error) {
      panel.classList.add("hidden");
      panel.classList.remove("flex");
      console.error("Could not verify Gemini administrator configuration.", error);
    }
    testButton.addEventListener("click", async () => {
      testButton.disabled = true;
      status.textContent = "Testing a real Gemini connection…";
      try {
        await testGemini();
        status.textContent = "Connected — Gemini returned a successful test response.";
        status.dataset.ready = "true";
        setup.classList.add("hidden");
      } catch (error) {
        status.textContent = error.message || "Gemini connection failed. Check configuration and retry.";
        status.dataset.ready = "false";
      } finally {
        testButton.disabled = false;
      }
    }, { once: true });
  }

  window.addEventListener("cric-auth-change", () => {
    const panel = document.getElementById("gemini-admin-panel");
    if (panel) {
      panel.dataset.initialized = "";
      initializeAdminPanel(panel);
    }
    const supabaseStatus = document.querySelector("[data-supabase-status]");
    if (supabaseStatus && !panel) {
      checkSupabase()
        .then(() => { supabaseStatus.textContent = "Connected — signed-in Supabase session is active."; })
        .catch((error) => { supabaseStatus.textContent = error.message || "Supabase connection failed."; });
    }
  });

  getSession()
    .then((session) => {
      const user = session && session.user ? session.user : null;
      window.dispatchEvent(new CustomEvent("cric-auth-change", { detail: user }));
    })
    .catch((error) => {
      console.error("Could not initialize Supabase account status.", error);
      window.dispatchEvent(new CustomEvent("cric-auth-change", { detail: null }));
    });
})();
