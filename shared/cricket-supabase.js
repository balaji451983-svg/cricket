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
      <section role="dialog" aria-modal="true" aria-labelledby="cric-auth-title" class="relative mx-auto my-3 w-full max-w-md shrink-0 rounded-2xl bg-white px-5 py-4 shadow-2xl sm:my-4 sm:p-6">
        <div class="flex items-start justify-between gap-3">
          <span class="cric-auth-logo" aria-hidden="true"><img src="${brandLogoUrl}" alt="" width="44" height="44"></span>
          <button type="button" data-auth-close aria-label="Close dialog" class="cric-auth-close -mr-1 -mt-1">
            <svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" aria-hidden="true"><path d="M6 6l12 12M18 6L6 18"/></svg>
          </button>
        </div>
        <div class="mt-2.5 sm:mt-3">
          <h2 id="cric-auth-title" class="cric-auth-title">Sign in to BATZILO</h2>
          <p data-auth-description class="mt-1 text-sm leading-5 text-slate-600">Use the same account on BATZILO and Cricket AI Assistant.</p>
        </div>
        <form data-auth-form novalidate class="mt-3 flex flex-col gap-2.5 sm:mt-4 sm:gap-3">
          <div data-auth-name-field class="hidden flex flex-col gap-1">
            <label id="cric-auth-name-label" class="cric-auth-label" for="cric-auth-name">Full Name</label>
            <input id="cric-auth-name" type="text" autocomplete="name" class="cric-auth-input" placeholder="Full name">
          </div>
          <div data-auth-email-field class="flex flex-col gap-1">
            <label id="cric-auth-email-label" class="cric-auth-label" for="cric-auth-email">Email address or Cricket User ID</label>
            <input id="cric-auth-email" type="text" autocomplete="username" class="cric-auth-input" placeholder="Email address or Cricket User ID">
          </div>
          <div data-auth-cricket-user-id-field class="hidden flex flex-col gap-1">
            <label class="cric-auth-label" for="cric-auth-cricket-user-id">Cricket User ID</label>
            <div class="relative">
              <input id="cric-auth-cricket-user-id" type="text" autocomplete="username" maxlength="30" aria-describedby="cric-auth-cricket-user-id-status" class="cric-auth-input pr-11" placeholder="Choose a unique user ID">
              <span data-cricket-id-icon class="pointer-events-none absolute inset-y-0 right-0 hidden w-11 items-center justify-center" aria-hidden="true"></span>
            </div>
            <p id="cric-auth-cricket-user-id-status" role="status" aria-live="polite"></p>
          </div>
          <div data-auth-phone-field class="hidden flex flex-col gap-1">
            <label class="cric-auth-label" for="cric-auth-phone">Mobile Number</label>
            <div class="flex items-stretch">
              <span class="inline-flex select-none items-center rounded-l-xl border border-r-0 border-slate-300 bg-slate-50 px-3 text-sm font-semibold text-slate-600" aria-label="India country code plus 91" title="Indian mobile numbers (+91 only)">+91</span>
              <input id="cric-auth-phone" type="tel" autocomplete="tel-national" inputmode="numeric" maxlength="10" class="cric-auth-input rounded-l-none" placeholder="10-digit mobile number">
            </div>
          </div>
          <div data-auth-password-field class="flex flex-col gap-1">
            <label id="cric-auth-password-label" class="cric-auth-label" for="cric-auth-password">Password</label>
            <div class="relative">
              <input id="cric-auth-password" type="password" autocomplete="current-password" class="cric-auth-input pr-12" placeholder="Enter your password">
              <button type="button" data-password-toggle data-password-target="cric-auth-password" aria-label="Show password" aria-pressed="false" class="absolute inset-y-0 right-0 inline-flex w-11 items-center justify-center rounded-r-xl text-slate-500 hover:text-[#211832]">
                <span class="material-symbols-outlined" aria-hidden="true">visibility</span>
              </button>
            </div>
            <p data-auth-password-hint class="cric-auth-hint hidden">Must include at least 8 characters, 1 number and 1 special character.</p>
          </div>
          <p data-auth-terms class="cric-auth-hint hidden">By creating an account, you agree to our <a href="../cricket_team_connect/code.html?policy=terms" data-auth-policy="terms" class="cric-auth-inline-link">Terms of Service</a> and <a href="../cricket_team_connect/code.html?policy=privacy" data-auth-policy="privacy" class="cric-auth-inline-link">Privacy Policy</a>.</p>
          <p data-auth-message role="status" aria-live="polite" class="cric-auth-message"></p>
          <button data-auth-submit type="submit" class="cric-auth-primary">Sign In</button>
          <div data-auth-recovery class="flex flex-col items-center gap-0.5">
            <button type="button" data-auth-forgot-password class="cric-auth-link">Forgot Password?</button>
            <button type="button" data-auth-forgot-id class="cric-auth-link">Forgot Cricket User ID?</button>
            <button type="button" data-auth-magic class="cric-auth-link">Email me a sign-in link instead</button>
            <button type="button" data-auth-support class="cric-auth-link">Customer Support</button>
          </div>
          <div data-auth-toggle-row class="cric-auth-divider-row">
            <span data-auth-toggle-prefix>New to BATZILO?</span>
            <button type="button" data-auth-toggle class="cric-auth-link">Create Account</button>
          </div>
          <div data-auth-secondary-row class="cric-auth-divider-row hidden flex flex-col items-center gap-0.5">
            <button type="button" data-auth-alt-action class="cric-auth-link">Forgot Cricket User ID instead</button>
            <button type="button" data-auth-back class="cric-auth-link">Back to Sign In</button>
          </div>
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
        #cric-auth-modal .cric-auth-title { font-size: 20px; line-height: 1.25; font-weight: 800; letter-spacing: -0.02em; color: #0F172A; white-space: nowrap; }
        @media (max-width: 440px) { #cric-auth-modal .cric-auth-title { font-size: clamp(15px, 4.55vw, 19px); } }
        #cric-auth-modal .cric-auth-label { display: block; font-size: 13px; line-height: 18px; font-weight: 600; color: #334155; }
        #cric-auth-modal .cric-auth-input { display: block; width: 100%; min-height: 44px; border-radius: 12px; border: 1px solid #CBD5E1; background: #FFFFFF; color: #0F172A; padding: 10px 14px; font-size: 15px; line-height: 22px; transition: border-color .15s ease, box-shadow .15s ease, background-color .15s ease; }
        #cric-auth-modal .cric-auth-input::placeholder { color: #94A3B8; opacity: 1; }
        #cric-auth-modal .cric-auth-input:focus { outline: none; border-color: #D96846; box-shadow: 0 0 0 3px rgba(217, 104, 70, .20); }
        #cric-auth-modal .cric-auth-input.pr-11 { padding-right: 42px; }
        #cric-auth-modal .cric-auth-input.pr-12 { padding-right: 46px; }
        #cric-auth-modal .cric-auth-input.rounded-l-none { border-top-left-radius: 0; border-bottom-left-radius: 0; }
        #cric-auth-modal .cric-auth-primary { width: 100%; min-height: 46px; display: inline-flex; align-items: center; justify-content: center; gap: 8px; border: 0; border-radius: 12px; background: #D96846; color: #FFFFFF; font-weight: 700; font-size: 15px; line-height: 20px; padding: 11px 16px; box-shadow: 0 10px 20px -12px rgba(217, 104, 70, .75); transition: background-color .15s ease, box-shadow .15s ease, transform .08s ease; touch-action: manipulation; }
        #cric-auth-modal .cric-auth-primary:hover:not(:disabled) { background: #C25435; }
        #cric-auth-modal .cric-auth-primary:active:not(:disabled) { transform: translateY(1px); }
        #cric-auth-modal .cric-auth-primary:focus-visible { outline: 3px solid rgba(217, 104, 70, .45); outline-offset: 2px; }
        #cric-auth-modal .cric-auth-primary:disabled { opacity: .65; cursor: not-allowed; box-shadow: none; }
        #cric-auth-modal .cric-auth-link { display: inline-flex; align-items: center; justify-content: center; min-height: 40px; padding: 4px 10px; border: 0; border-radius: 8px; background: transparent; color: #B4471F; font-weight: 600; font-size: 13.5px; line-height: 18px; text-decoration: none; cursor: pointer; vertical-align: middle; transition: color .15s ease, background-color .15s ease; touch-action: manipulation; }
        @media (max-width: 640px) { #cric-auth-modal .cric-auth-link { min-height: 44px; } }
        #cric-auth-modal .cric-auth-link:hover { color: #8F3415; text-decoration: underline; text-underline-offset: 3px; }
        #cric-auth-modal .cric-auth-link:focus-visible { outline: 2px solid #D96846; outline-offset: 2px; }
        #cric-auth-modal .cric-auth-link:disabled { opacity: .55; cursor: not-allowed; text-decoration: none; }
        #cric-auth-modal .cric-auth-inline-link { color: #B4471F; font-weight: 600; text-decoration: underline; text-underline-offset: 2px; }
        #cric-auth-modal .cric-auth-inline-link:hover { color: #8F3415; }
        #cric-auth-modal .cric-auth-close { flex: 0 0 44px; width: 44px; height: 44px; min-width: 44px; min-height: 44px; display: inline-flex; align-items: center; justify-content: center; border: 0; border-radius: 9999px; background: transparent; color: #64748B; cursor: pointer; transition: background-color .15s ease, color .15s ease; touch-action: manipulation; }
        #cric-auth-modal .cric-auth-close:hover { background: #F1F5F9; color: #211832; }
        #cric-auth-modal .cric-auth-close:focus-visible { outline: 2px solid #D96846; outline-offset: 2px; }
        #cric-auth-modal .cric-auth-close svg { width: 22px; height: 22px; display: block; }
        #cric-auth-modal .cric-auth-divider-row { border-top: 1px solid #E2E8F0; padding-top: 12px; margin-top: 2px; text-align: center; font-size: 13.5px; line-height: 20px; color: #475569; }
        #cric-auth-modal .cric-auth-hint { font-size: 11.5px; line-height: 16px; color: #64748B; }
        #cric-auth-modal .cric-auth-message { display: none; border-radius: 10px; padding: 9px 12px; font-size: 13px; line-height: 18px; font-weight: 500; border: 1px solid transparent; }
        #cric-auth-modal .cric-auth-message:not(:empty) { display: block; }
        #cric-auth-modal .cric-auth-message[data-state="error"] { background: #FEF2F2; border-color: #FECACA; color: #991B1B; }
        #cric-auth-modal .cric-auth-message[data-state="success"] { background: #ECFDF5; border-color: #A7F3D0; color: #065F46; }
        #cric-auth-modal .cric-auth-message[data-state="info"] { background: #F1F5F9; border-color: #E2E8F0; color: #334155; }
        #cric-auth-cricket-user-id-status { min-height: 16px; font-size: 11.5px; line-height: 16px; color: #64748B; }
        #cric-auth-cricket-user-id-status[data-state="ok"] { color: #15803D !important; }
        #cric-auth-cricket-user-id-status[data-state="error"] { color: #B91C1C !important; }
        #cric-auth-cricket-user-id-status[data-state="checking"] { color: #526F96 !important; }
        #cric-auth-modal #cric-auth-cricket-user-id[data-state="ok"] ~ [data-cricket-id-icon] { color: #16A34A; }
        #cric-auth-modal #cric-auth-cricket-user-id[data-state="error"] ~ [data-cricket-id-icon] { color: #DC2626; }
        #cric-auth-modal #cric-auth-cricket-user-id[data-state="checking"] ~ [data-cricket-id-icon] { color: #526F96; }
        #cric-auth-modal #cric-auth-cricket-user-id[data-state="ok"]:not(:focus) { border-color: #16A34A !important; }
        #cric-auth-modal #cric-auth-cricket-user-id[data-state="error"]:not(:focus) { border-color: #DC2626 !important; }
        body.ctc-night #cric-auth-modal .cric-auth-title { color: #F6F5F2 !important; }
        body.ctc-night #cric-auth-modal .cric-auth-close:hover { background: rgba(255, 255, 255, .08); color: #FFFFFF; }
        body.ctc-night #cric-auth-modal .cric-auth-divider-row { border-top-color: #555645; color: #D5D2DC; }
        body.ctc-night #cric-auth-modal .cric-auth-link,
        body.ctc-theme-sunset #cric-auth-modal .cric-auth-link { color: #F5B477 !important; }
        body.ctc-night #cric-auth-modal .cric-auth-link:hover,
        body.ctc-theme-sunset #cric-auth-modal .cric-auth-link:hover { color: #FFD2B8 !important; }
        body.ctc-night #cric-auth-modal .cric-auth-inline-link,
        body.ctc-theme-sunset #cric-auth-modal .cric-auth-inline-link { color: #F5B477 !important; }
        body.ctc-night #cric-auth-modal .cric-auth-message[data-state="error"] { background: #4A1F22; border-color: #7F1D1D; color: #FECACA !important; }
        body.ctc-night #cric-auth-modal .cric-auth-message[data-state="success"] { background: #123B2A; border-color: #166534; color: #BBF7D0 !important; }
        body.ctc-night #cric-auth-modal .cric-auth-message[data-state="info"] { background: #333425; border-color: #555645; color: #E2E8F0 !important; }
        body.ctc-theme-sunset #cric-auth-modal .cric-auth-message[data-state="error"] { background: #4A1F22; border-color: #7F1D1D; color: #FECACA !important; }
        body.ctc-theme-sunset #cric-auth-modal .cric-auth-message[data-state="success"] { background: #123B2A; border-color: #166534; color: #BBF7D0 !important; }
        body.ctc-theme-sunset #cric-auth-modal .cric-auth-message[data-state="info"] { background: #4A332B; border-color: #6B4A3A; color: #F4E9E2 !important; }
        body.ctc-theme-sunset #cric-auth-modal .cric-auth-divider-row { border-top-color: rgba(244, 233, 226, .22); color: #F4E9E2; }
        body.ctc-night #cric-auth-modal #cric-auth-cricket-user-id[data-state="ok"]:not(:focus),
        body.ctc-theme-sunset #cric-auth-modal #cric-auth-cricket-user-id[data-state="ok"]:not(:focus) { border-color: #4ADE80 !important; }
        body.ctc-night #cric-auth-modal #cric-auth-cricket-user-id[data-state="error"]:not(:focus),
        body.ctc-theme-sunset #cric-auth-modal #cric-auth-cricket-user-id[data-state="error"]:not(:focus) { border-color: #F87171 !important; }
        body.ctc-night #cric-auth-modal #cric-auth-cricket-user-id[data-state="ok"] ~ [data-cricket-id-icon],
        body.ctc-theme-sunset #cric-auth-modal #cric-auth-cricket-user-id[data-state="ok"] ~ [data-cricket-id-icon] { color: #4ADE80; }
        body.ctc-night #cric-auth-modal #cric-auth-cricket-user-id[data-state="error"] ~ [data-cricket-id-icon],
        body.ctc-theme-sunset #cric-auth-modal #cric-auth-cricket-user-id[data-state="error"] ~ [data-cricket-id-icon] { color: #F87171; }
        body.ctc-night #cric-auth-modal #cric-auth-cricket-user-id[data-state="checking"] ~ [data-cricket-id-icon],
        body.ctc-theme-sunset #cric-auth-modal #cric-auth-cricket-user-id[data-state="checking"] ~ [data-cricket-id-icon] { color: #93C5FD; }
        body.ctc-night #cric-auth-modal #cric-auth-cricket-user-id-status[data-state="ok"] { color: #86EFAC !important; }
        body.ctc-night #cric-auth-modal #cric-auth-cricket-user-id-status[data-state="error"] { color: #FCA5A5 !important; }
        body.ctc-night #cric-auth-modal #cric-auth-cricket-user-id-status[data-state="checking"] { color: #93C5FD !important; }
        body.ctc-theme-sunset #cric-auth-modal #cric-auth-cricket-user-id-status[data-state="ok"] { color: #86EFAC !important; }
        body.ctc-theme-sunset #cric-auth-modal #cric-auth-cricket-user-id-status[data-state="error"] { color: #FCA5A5 !important; }
        body.ctc-theme-sunset #cric-auth-modal #cric-auth-cricket-user-id-status[data-state="checking"] { color: #93C5FD !important; }
        body.ctc-night #cric-auth-modal [data-auth-phone-field] > div > span:first-child { background: #333425 !important; border-color: #555645 !important; color: #D5D2DC !important; }
        body.ctc-night #cric-auth-modal .cric-auth-input,
        body.ctc-theme-sunset #cric-auth-modal .cric-auth-input { background: #2E2A22; color: #F6F5F2; border-color: #5C5445; }
        body.ctc-night #cric-auth-modal .cric-auth-input::placeholder,
        body.ctc-theme-sunset #cric-auth-modal .cric-auth-input::placeholder { color: #A8A29E; }
        body.ctc-night #cric-auth-modal .cric-auth-input:focus,
        body.ctc-theme-sunset #cric-auth-modal .cric-auth-input:focus { border-color: #D96846 !important; box-shadow: 0 0 0 3px rgba(217, 104, 70, .30) !important; }
        body.ctc-night #cric-auth-modal [data-password-toggle],
        body.ctc-theme-sunset #cric-auth-modal [data-password-toggle] { color: #D5D2DC; }
        body.ctc-night #cric-auth-modal [data-password-toggle]:hover,
        body.ctc-theme-sunset #cric-auth-modal [data-password-toggle]:hover { color: #FFFFFF; }
        body.ctc-theme-sunset #cric-auth-modal > section { color: #F4E9E2; }
        body.ctc-theme-sunset #cric-auth-modal .cric-auth-close { color: #E7D8CE; }
        body.ctc-theme-sunset #cric-auth-modal .cric-auth-close:hover { background: rgba(255, 255, 255, .08); color: #FFFFFF; }
        body.ctc-theme-sunset #cric-auth-modal [data-auth-phone-field] > div > span:first-child { background: #2E2A22 !important; border-color: #5C5445 !important; color: #F4E9E2 !important; }
        body.ctc-night #cric-auth-modal [data-auth-phone-field] .cric-auth-input,
        body.ctc-theme-sunset #cric-auth-modal [data-auth-phone-field] .cric-auth-input { border-top-left-radius: 0; border-bottom-left-radius: 0; }
        body.ctc-night #cric-auth-modal [data-auth-phone-field] > div > span:first-child,
        body.ctc-theme-sunset #cric-auth-modal [data-auth-phone-field] > div > span:first-child { border-top-left-radius: 12px; border-bottom-left-radius: 12px; }
        #cric-auth-modal > section { padding: 16px 20px 14px; }
        #cric-auth-modal > section > div:nth-of-type(2) { margin-top: 8px; }
        #cric-auth-modal [data-auth-form] { margin-top: 10px; row-gap: 10px; }
        #cric-auth-modal [data-auth-name-field],
        #cric-auth-modal [data-auth-email-field],
        #cric-auth-modal [data-auth-cricket-user-id-field],
        #cric-auth-modal [data-auth-phone-field],
        #cric-auth-modal [data-auth-password-field] { row-gap: 3px; }
        #cric-auth-modal .cric-auth-divider-row { padding-top: 10px; margin-top: 0; }
        @media (max-width: 640px) {
          #cric-auth-modal > section { padding: 14px 16px 12px; }
          #cric-auth-modal [data-auth-form] { margin-top: 8px; row-gap: 8px; }
          #cric-auth-modal [data-auth-name-field],
          #cric-auth-modal [data-auth-email-field],
          #cric-auth-modal [data-auth-cricket-user-id-field],
          #cric-auth-modal [data-auth-phone-field],
          #cric-auth-modal [data-auth-password-field] { row-gap: 2px; }
          #cric-auth-modal .cric-auth-divider-row { padding-top: 8px; margin-top: 0; }
        }
        @media (max-width: 640px) and (max-height: 700px) {
          #cric-auth-modal { padding-top: 8px; }
          #cric-auth-modal > section { margin-top: 6px; margin-bottom: 6px; }
        }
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
    modal.querySelector("[data-auth-close]").addEventListener("click", handleAuthCloseRequest);
    modal.addEventListener("click", (event) => {
      if (event.target === modal) handleAuthCloseRequest();
    });
    modal.addEventListener("keydown", (event) => {
      if (event.key === "Escape") {
        event.preventDefault();
        event.stopPropagation();
        handleAuthCloseRequest();
      }
    });
    modal.querySelector("[data-auth-form]").addEventListener("submit", submitAuthForm);
    modal.querySelectorAll("[data-password-toggle]").forEach((toggle) => {
      toggle.addEventListener("click", () => {
        const input = modal.querySelector(`#${toggle.dataset.passwordTarget}`);
        if (!input) return;
        const visible = input.type === "password";
        input.type = visible ? "text" : "password";
        toggle.setAttribute("aria-pressed", String(visible));
        toggle.setAttribute("aria-label", visible ? "Hide password" : "Show password");
        toggle.querySelector(".material-symbols-outlined").textContent = visible ? "visibility_off" : "visibility";
      });
    });
    modal.querySelector("[data-auth-toggle]").addEventListener("click", () => {
      setAuthMode(authMode === "signup" ? "signin" : "signup");
      focusFirstAuthField();
    });
    modal.querySelector("[data-auth-forgot-password]").addEventListener("click", () => {
      setAuthMode("forgot-password");
      focusFirstAuthField();
    });
    modal.querySelector("[data-auth-forgot-id]").addEventListener("click", () => {
      setAuthMode("forgot-id");
      focusFirstAuthField();
    });
    modal.querySelector("[data-auth-back]").addEventListener("click", handleAuthBack);
    modal.querySelector("[data-auth-alt-action]").addEventListener("click", () => {
      setAuthMode(authMode === "forgot-password" ? "forgot-id" : "forgot-password");
      focusFirstAuthField();
    });
    modal.querySelector("[data-auth-magic]").addEventListener("click", sendSignInLink);
    modal.querySelector("[data-auth-support]").addEventListener("click", openCricketSupport);
    modal.querySelector("#cric-auth-cricket-user-id").addEventListener("input", scheduleCricketIdCheck);
    modal.querySelectorAll("[data-auth-policy]").forEach((link) => {
      link.addEventListener("click", (event) => {
        event.preventDefault();
        openAuthPolicy(link.dataset.authPolicy);
      });
    });
    return modal;
  }

  const AUTH_MODES = ["signin", "signup", "forgot-password", "forgot-id", "reset-password"];
  let recoveryFlowActive = false;

  function setAuthMessage(text, state) {
    const root = ensureModal();
    const status = root.querySelector("[data-auth-message]");
    if (!status) return;
    const message = text || "";
    status.textContent = message;
    if (message && state) status.dataset.state = state;
    else if (message) status.dataset.state = "info";
    else delete status.dataset.state;
  }

  function focusFirstAuthField() {
    if (!modal || modal.classList.contains("hidden")) return;
    const candidates = modal.querySelectorAll("[data-auth-form] input");
    for (const input of candidates) {
      if (input.disabled || input.offsetParent === null) continue;
      try { input.focus(); } catch (error) {}
      return;
    }
  }

  function setAuthMode(mode) {
    if (!AUTH_MODES.includes(mode)) mode = "signin";
    authMode = mode;
    const root = ensureModal();
    const signup = mode === "signup";
    const signin = mode === "signin";
    const forgotPassword = mode === "forgot-password";
    const forgotId = mode === "forgot-id";
    const resetPassword = mode === "reset-password";
    const emailMode = signup || forgotPassword || forgotId;
    const copy = {
      signin: { title: "Sign in to BATZILO", desc: "Use the same account on BATZILO and Cricket AI Assistant.", submit: "Sign In" },
      signup: { title: "Create your BATZILO account", desc: "One account for BATZILO and Cricket AI.", submit: "Create Account" },
      "forgot-password": { title: "Forgot your password?", desc: "Enter your registered email address and we'll send you a secure password reset link.", submit: "Send Reset Link" },
      "forgot-id": { title: "Forgot Cricket User ID?", desc: "Enter your registered email address and we'll send your Cricket User ID if it matches a verified account.", submit: "Send Recovery Email" },
      "reset-password": { title: "Set a new password", desc: "Choose a new password with at least 8 characters, 1 number and 1 special character.", submit: "Update Password" },
    }[mode];
    root.querySelector("#cric-auth-title").textContent = copy.title;
    root.querySelector("[data-auth-description]").textContent = copy.desc;
    root.querySelector("[data-auth-submit]").textContent = copy.submit;
    const toggleField = (selector, visible) => {
      root.querySelectorAll(selector).forEach((el) => el.classList.toggle("hidden", !visible));
    };
    toggleField("[data-auth-name-field]", signup);
    toggleField("[data-auth-email-field]", !resetPassword);
    toggleField("[data-auth-cricket-user-id-field]", signup);
    toggleField("[data-auth-phone-field]", signup);
    toggleField("[data-auth-password-field]", signin || signup || resetPassword);
    toggleField("[data-auth-password-hint]", signup);
    toggleField("[data-auth-terms]", signup);
    toggleField("[data-auth-recovery]", signin);
    toggleField("[data-auth-toggle-row]", signin || signup);
    toggleField("[data-auth-secondary-row]", forgotPassword || forgotId || resetPassword);
    const altAction = root.querySelector("[data-auth-alt-action]");
    altAction.textContent = forgotPassword ? "Forgot Cricket User ID instead" : "Forgot Password instead";
    altAction.style.display = resetPassword ? "none" : "";
    root.querySelector("[data-auth-back]").textContent = resetPassword ? "Cancel and sign in" : "Back to Sign In";
    const togglePrefix = root.querySelector("[data-auth-toggle-prefix]");
    const toggleBtn = root.querySelector("[data-auth-toggle]");
    if (signup) {
      togglePrefix.textContent = "Already have an account?";
      toggleBtn.textContent = "Log in";
    } else {
      togglePrefix.textContent = "New to BATZILO?";
      toggleBtn.textContent = "Create Account";
    }
    const nameInput = root.querySelector("#cric-auth-name");
    const emailInput = root.querySelector("#cric-auth-email");
    const emailLabel = root.querySelector("#cric-auth-email-label");
    const phoneInput = root.querySelector("#cric-auth-phone");
    const cricketIdInput = root.querySelector("#cric-auth-cricket-user-id");
    const passwordInput = root.querySelector("#cric-auth-password");
    const passwordLabel = root.querySelector("#cric-auth-password-label");
    if (!resetPassword) {
      emailInput.type = emailMode ? "email" : "text";
      emailInput.autocomplete = emailMode ? "email" : "username";
      emailInput.placeholder = emailMode ? "you@example.com" : "Email address or Cricket User ID";
      emailLabel.textContent = emailMode ? "Email address" : "Email address or Cricket User ID";
    }
    nameInput.required = signup;
    emailInput.required = !resetPassword;
    cricketIdInput.required = signup;
    phoneInput.required = signup;
    passwordInput.required = signin || signup || resetPassword;
    if (resetPassword) {
      passwordInput.autocomplete = "new-password";
      passwordInput.minLength = 8;
      passwordInput.placeholder = "New password";
      passwordLabel.textContent = "New password";
    } else if (signup) {
      passwordInput.autocomplete = "new-password";
      passwordInput.minLength = 8;
      passwordInput.placeholder = "Create a password";
      passwordLabel.textContent = "Password";
    } else {
      passwordInput.autocomplete = "current-password";
      passwordInput.minLength = 1;
      passwordInput.placeholder = "Enter your password";
      passwordLabel.textContent = "Password";
    }
    root.querySelectorAll("[data-password-toggle]").forEach((toggle) => {
      const input = root.querySelector(`#${toggle.dataset.passwordTarget}`);
      if (input) input.type = "password";
      toggle.setAttribute("aria-pressed", "false");
      toggle.setAttribute("aria-label", "Show password");
      const icon = toggle.querySelector(".material-symbols-outlined");
      if (icon) icon.textContent = "visibility";
    });
    if (!signup) {
      cancelCricketIdCheck();
      resetCricketIdStatus();
    }
    setAuthMessage("");
  }

  function openAuth(message, mode) {
    const root = ensureModal();
    if (mode && AUTH_MODES.includes(mode)) authMode = mode;
    else if (root.classList.contains("hidden")) authMode = "signin";
    setAuthMode(authMode);
    root.classList.remove("hidden");
    root.classList.add("flex");
    root.scrollTop = 0;
    const fallback = window.location.protocol === "file:"
      ? "Shared sign-in requires both pages to be served from the same HTTP origin. Run py -m http.server 8000 from the project folder."
      : "";
    const text = message || fallback;
    if (text) setAuthMessage(text, "info");
    focusFirstAuthField();
  }

  function closeAuth() {
    if (!modal) return;
    cancelCricketIdCheck();
    modal.classList.add("hidden");
    modal.classList.remove("flex");
  }

  function handleAuthCloseRequest() {
    if (authMode === "reset-password" && recoveryFlowActive) {
      recoveryFlowActive = false;
      setAuthMode("signin");
      closeAuth();
      try { Promise.resolve(client.auth.signOut()).catch(() => {}); } catch (error) {}
      return;
    }
    closeAuth();
  }

  function handleAuthBack() {
    if (authMode === "reset-password") {
      void cancelPasswordReset();
      return;
    }
    setAuthMode("signin");
    focusFirstAuthField();
  }

  async function cancelPasswordReset() {
    recoveryFlowActive = false;
    try { await client.auth.signOut(); } catch (error) {}
    setAuthMode("signin");
    setAuthMessage("Password reset cancelled. Sign in to continue.", "info");
    focusFirstAuthField();
  }

  function openAuthPolicy(slug) {
    if (slug !== "terms" && slug !== "privacy") return;
    if (authMode === "reset-password" && recoveryFlowActive) recoveryFlowActive = false;
    closeAuth();
    if (typeof navigateTo === "function" && typeof state !== "undefined") {
      try {
        state.policySlug = slug;
        navigateTo("policy-center");
        try {
          if (window.history && typeof window.history.replaceState === "function") {
            window.history.replaceState(Object.assign({}, window.history.state || {}, { ctcView: "policy-center", ctcPolicySlug: slug }), "", window.location.href);
          }
        } catch (error) {}
        try { window.scrollTo({ top: 0, behavior: "instant" }); } catch (error) { window.scrollTo(0, 0); }
        return;
      } catch (error) {}
    }
    window.location.href = `../cricket_team_connect/code.html?policy=${encodeURIComponent(slug)}`;
  }

  const CRICKET_USER_ID_PATTERN = /^[A-Za-z0-9][A-Za-z0-9_.-]{2,29}$/;
  const CRICKET_ID_DEBOUNCE_MS = 450;
  const CRICKET_ID_ICONS = {
    ok: '<svg viewBox="0 0 20 20" width="18" height="18" fill="none" stroke="currentColor" stroke-width="1.8"><circle cx="10" cy="10" r="8"></circle><path d="m6.2 10.2 2.6 2.6 5-5.4" stroke-linecap="round" stroke-linejoin="round"></path></svg>',
    error: '<svg viewBox="0 0 20 20" width="18" height="18" fill="none" stroke="currentColor" stroke-width="1.8"><circle cx="10" cy="10" r="8"></circle><path d="M10 6v4.4" stroke-linecap="round"></path><circle cx="10" cy="13.7" r="0.9" fill="currentColor" stroke="none"></circle></svg>',
    checking: '<svg viewBox="0 0 20 20" width="18" height="18" fill="none" stroke="currentColor" stroke-width="1.8" class="animate-spin"><circle cx="10" cy="10" r="8" opacity="0.25"></circle><path d="M18 10a8 8 0 0 0-8-8" stroke-linecap="round"></path></svg>',
  };
  let cricketIdCheckTimer = null;
  let cricketIdCheckSeq = 0;

  function setCricketIdStatus(message, kind) {
    const status = document.getElementById("cric-auth-cricket-user-id-status");
    const input = document.getElementById("cric-auth-cricket-user-id");
    const icon = modal ? modal.querySelector("[data-cricket-id-icon]") : null;
    const state = kind === "ok" || kind === "error" || kind === "checking" ? kind : "";
    if (status) {
      status.textContent = message || "";
      if (state) status.dataset.state = state;
      else delete status.dataset.state;
    }
    if (input) {
      if (state) input.dataset.state = state;
      else delete input.dataset.state;
      if (state === "error") input.setAttribute("aria-invalid", "true");
      else input.removeAttribute("aria-invalid");
    }
    if (icon) {
      if (state && CRICKET_ID_ICONS[state]) {
        icon.innerHTML = CRICKET_ID_ICONS[state];
        icon.classList.remove("hidden");
        icon.classList.add("flex");
      } else {
        icon.innerHTML = "";
        icon.classList.add("hidden");
        icon.classList.remove("flex");
      }
    }
  }

  function resetCricketIdStatus() {
    setCricketIdStatus("", "");
  }

  function cancelCricketIdCheck() {
    if (cricketIdCheckTimer) {
      clearTimeout(cricketIdCheckTimer);
      cricketIdCheckTimer = null;
    }
    cricketIdCheckSeq += 1;
  }

  function scheduleCricketIdCheck() {
    const root = ensureModal();
    const input = root.querySelector("#cric-auth-cricket-user-id");
    const raw = input.value.trim();
    cancelCricketIdCheck();
    resetCricketIdStatus();
    const token = cricketIdCheckSeq;
    if (!raw) return;
    if (!CRICKET_USER_ID_PATTERN.test(raw)) {
      cricketIdCheckTimer = setTimeout(() => {
        cricketIdCheckTimer = null;
        if (token !== cricketIdCheckSeq) return;
        setCricketIdStatus("Use 3–30 letters, numbers, dot, dash or underscore.", "error");
      }, CRICKET_ID_DEBOUNCE_MS);
      return;
    }
    cricketIdCheckTimer = setTimeout(() => {
      cricketIdCheckTimer = null;
      if (token !== cricketIdCheckSeq) return;
      void checkCricketUserIdAvailability({ inline: true, value: raw, token });
    }, CRICKET_ID_DEBOUNCE_MS);
  }

  async function checkCricketUserIdAvailability(options) {
    const opts = options || {};
    const root = ensureModal();
    const input = root.querySelector("#cric-auth-cricket-user-id");
    let token = opts.token;
    let raw = opts.value;
    if (!opts.inline) {
      cancelCricketIdCheck();
      token = cricketIdCheckSeq;
      raw = input.value.trim();
    }
    raw = String(raw || "").trim();
    if (!CRICKET_USER_ID_PATTERN.test(raw)) {
      if (token === cricketIdCheckSeq) setCricketIdStatus("Use 3–30 letters, numbers, dot, dash or underscore.", "error");
      return false;
    }
    if (token !== cricketIdCheckSeq || input.value.trim() !== raw) return null;
    setCricketIdStatus("Checking availability…", "checking");
    try {
      const { data, error } = await withAuthTimeout(
        client.rpc("is_cricket_user_id_available", { p_cricket_user_id: raw }),
        12000
      );
      if (error) throw error;
      if (token !== cricketIdCheckSeq || input.value.trim() !== raw) return null;
      if (data) setCricketIdStatus("Cricket User ID is available.", "ok");
      else setCricketIdStatus("That Cricket User ID is already taken.", "error");
      return Boolean(data);
    } catch (error) {
      if (token === cricketIdCheckSeq && input.value.trim() === raw) {
        setCricketIdStatus("Could not check availability. Final check happens when you create your account.", "error");
      }
      return null;   // let the backend enforce uniqueness; don't block a legitimate user on a read error
    }
  }

  function validEmailFormat(value) {
    return /^[^\s@]+@[^\s@]+\.[^\s@]+$/.test(String(value || "").trim());
  }

  async function submitForgotPassword() {
    const root = ensureModal();
    const emailInput = root.querySelector("#cric-auth-email");
    const button = root.querySelector("[data-auth-submit]");
    const email = emailInput.value.trim();
    if (!email || !validEmailFormat(email)) {
      setAuthMessage("Enter the email address you registered with.", "error");
      emailInput.focus();
      return;
    }
    if (button) button.disabled = true;
    setAuthMessage("Sending reset instructions…", "info");
    try {
      const { error } = await withAuthTimeout(client.auth.resetPasswordForEmail(email, {
        redirectTo: window.location.href.split("#")[0],
      }), 20000);
      if (error) throw error;
      // Always use neutral wording; do not reveal whether an account exists.
      setAuthMessage("If a matching account exists, password reset instructions will be sent.", "success");
    } catch (error) {
      const rawMessage = String(error && error.message || "");
      if (rawMessage === "AUTH_TIMEOUT" || /failed to fetch|network/i.test(rawMessage)) {
        setAuthMessage("Connection problem sending reset instructions. Check your connection and try again.", "error");
      } else {
        setAuthMessage("Could not send reset instructions. Please retry or contact support.", "error");
      }
    } finally {
      if (button) button.disabled = false;
    }
  }

  async function submitForgotUserId() {
    const root = ensureModal();
    const emailInput = root.querySelector("#cric-auth-email");
    const button = root.querySelector("[data-auth-submit]");
    const email = emailInput.value.trim();
    if (!email || !validEmailFormat(email)) {
      setAuthMessage("Enter the email address you registered with.", "error");
      emailInput.focus();
      return;
    }
    if (button) button.disabled = true;
    setAuthMessage("Sending recovery instructions…", "info");
    try {
      const result = await withAuthTimeout(
        client.functions.invoke("cricket-user-id-recovery", { body: { email } }),
        20000
      );
      if (result && result.error) {
        const statusCode = result.error.context && result.error.context.status;
        if (statusCode === 404) {
          setAuthMessage("Cricket User ID recovery is temporarily unavailable. Please contact Customer Support.", "error");
          return;
        }
        throw result.error;
      }
      if (result && result.data && result.data.error) {
        throw new Error(String(result.data.error.message || "Recovery request failed"));
      }
      setAuthMessage("If a verified matching account exists, instructions will be sent to its registered email.", "success");
    } catch (error) {
      const rawMessage = String(error && error.message || "");
      if (rawMessage === "AUTH_TIMEOUT" || /failed to fetch|network/i.test(rawMessage)) {
        setAuthMessage("Connection problem sending the recovery request. Check your connection and try again.", "error");
      } else {
        setAuthMessage("Could not send the recovery request. Please retry or contact support.", "error");
      }
    } finally {
      if (button) button.disabled = false;
    }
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

  function validateNewPassword(password) {
    if (!password || password.length < 8) return "Use a password with at least 8 characters.";
    if (!/\d/.test(password)) return "Password must include at least 1 number.";
    if (!/[^A-Za-z0-9\s]/.test(password)) return "Password must include at least 1 special character.";
    return "";
  }

  async function submitAuthFormInternal(event) {
    event.preventDefault();
    const root = ensureModal();
    if (window.location.protocol === "file:") {
      setAuthMessage("Open both pages from the same HTTP origin first. From the project folder, run py -m http.server 8000.", "error");
      return;
    }
    const button = root.querySelector("[data-auth-submit]");
    if (authMode === "forgot-password") {
      await submitForgotPassword();
      return;
    }
    if (authMode === "forgot-id") {
      await submitForgotUserId();
      return;
    }
    if (authMode === "reset-password") {
      const password = root.querySelector("#cric-auth-password").value;
      const passwordError = validateNewPassword(password);
      if (passwordError) {
        setAuthMessage(passwordError, "error");
        root.querySelector("#cric-auth-password").focus();
        return;
      }
      button.disabled = true;
      setAuthMessage("Updating your password…", "info");
      try {
        const { data, error } = await withAuthTimeout(client.auth.updateUser({ password }), 20000);
        if (error) throw error;
        let user = data && data.user ? data.user : null;
        if (!user) {
          try {
            const session = await getSession();
            user = session && session.user ? session.user : null;
          } catch (sessionError) {}
        }
        recoveryFlowActive = false;
        closeAuth();
        if (user) {
          const changeEvent = new CustomEvent("cric-auth-change", { detail: user });
          changeEvent.authEventType = "PASSWORD_UPDATED";
          window.dispatchEvent(changeEvent);
        }
      } catch (error) {
        const rawMessage = String(error?.message || "");
        if (rawMessage === "AUTH_TIMEOUT") {
          setAuthMessage("Password update timed out. Check your connection and try again.", "error");
        } else if (/failed to fetch|network/i.test(rawMessage)) {
          setAuthMessage("Connection problem updating your password. Check your connection and try again.", "error");
        } else if (/should be different|same.*password/i.test(rawMessage)) {
          setAuthMessage("Choose a password that is different from your previous password.", "error");
        } else {
          setAuthMessage(rawMessage || "Could not update your password. Please request a new reset link and try again.", "error");
        }
      } finally {
        if (button) button.disabled = false;
      }
      return;
    }
    if (authMode === "signup") {
      const fullName = root.querySelector("#cric-auth-name").value.trim();
      const identifier = root.querySelector("#cric-auth-email").value.trim();
      const cricketUserId = root.querySelector("#cric-auth-cricket-user-id").value.trim();
      const phone = root.querySelector("#cric-auth-phone").value.trim();
      const password = root.querySelector("#cric-auth-password").value;
      let phoneDigits = phone.replace(/\D/g, "");
      if (phoneDigits.length === 12 && phoneDigits.startsWith("91")) phoneDigits = phoneDigits.slice(2);
      if (phoneDigits.length === 11 && phoneDigits.startsWith("0")) phoneDigits = phoneDigits.slice(1);
      if (!fullName) {
        setAuthMessage("Enter your full name.", "error");
        root.querySelector("#cric-auth-name").focus();
        return;
      }
      if (!identifier || !validEmailFormat(identifier)) {
        setAuthMessage("Enter a valid email address.", "error");
        root.querySelector("#cric-auth-email").focus();
        return;
      }
      if (!CRICKET_USER_ID_PATTERN.test(cricketUserId)) {
        setCricketIdStatus("Use 3–30 letters, numbers, dot, dash or underscore.", "error");
        setAuthMessage("Cricket User ID: use 3–30 letters, numbers, dot, dash or underscore.", "error");
        root.querySelector("#cric-auth-cricket-user-id").focus();
        return;
      }
      const passwordError = validateNewPassword(password);
      if (passwordError) {
        setAuthMessage(passwordError, "error");
        root.querySelector("#cric-auth-password").focus();
        return;
      }
      if (!/^[6-9]\d{9}$/.test(phoneDigits)) {
        setAuthMessage("Enter a valid 10-digit Indian mobile number. The +91 country code is already added.", "error");
        root.querySelector("#cric-auth-phone").focus();
        return;
      }
      if (button) button.disabled = true;
      setAuthMessage("Checking Cricket User ID availability…", "info");
      const available = await checkCricketUserIdAvailability();
      if (root.querySelector("#cric-auth-cricket-user-id").value.trim() !== cricketUserId) {
        setAuthMessage("Your Cricket User ID changed while checking. Please try again.", "error");
        root.querySelector("#cric-auth-cricket-user-id").focus();
        return;
      }
      if (available === false) {
        setAuthMessage("That Cricket User ID is already taken. Choose another.", "error");
        root.querySelector("#cric-auth-cricket-user-id").focus();
        return;
      }
      setAuthMessage("Creating your account…", "info");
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
        if (data.session) setAuthMessage("Account created and signed in.", "success");
        else setAuthMessage("Account created. Check your email to confirm the address, then sign in.", "success");
      } catch (error) {
        const rawMessage = String(error?.message || "");
        if (rawMessage === "AUTH_TIMEOUT") {
          setAuthMessage("Account creation timed out. Check your connection and try again. If this email is already registered, sign in instead.", "error");
        } else if (/already.*registered|already exists|user.*exists/i.test(rawMessage)) {
          setAuthMessage("An account with this email already exists. Sign in instead.", "error");
        } else if (/database error/i.test(rawMessage)) {
          setAuthMessage("We could not finish creating your profile. Your Cricket User ID may have just been taken — please retry, or choose a different Cricket User ID.", "error");
        } else if (/failed to fetch|network/i.test(rawMessage)) {
          setAuthMessage("Connection problem creating your account. Check your connection and try again.", "error");
        } else {
          setAuthMessage(rawMessage || "Authentication failed. Check your details and retry.", "error");
        }
      } finally {
        if (button) button.disabled = false;
      }
      return;
    }

    const identifier = root.querySelector("#cric-auth-email").value.trim();
    const password = root.querySelector("#cric-auth-password").value;
    if (!identifier) {
      setAuthMessage("Enter your email address or Cricket User ID.", "error");
      root.querySelector("#cric-auth-email").focus();
      return;
    }
    if (!password) {
      setAuthMessage("Enter your password.", "error");
      root.querySelector("#cric-auth-password").focus();
      return;
    }
    button.disabled = true;
    setAuthMessage("Signing in…", "info");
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
      setAuthMessage("Signed in.", "success");
    } catch (error) {
      const rawMessage = String(error?.message || "");
      if (rawMessage === "AUTH_TIMEOUT") {
        setAuthMessage("Sign-in timed out. Check your connection and try again.", "error");
      } else if (rawMessage === "ID_LOGIN_UNAVAILABLE") {
        setAuthMessage("Cricket User ID sign-in is unavailable right now. Try signing in with your email address or contact support.", "error");
      } else if (/failed to fetch|network|fetch/i.test(rawMessage)) {
        setAuthMessage("Connection problem signing in. Check your connection and try again.", "error");
      } else {
        setAuthMessage("Invalid email / Cricket User ID or password. Check your details and retry.", "error");
      }
    } finally {
      button.disabled = false;
    }
  }
  async function sendSignInLink() {
    const root = ensureModal();
    const email = root.querySelector("#cric-auth-email").value.trim();
    const button = root.querySelector("[data-auth-magic]");
    if (window.location.protocol === "file:") {
      setAuthMessage("Open both pages from the same HTTP origin first. From the project folder, run py -m http.server 8000.", "error");
      return;
    }
    if (!email || !validEmailFormat(email)) {
      setAuthMessage("Enter a valid email address first.", "error");
      root.querySelector("#cric-auth-email").focus();
      return;
    }
    button.disabled = true;
    setAuthMessage("Sending sign-in link…", "info");
    try {
      const { error } = await withAuthTimeout(client.auth.signInWithOtp({
        email,
        options: { emailRedirectTo: window.location.href.split("#")[0] },
      }), 20000);
      if (error) throw error;
      setAuthMessage("Check your inbox for the sign-in link.", "success");
    } catch (error) {
      const rawMessage = String(error?.message || "");
      if (rawMessage === "AUTH_TIMEOUT") {
        setAuthMessage("Sending the sign-in link timed out. Check your connection and try again.", "error");
      } else {
        setAuthMessage(rawMessage || "Could not send the sign-in link. Check Supabase Auth settings and retry.", "error");
      }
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

  function applyFailureDetails(failure, details) {
    if (!details || typeof details !== "object") return failure;
    failure.details = details;
    if (details.conversationId) failure.conversationId = details.conversationId;
    if (details.clientId) failure.clientId = details.clientId;
    if (details.violationId) failure.violationId = details.violationId;
    if (details.requestId) failure.requestId = details.requestId;
    if (details.confidence !== undefined) failure.confidence = details.confidence;
    if (details.requiresReview !== undefined) failure.requiresReview = Boolean(details.requiresReview);
    if (details.action) failure.action = details.action;
    if (Array.isArray(details.flags)) failure.flags = details.flags;
    if (Array.isArray(details.categories)) failure.categories = details.categories;
    if (details.severity) failure.severity = details.severity;
    const warningNumber = Number(details.warningNumber ?? details.warning_number);
    if (Number.isFinite(warningNumber) && warningNumber > 0) failure.warningNumber = warningNumber;
    if (details.suspension) failure.suspension = details.suspension;
    if (details.permanent) failure.permanent = details.permanent;
    if (details.semanticCategory) failure.semanticCategory = details.semanticCategory;
    if (details.retryAfterSeconds !== undefined) failure.retryAfterSeconds = details.retryAfterSeconds;
    return failure;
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
      applyFailureDetails(failure, details);
      throw failure;
    }
    if (data && data.error) {
      const failure = new Error(data.error.message || "The request failed.");
      failure.code = data.error.code || "REQUEST_FAILED";
      applyFailureDetails(failure, data.error);
      throw failure;
    }
    return data;
  }

  function safeStamp(value) {
    return new Date(value).toLocaleString([], { month: "short", day: "numeric", hour: "numeric", minute: "2-digit" });
  }

  // AI conversation history is intentionally frontend-session only. Nothing is
  // read from or written to Supabase, so a reload starts a fresh conversation.
  async function refreshHistory() {
    return [];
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
    async createSupportRequest({ topic, priority, description, aiContext } = {}) {
      const user = await requireUser();
      if (!user) return null;
      const { data, error } = await client.rpc('create_support_request_v2', {
        p_category: String(topic || ''),
        p_subject: String(topic || ''),
        p_description: String(description || ''),
        p_priority: String(priority || 'Normal').toLowerCase(),
        p_ai_context: Object.assign({ source: 'lux_ai_assistant' }, aiContext || {}),
      });
      if (error) throw error;
      return data;
    },
    async getMySupportRequests() {
      const user = await requireUser();
      if (!user) return [];
      const { data, error } = await client.rpc('get_my_support_requests_v2', {});
      if (error) throw error;
      return Array.isArray(data && data.items) ? data.items : [];
    },
    async getSupportConversation(requestId) {
      const user = await requireUser();
      if (!user) return null;
      const { data, error } = await client.rpc('get_support_conversation', { p_request_id: requestId });
      if (error) throw error;
      return data;
    },
    async postSupportMessage(requestId, message, clientMessageId) {
      const user = await requireUser();
      if (!user) return null;
      const stableId = clientMessageId || (window.crypto && window.crypto.randomUUID ? window.crypto.randomUUID() : null);
      const { data, error } = await client.rpc('post_support_chat_message_v2', {
        p_request_id: requestId,
        p_message: String(message || ''),
        p_client_message_id: stableId,
      });
      if (error) throw error;
      return data;
    },
    async markSupportMessagesRead(requestId) {
      const user = await requireUser();
      if (!user) return null;
      const { data, error } = await client.rpc('mark_support_messages_read_v2', { p_request_id: requestId });
      if (error) throw error;
      return data;
    },
    async closeMySupportRequest(requestId) {
      const user = await requireUser();
      if (!user) return null;
      const { data, error } = await client.rpc('close_support_request_v2', { p_request_id: requestId });
      if (error) throw error;
      return data;
    },
    async submitSupportRating(requestId, rating, feedback) {
      const user = await requireUser();
      if (!user) return null;
      const { data, error } = await client.rpc('submit_support_rating_v2', {
        p_request_id: requestId,
        p_rating: Number(rating),
        p_feedback: String(feedback || ''),
      });
      if (error) throw error;
      return data;
    },
    subscribeMySupportRequests(userId, onChange) {
      if (!userId || typeof onChange !== 'function') return () => {};
      const channel = client.channel('human-support-user-' + userId + '-' + Math.random().toString(36).slice(2));
      channel.on('postgres_changes', {
        event: '*', schema: 'public', table: 'support_requests', filter: 'user_id=eq.' + userId,
      }, onChange);
      channel.subscribe();
      return () => { try { client.removeChannel(channel); } catch (_) {} };
    },
    subscribeSupportConversation(requestId, onChange) {
      if (!requestId || typeof onChange !== 'function') return () => {};
      const channel = client.channel('human-support-chat-' + requestId + '-' + Math.random().toString(36).slice(2));
      channel.on('postgres_changes', {
        event: '*', schema: 'public', table: 'support_chat_messages', filter: 'request_id=eq.' + requestId,
      }, onChange);
      channel.subscribe();
      return () => { try { client.removeChannel(channel); } catch (_) {} };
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
        p_conversation_id: null,
      });
      if (moderation.error) {
        const message = moderation.error.message || "";
        if (/ACCOUNT_PERMANENTLY_SUSPENDED/.test(message)) {
          const failure = new Error("Your account has been permanently suspended for serious or repeated violations of the Community Guidelines.");
          failure.code = "ACCOUNT_PERMANENTLY_SUSPENDED";
          failure.permanent = { reference_code: message.split(":")[1] || "BZ-PERM", irrevocable: true };
          throw failure;
        }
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
        const verdictCode = typeof verdict.code === "string" ? verdict.code : "";
        failure.code = verdictCode === "ACCOUNT_PERMANENTLY_SUSPENDED" || verdictCode === "ACCOUNT_SUSPENDED"
          ? verdictCode
          : "MODERATION_BLOCKED";
        failure.categories = verdictFlags;
        failure.flags = verdictFlags;
        failure.severity = verdict.severity || null;
        failure.warningNumber = Number(verdict.warning_number) > 0 ? Number(verdict.warning_number) : null;
        failure.clientId = verdict.client_id || moderationRequestId;
        failure.violationId = verdict.violation_id || null;
        failure.confidence = verdict.confidence ?? null;
        failure.requiresReview = Boolean(verdict.requires_review);
        failure.action = verdict.action || null;
        failure.suspension = verdict.suspension || null;
        failure.permanent = verdict.permanent || null;
        failure.verdict = verdict;
        throw failure;
      }
      // Only a bounded slice of the current browser-session conversation is
      // sent for context. It is not persisted by the Edge Function.
      const safeHistory = Array.isArray(options.history)
        ? options.history.slice(-12).map((message) => ({
            role: message && message.role === "assistant" ? "assistant" : "user",
            content: String(message && (message.content ?? message.text) || "").slice(0, 4000),
          })).filter((message) => message.content)
        : [];
      const localConversationId = conversationId || ("chat-" + Date.now());
      const result = await invoke("chat", {
        text,
        requestId,
        language: language || preferences.language || "en",
        history: safeHistory,
        // The active team scopes the assistant's account context. The Edge
        // Function still verifies ownership before using it.
        teamId: options && typeof options.teamId === "string" ? options.teamId : null,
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
            conversationId: localConversationId,
            response: "I can’t provide that response because it isn’t safe or appropriate. I can help with cricket, team formation, match rules, training, bookings or a respectful question instead."
          });
        }
      }
      return Object.assign({}, result, { conversationId: localConversationId });
    },
    // Conversation history is frontend-only; deletion is handled by the page.
    async deleteConversation() {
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
    if (eventType === "PASSWORD_RECOVERY" && user) {
      recoveryFlowActive = true;
      openAuth("", "reset-password");
      setAuthMessage("Enter your new password to finish resetting it.", "info");
    } else if (user && !(authMode === "reset-password" && recoveryFlowActive)) {
      closeAuth();
    }
    window.setTimeout(() => {
      const changeEvent = new CustomEvent("cric-auth-change", { detail: user });
      changeEvent.authEventType = eventType;
      window.dispatchEvent(changeEvent);
    }, 0);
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
