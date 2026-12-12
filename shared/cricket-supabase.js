(function () {
  if (window.CricSupabaseIntegration) return;

  const config = window.CRIC_SUPABASE_CONFIG;
  if (!config || !window.supabase) {
    console.error("Supabase client or public configuration is unavailable.");
    return;
  }

  const cricSharedScriptSrc = document.currentScript && document.currentScript.src;
  const brandLogoUrl = cricSharedScriptSrc
    ? new URL("../assets/batzilo-mark.svg", cricSharedScriptSrc).href
    : "../assets/batzilo-mark.svg";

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
    modal.className = "hidden fixed inset-0 z-[100] flex items-start justify-center overflow-y-auto overflow-x-hidden overscroll-contain bg-slate-950/50 backdrop-blur-sm p-4 scroll-smooth";
    modal.innerHTML = `
      <section role="dialog" aria-modal="true" aria-labelledby="cric-auth-title" class="mx-auto my-4 w-full max-w-md shrink-0 rounded-2xl bg-white p-4 shadow-2xl sm:p-6">
        <div class="flex items-start justify-between gap-4">
          <div class="flex min-w-0 items-start gap-3">
            <span class="cric-auth-logo" aria-hidden="true"><img src="${brandLogoUrl}" alt="" width="44" height="44"></span>
            <div class="min-w-0">
            <h2 id="cric-auth-title" class="text-xl font-bold text-slate-900">Sign in to BATZILO</h2>
            <p data-auth-description class="mt-1 text-sm text-slate-600">Use the same account on BATZILO and Cricket AI Assistant.</p>
            </div>
          </div>
          <button type="button" data-auth-close aria-label="Close sign in" class="inline-flex h-10 w-10 items-center justify-center rounded-full text-lg text-slate-500 hover:bg-slate-100">×</button>
        </div>
        <form data-auth-form class="mt-5 flex flex-col gap-3">
          <label id="cric-auth-name-label" data-auth-name-field class="hidden text-sm font-semibold text-slate-700" for="cric-auth-name">Full Name</label>
          <input data-auth-name-field id="cric-auth-name" type="text" autocomplete="name" class="hidden rounded-xl border border-slate-300 px-4 py-3 text-slate-900 focus:border-[#526F96] focus:outline-none focus:ring-2 focus:ring-[#C6D8EB]" placeholder="Full name">
          <label id="cric-auth-email-label" for="cric-auth-email" class="text-sm font-semibold text-slate-700">Email address</label>
          <input id="cric-auth-email" type="email" required autocomplete="email" class="rounded-xl border border-slate-300 px-4 py-3 text-slate-900 focus:border-[#526F96] focus:outline-none focus:ring-2 focus:ring-[#C6D8EB]" placeholder="you@example.com">
          <label data-auth-cricket-user-id-field class="hidden text-sm font-semibold text-slate-700" for="cric-auth-cricket-user-id">Cricket User ID</label>
          <input data-auth-cricket-user-id-field id="cric-auth-cricket-user-id" type="text" autocomplete="username" pattern="[A-Za-z0-9][A-Za-z0-9_.\\-]{2,29}" minlength="3" maxlength="30" class="hidden rounded-xl border border-slate-300 px-4 py-3 text-slate-900 focus:border-[#526F96] focus:outline-none focus:ring-2 focus:ring-[#C6D8EB]" placeholder="Choose your unique Cricket User ID">
          <p id="cric-auth-cricket-user-id-status" data-auth-cricket-user-id-field class="hidden min-h-5 text-xs text-slate-600" role="status" aria-live="polite"></p>
          <button data-auth-cricket-user-id-field type="button" data-auth-check-id class="hidden text-sm font-semibold text-[#3F5F86] hover:underline">Check availability</button>
          <label data-auth-cricket-user-id-field class="hidden text-sm font-semibold text-slate-700" for="cric-auth-cricket-user-id-confirm">Confirm Cricket User ID</label>
          <input data-auth-cricket-user-id-field id="cric-auth-cricket-user-id-confirm" type="text" autocomplete="off" pattern="[A-Za-z0-9][A-Za-z0-9_.\\-]{2,29}" minlength="3" maxlength="30" class="hidden rounded-xl border border-slate-300 px-4 py-3 text-slate-900 focus:border-[#526F96] focus:outline-none focus:ring-2 focus:ring-[#C6D8EB]" placeholder="Re-enter your Cricket User ID">
          <label data-auth-phone-field class="hidden text-sm font-semibold text-slate-700" for="cric-auth-phone">Mobile Number</label>
          <span data-auth-phone-field class="hidden flex items-center">
            <span class="rounded-l-xl border border-r-0 border-slate-300 bg-slate-50 px-3 py-3 text-sm text-slate-600">+91</span>
            <input id="cric-auth-phone" type="tel" autocomplete="tel-national" inputmode="numeric" pattern="[6-9][0-9]{9}" maxlength="10" class="min-w-0 flex-1 rounded-l-none rounded-r-xl border border-slate-300 px-4 py-3 text-slate-900 focus:border-[#526F96] focus:outline-none focus:ring-2 focus:ring-[#C6D8EB]" placeholder="Mobile number">
          </span>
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
          <div data-auth-recovery class="flex flex-wrap justify-center gap-3 pt-1">
            <button data-auth-forgot-password type="button" class="text-sm text-slate-600 hover:underline">Forgot Password</button>
            <button data-auth-forgot-id type="button" class="text-sm text-slate-600 hover:underline">Forgot Cricket User ID</button>
            <button data-auth-support type="button" class="text-sm font-semibold text-[#3F5F86] hover:underline">Customer Support</button>
          </div>
          <p data-auth-message role="status" aria-live="polite" class="min-h-5 text-sm text-slate-600"></p>
        </form>
      </section>`;
    if (!document.getElementById("cric-auth-scroll-styles")) {
      const style = document.createElement("style");
      style.id = "cric-auth-scroll-styles";
      style.textContent = `
        #cric-auth-modal { -webkit-overflow-scrolling: touch; scroll-padding: 24px; }
        #cric-auth-modal > section { height: auto; max-height: none; overflow: visible; }
        .cric-auth-logo,
        .cric-auth-logo img { display:block; width:44px; height:44px; aspect-ratio:1 / 1; }
        .cric-auth-logo { flex:0 0 44px; overflow:hidden; border-radius:50%; background:transparent; }
        .cric-auth-logo img { width:100%; height:100%; border-radius:50%; object-fit:cover; object-position:center; max-width:none; }
        #cric-auth-modal input,
        #cric-auth-modal select,
        #cric-auth-modal textarea,
        #cric-auth-modal button { scroll-margin-top: 24px; scroll-margin-bottom: 80px; max-width: 100%; }
        #cric-auth-modal [data-auth-form] { min-width: 0; }
        #cric-auth-modal { max-width: 100vw; }
      `;
      document.head.appendChild(style);
    }
    // Keep a focused control visible above a mobile on-screen keyboard.
    modal.addEventListener("focusin", (event) => {
      const target = event.target;
      if (!target || !/^(INPUT|SELECT|TEXTAREA)$/.test(target.tagName)) return;
      requestAnimationFrame(() => {
        try { target.scrollIntoView({ block: "center", inline: "nearest", behavior: "smooth" }); } catch (_) { target.scrollIntoView(); }
      });
    });
    document.body.appendChild(modal);
    modal.querySelector("[data-auth-close]").addEventListener("click", closeAuth);
    modal.addEventListener("click", (event) => {
      if (event.target === modal) closeAuth();
    });
    modal.querySelector("[data-auth-form]").addEventListener("submit", submitAuthForm);
    modal.querySelector("[data-auth-check-id]").addEventListener("click", checkCricketUserIdAvailability);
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
    modal.querySelector("[data-auth-forgot-password]").addEventListener("click", sendPasswordRecovery);
    modal.querySelector("[data-auth-forgot-id]").addEventListener("click", recoverCricketUserId);
    modal.querySelector("[data-auth-support]").addEventListener("click", openCricketSupport);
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
    root.querySelectorAll("[data-auth-recovery]").forEach((field) => field.classList.toggle("hidden", signup));
    root.querySelector("[data-auth-message]").textContent = "";
    // Login accepts registered email OR Cricket User ID. Registration uses email.
    const emailInput = root.querySelector("#cric-auth-email");
    const emailLabel = root.querySelector("#cric-auth-email-label");
    emailInput.type = signup ? "email" : "text";
    emailInput.autocomplete = signup ? "email" : "username";
    emailInput.placeholder = signup ? "you@example.com" : "Email address or Cricket User ID";
    if (emailLabel) emailLabel.textContent = signup ? "Email address" : "Email address or Cricket User ID";
    if (emailInput) emailInput.required = true;
    root.querySelector("#cric-auth-name").required = signup;
    root.querySelector("#cric-auth-cricket-user-id").required = signup;
    root.querySelector("#cric-auth-cricket-user-id-confirm").required = signup;
    root.querySelectorAll("[data-auth-name-field], [data-auth-cricket-user-id-field]").forEach((field) => {
      field.classList.toggle("hidden", !signup);
    });
  }

  function openAuth(message) {
    const root = ensureModal();
    setAuthMode(authMode);
    root.classList.remove("hidden");
    root.classList.add("flex");
    root.scrollTop = 0;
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

  const CRICKET_USER_ID_PATTERN = /^[A-Za-z0-9][A-Za-z0-9_.-]{2,29}$/;
  let cricketIdCheckTimer = null;

  function setCricketIdStatus(message, kind) {
    const status = document.getElementById("cric-auth-cricket-user-id-status");
    if (!status) return;
    status.textContent = message || "";
    status.style.color = kind === "ok" ? "#50B9A5" : kind === "error" ? "#FF8293" : "#F0F4FA";
  }

  async function checkCricketUserIdAvailability() {
    const root = ensureModal();
    const input = root.querySelector("#cric-auth-cricket-user-id");
    const raw = input.value.trim();
    if (!CRICKET_USER_ID_PATTERN.test(raw)) {
      setCricketIdStatus("Use 3–30 letters, numbers, dot, dash or underscore.", "error");
      return false;
    }
    setCricketIdStatus("Checking availability…");
    try {
      const { data, error } = await client.rpc("is_cricket_user_id_available", { p_cricket_user_id: raw });
      if (error) throw error;
      if (data) setCricketIdStatus("Cricket User ID is available.", "ok");
      else setCricketIdStatus("Cricket User ID is already taken.", "error");
      return Boolean(data);
    } catch (error) {
      setCricketIdStatus("Could not check availability. Final check happens when you create your account.", "error");
      return null;   // let the backend enforce uniqueness; don't block a legitimate user on a read error
    }
  }
  async function sendPasswordRecovery() {
    const root = ensureModal();
    const status = root.querySelector("[data-auth-message]");
    let email = root.querySelector("#cric-auth-email").value.trim();
    if (!email.includes("@")) email = (window.prompt("Enter your registered email address") || "").trim();
    if (!email) return;
    try {
      const { error } = await client.auth.resetPasswordForEmail(email, {
        redirectTo: window.location.href.split("#")[0],
      });
      if (error) throw error;
      // Always use neutral wording; do not reveal whether an account exists.
      status.textContent = "If a matching account exists, password reset instructions will be sent.";
    } catch (error) { status.textContent = "Could not send reset instructions. Please retry or contact support."; }
  }

  async function recoverCricketUserId() {
    const root = ensureModal();
    const status = root.querySelector("[data-auth-message]");
    let email = root.querySelector("#cric-auth-email").value.trim();
    if (!email.includes("@")) email = (window.prompt("Enter your registered email address") || "").trim();
    if (!email) return;
    try {
      await client.functions.invoke("cricket-user-id-recovery", { body: { email } });
      status.textContent = "If a verified matching account exists, instructions will be sent to its registered email.";
    } catch (error) { status.textContent = "If a verified matching account exists, instructions will be sent to its registered email."; }
  }

  function openCricketSupport() {
    const prompt = "How can I help you create your Cricket FindTeam account or Cricket User ID?";
    closeAuth();
    if (typeof window.openCricketSupport === "function") { window.openCricketSupport(prompt); return; }
    if (typeof window.toggleAiChatPanel === "function") {
      window.toggleAiChatPanel(true);
      requestAnimationFrame(() => {
        const frame = document.getElementById("ctc-ai-frame");
        try {
          const input = frame && frame.contentDocument && frame.contentDocument.getElementById("wg-input");
          if (input) { input.value = prompt; input.focus(); }
        } catch (e) {}
      });
      return;
    }
    window.location.href = "../cricket_ai_white_green/code.html?prompt=How%20can%20I%20help%20you%20create%20your%20Cricket%20FindTeam%20account%20or%20Cricket%20User%20ID%3F";
  }
  async function withAuthTimeout(promise, timeoutMs = 20000) {
    let timer = null;
    const timeout = new Promise((resolve, reject) => {
      timer = setTimeout(() => reject(new Error("AUTH_TIMEOUT")), timeoutMs);
    });
    try { return await Promise.race([promise, timeout]); }
    finally { clearTimeout(timer); }
  }

  let authSubmitting = false;
  async function submitAuthForm(event) {
    // Always prevent the native GET submission, including on duplicate
    // submits while one is already in flight.
    event.preventDefault();
    if (authSubmitting) return;
    const root = ensureModal();
    const submitButton = root.querySelector("[data-auth-submit]");
    authSubmitting = true;
    if (submitButton) submitButton.disabled = true;
    try {
      await submitAuthFormInternal(event);
    } finally {
      authSubmitting = false;
      if (submitButton) submitButton.disabled = false;
    }
  }

  async function submitAuthFormInternal(event) {
    event.preventDefault();
    const root = ensureModal();
    const identifier = root.querySelector("#cric-auth-email").value.trim();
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
      const fullName = root.querySelector("#cric-auth-name").value.trim();
      const cricketUserId = root.querySelector("#cric-auth-cricket-user-id").value.trim();
      const confirmCricketUserId = root.querySelector("#cric-auth-cricket-user-id-confirm").value.trim();
      let phoneDigits = phone.replace(/\D/g, "");
      if (phoneDigits.length === 12 && phoneDigits.startsWith("91")) phoneDigits = phoneDigits.slice(2);
      if (phoneDigits.length === 11 && phoneDigits.startsWith("0")) phoneDigits = phoneDigits.slice(1);
      if (!fullName) { status.textContent = "Enter your full name."; root.querySelector("#cric-auth-name").focus(); return; }
      if (!identifier || !/^[^\s@]+@[^\s@]+\.[^\s@]+$/.test(identifier)) { status.textContent = "Enter a valid email address."; return; }
      if (!CRICKET_USER_ID_PATTERN.test(cricketUserId)) {
        status.textContent = "Cricket User ID: use 3–30 letters, numbers, dot, dash or underscore.";
        root.querySelector("#cric-auth-cricket-user-id").focus(); return;
      }
      if (cricketUserId !== confirmCricketUserId) { status.textContent = "Cricket User IDs do not match."; return; }
      if (password.length < 8) { status.textContent = "Use a password with at least 8 characters."; return; }
      if (password !== confirmation) { status.textContent = "The passwords do not match."; return; }
      if (!/^[6-9]\d{9}$/.test(phoneDigits)) {
        status.textContent = "Enter a valid 10-digit Indian mobile number. The +91 country code is already added.";
        root.querySelector("#cric-auth-phone").focus(); return;
      }
      const available = await checkCricketUserIdAvailability();
      if (available === false) { status.textContent = "That Cricket User ID is already taken. Choose another."; return; }
      button.disabled = true;
      status.textContent = "Creating your account…";
      try {
        const { data, error } = await withAuthTimeout(client.auth.signUp({
          email: identifier,
          password,
          options: {
            emailRedirectTo: window.location.href.split("#")[0],
            data: { phone: "+91" + phoneDigits, cricket_user_id: cricketUserId, display_name: fullName },
          },
        }));
        if (error) throw error;
        status.textContent = data.session
          ? "Account created and signed in."
          : "Account created. Check your email to confirm the address, then sign in.";
      } catch (error) {
        const rawMessage = String(error?.message || "");
        if (rawMessage === "AUTH_TIMEOUT") {
          status.textContent = "Account creation timed out. Check your connection and try again. If this email is already registered, sign in instead.";
        } else if (/already.*registered|already exists|user.*exists/i.test(rawMessage)) {
          status.textContent = "An account with this email already exists. Sign in instead.";
        } else if (/database error/i.test(rawMessage)) {
          status.textContent = "We could not finish creating your profile. Your Cricket User ID may have just been taken — please retry, or choose a different Cricket User ID.";
        } else if (/failed to fetch|network/i.test(rawMessage)) {
          status.textContent = "Connection problem creating your account. Check your connection and try again.";
        } else {
          status.textContent = rawMessage || "Authentication failed. Check your details and retry.";
        }
      } finally { button.disabled = false; }
      return;
    }

    button.disabled = true;
    status.textContent = "Signing in…";
    try {
      if (identifier.includes("@")) {
        const { error } = await withAuthTimeout(client.auth.signInWithPassword({ email: identifier, password }));
        if (error) throw error;
      } else {
        // Server-side secure Cricket User ID lookup + password verification.
        // The endpoint returns session tokens only; it never returns private email.
        const result = await withAuthTimeout(client.functions.invoke("cricket-user-id-login", {
          body: { cricket_user_id: identifier, password },
        }), 60000);
        if (result.error) {
          const statusCode = result.error.context?.status;
          const errorText = String(result.error.message || "");
          if (statusCode === 401) throw new Error("Invalid Cricket User ID or password.");
          const unavailable = new Error("ID_LOGIN_UNAVAILABLE");
          unavailable.causeMessage = errorText;
          throw unavailable;
        }
        const payload = result.data || {};
        if (payload.error) throw new Error(payload.error.message || "Invalid Cricket User ID or password.");
        const session = payload.session || payload;
        if (!session.access_token || !session.refresh_token) throw new Error("Invalid Cricket User ID or password.");
        const { error } = await withAuthTimeout(client.auth.setSession(session));
        if (error) throw error;
      }
      status.textContent = "Signed in.";
    } catch (error) {
      const rawMessage = String(error?.message || "");
      if (rawMessage === "AUTH_TIMEOUT") {
        status.textContent = "Sign-in timed out. Check your connection and try again.";
      } else if (rawMessage === "ID_LOGIN_UNAVAILABLE") {
        status.textContent = "Cricket User ID sign-in is unavailable right now. Try signing in with your email address or contact support.";
      } else if (/failed to fetch|network|fetch/i.test(rawMessage)) {
        status.textContent = "Connection problem signing in. Check your connection and try again.";
      } else {
        status.textContent = "Invalid email / Cricket User ID or password. Check your details and retry.";
      }
    } finally { button.disabled = false; }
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
      .select("id, email, display_name, phone, role, gender, age, experience, bio, preferences, app_state, cricket_user_id")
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
        .select("id, email, display_name, phone, role, gender, age, experience, bio, preferences, app_state, cricket_user_id")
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
    async sendMessage(text, conversationId, requestId, language, options = {}) {
      const user = await requireUser();
      if (!user) return null;
      const loaded = await loadCricketProfile();
      const preferences = loaded?.profile?.preferences || {};
      // Server-side moderation BEFORE any content is forwarded to Gemini.
      const moderationRequestId = requestId ||
        (window.crypto && typeof window.crypto.randomUUID === "function" ? window.crypto.randomUUID() : null);
      const moderationContext = options && options.source === "voice" ? "voice" : "ai";
      const moderation = await client.rpc("moderate_chat_content", {
        p_text: String(text || ""),
        p_client_id: moderationRequestId,
        p_context: moderationContext,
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
        const verdictFlags = Array.isArray(verdict.flags) ? verdict.flags : [];
        let caseMessage = verdict.message || "Sensitive or inappropriate content detected. Please follow our community guidelines. Repeated violations may result in temporary account suspension.";
        if (!(verdict.action && String(verdict.action).startsWith("suspension"))) {
          if (verdictFlags.includes("sexual")) {
            caseMessage = "Sorry! I can't help with sexual or inappropriate conversations. I'm BATZILO Cricket Assistant. Let's keep this platform respectful and focus on cricket.";
          } else if (verdictFlags.includes("threat")) {
            caseMessage = "Threatening or intimidating other users is not allowed. Your message has been flagged for review under our Community Guidelines.";
          } else if (Number(verdict.warning_number) >= 2 && (verdictFlags.includes("harassment") || verdictFlags.includes("abusive"))) {
            caseMessage = "Your message has been flagged for repeated inappropriate behavior. Please stop sending abusive messages. Continued violations may result in temporary chat restrictions.";
          } else if (verdictFlags.some(flag => ["abusive", "hate", "harassment", "spam"].includes(flag))) {
            caseMessage = "Please maintain respectful communication. Abusive language is not allowed in BATZILO. I'm here to help you with cricket-related discussions.";
          }
        }
        const failure = new Error(caseMessage);
        failure.code = "MODERATION_BLOCKED";
        failure.categories = verdict.flags || [];
        failure.clientId = verdict.client_id || moderationRequestId;
        failure.violationId = verdict.violation_id || null;
        failure.confidence = verdict.confidence ?? null;
        failure.requiresReview = Boolean(verdict.requires_review);
        failure.action = verdict.action || null;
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
      const changeEvent = new CustomEvent("cric-auth-change", { detail: null });
      changeEvent.authEventType = "CUSTOM_SIGNED_OUT";
      window.dispatchEvent(changeEvent);
    },
  };

  client.auth.onAuthStateChange((eventType, session) => {
    const user = session && session.user ? session.user : null;
    if (user) closeAuth();
    window.setTimeout(() => {
      const changeEvent = new CustomEvent("cric-auth-change", { detail: user });
      changeEvent.authEventType = eventType;
      window.dispatchEvent(changeEvent);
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

  const sessionInitTimeout = new Promise((resolve, reject) => {
    setTimeout(() => reject(new Error("SESSION_INIT_TIMEOUT")), 10000);
  });
  Promise.race([getSession(), sessionInitTimeout])
    .then((session) => {
      const user = session && session.user ? session.user : null;
      const changeEvent = new CustomEvent("cric-auth-change", { detail: user });
      changeEvent.authEventType = "INITIAL_SESSION";
      window.dispatchEvent(changeEvent);
    })
    .catch((error) => {
      console.error("Could not initialize Supabase account status.", error);
      const changeEvent = new CustomEvent("cric-auth-change", { detail: null });
      changeEvent.authEventType = "SESSION_CHECK_FAILED";
      window.dispatchEvent(changeEvent);
    });
})();
