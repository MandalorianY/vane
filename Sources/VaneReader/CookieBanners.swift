import vane

extension SiteBoostScripts {
    /// Runs inside the main document's isolated Boost world. Keep the provider
    /// signature and the visible refusal wording as independent checks.
    static let cookieBanners = #"""
    const banners = (() => {
      const providers = [
        ['#onetrust-banner-sdk', '#onetrust-reject-all-handler'],
        ['#CybotCookiebotDialog', '#CybotCookiebotDialogBodyButtonDecline'],
        ['#didomi-notice', '#didomi-notice-disagree-button'],
        ['.cky-consent-container', '.cky-btn-reject'],
        ['.cmplz-cookiebanner', '.cmplz-deny'],
        ['#iubenda-cs-banner', '.iubenda-cs-reject-btn'],
        ['#qc-cmp2-container', '.qc-cmp2-summary-buttons button'],
        ['#usercentrics-root', '[data-testid="uc-deny-all-button"]'],
        ['#cookie-law-info-bar', '#cookie_action_close_header_reject'],
        ['#cookie-notice', '#cn-refuse-cookie'],
        ['#moove_gdpr_cookie_info_bar', '.moove-gdpr-infobar-reject-btn'],
        ['#tarteaucitronAlertBig', '#tarteaucitronAllDenied2'],
        ['#klaro', '.cm-btn-decline']
      ];
      const notices = '#cookie-notice,#cookie-banner,#cookie-law-info-bar,.cookie-banner,.cookie-notice,#cookies-banner';
      const roots = providers.map(p => p[0]).concat(notices).join(',');
      const refusals = new Set([
        'reject', 'reject all', 'reject all cookies', 'reject optional cookies', 'decline',
        'decline all', 'decline all cookies', 'necessary only', 'only necessary cookies',
        'essential cookies only', 'use necessary cookies only', 'continue without accepting',
        'refuser', 'tout refuser', 'refuser tout', 'continuer sans accepter', 'refuser tous les cookies',
        'alle ablehnen', 'ablehnen', 'nur notwendige cookies', 'rechazar todo', 'rechazar todas',
        'rechazar', 'rifiuta tutti', 'rifiuta', 'alles weigeren', 'weigeren', 'rejeitar todos',
        'recusar tudo', 'odrzuć wszystkie', 'avvisa alla', 'afvis alle', 'hylkää kaikki'
      ]);
      const clean = text => (text || '').trim().toLowerCase().replace(/\s+/g, ' ');
      const visible = el => {
        if (!el.isConnected || el.closest('[hidden],[inert],[aria-hidden="true"]')) return false;
        const r = el.getBoundingClientRect();
        if (r.width < 2 || r.height < 2 || r.bottom <= 0 || r.right <= 0 ||
            r.top >= innerHeight || r.left >= innerWidth) return false;
        return el.checkVisibility({opacityProperty:true, visibilityProperty:true});
      };
      const refusal = button => {
        if (!(button instanceof HTMLButtonElement) || button.form || button.matches(':disabled,[popovertarget],[commandfor]') ||
            button.closest('a,form,[aria-disabled="true"]') || !visible(button)) return false;
        const text = clean(button.innerText);
        if (!refusals.has(text) || clean(button.textContent) !== text) return false;
        for (const attr of ['aria-label','title']) {
          if (button.hasAttribute(attr) && !refusals.has(clean(button.getAttribute(attr)))) return false;
        }
        if (button.hasAttribute('aria-labelledby') || button.hasAttribute('formaction')) return false;
        const r = button.getBoundingClientRect();
        const root = button.getRootNode(), x = r.x + r.width / 2, y = r.y + r.height / 2;
        if (root.host && document.elementFromPoint(x, y) !== root.host) return false;
        const hit = root.elementFromPoint(x, y);
        return hit && button.contains(hit);
      };
      const controls = 'a,button,form,input,select,textarea,iframe,[role=button],[role=link],[role=menuitem],[onclick],[tabindex],[contenteditable],dialog,main';
      const interactive = host => host.matches(controls) || host.querySelector(controls) ||
        host.closest('dialog,[aria-modal=true],[role=dialog],form,a,button');
      let mode = '', observer, timer, expiry, hidden, clicked = false, status = '';
      let manual = false, waiting = false, remaining = 0;
      const takeOver = event => {
        if (!event.isTrusted || !observer || !event.composedPath().some(el => el instanceof Element && el.matches(roots))) return;
        manual = true; stop(); report('review');
      };
      const report = value => {
        if (status !== value) { status = value; post('cookieBanner', {status}); }
      };
      const stop = () => {
        observer?.disconnect(); observer = null;
        window.removeEventListener('pointerdown', takeOver, true);
        window.removeEventListener('keydown', takeOver, true);
        clearTimeout(timer); clearTimeout(expiry); timer = null;
      };
      const restore = () => {
        hidden?.watch.disconnect();
        if (hidden && hidden.style.getPropertyValue('display') === 'none') {
          hidden.style.setProperty('display', hidden.value, hidden.priority);
        }
        hidden = null;
      };
      const scan = () => {
        timer = null;
        if (!observer || !alive || !document.body || document.hidden) return;
        if (--remaining < 0) { stop(); return; }
        let needsReview = false;
        for (const host of document.querySelectorAll(roots)) {
          if (host === document.body || host === document.documentElement) continue;
          const root = host.shadowRoot || host;
          const provider = providers.find(p => host.matches(p[0]));
          if (mode === 'reject' && provider && !clicked) {
            if (host.shadowRoot) observer.observe(root, options);
            const buttons = Array.from(root.querySelectorAll(provider[1])).filter(refusal);
            if (buttons.length === 1) {
              clicked = true; stop();
              buttons[0].click();
              report('clicked');
              return;
            }
          }
          if (!visible(host)) continue;
          // Only hide small, passive edge notices. Never unlock the page,
          // dismiss a paywall, or conceal a form or consent decision.
          const rect = host.getBoundingClientRect();
          if (host.matches(notices) && !host.shadowRoot && getComputedStyle(host).position === 'fixed' &&
              rect.height < innerHeight * 0.35 && (rect.top < 40 || rect.bottom > innerHeight - 40) &&
              !interactive(host) &&
              !document.querySelector('dialog[open],[aria-modal=true]') &&
              ![document.body, document.documentElement].some(el => ['hidden','clip'].includes(getComputedStyle(el).overflowY)) &&
              /\bcookies?\b/i.test(host.innerText)) {
            const style = host.style;
            const watch = new MutationObserver(() => {
              if (interactive(host) || !host.matches(notices) || !/\bcookies?\b/i.test(host.textContent)) {
                restore(); report('review');
              }
            });
            hidden = {style, watch, value:style.getPropertyValue('display'), priority:style.getPropertyPriority('display')};
            watch.observe(host, {subtree:true, childList:true, characterData:true, attributes:true,
              attributeFilter:['role','aria-modal','onclick','tabindex','contenteditable','class','id']});
            style.setProperty('display', 'none', 'important');
            stop(); report('hidden'); return;
          }
          needsReview = true;
        }
        report(needsReview ? 'review' : '');
      };
      const options = {childList:true, subtree:true, attributes:true,
        attributeFilter:['class','id','hidden','aria-hidden','disabled']};
      const schedule = () => {
        if (observer && timer == null) timer = setTimeout(scan, 120);
      };
      const start = () => {
        if (!waiting || document.hidden || !alive) return;
        waiting = false;
        observer = new MutationObserver(records => {
          if (timer != null) return;
          for (const change of records) {
            if (change.target.getRootNode() !== document || change.target.closest?.(roots) ||
                (status === 'review' && change.removedNodes.length)) return schedule();
            for (const node of change.addedNodes) {
              if (node instanceof Element && (node.matches(roots) || node.querySelector(roots))) return schedule();
            }
          }
        });
        observer.observe(document, options);
        window.addEventListener('pointerdown', takeOver, true);
        window.addEventListener('keydown', takeOver, true);
        schedule();
        expiry = setTimeout(stop, 20000);
      };
      const visibility = () => {
        if (document.hidden && observer) { stop(); waiting = true; }
        else start();
      };
      const set = next => {
        if (!next || next === mode) return;
        stop(); restore(); mode = next; waiting = false;
        if (clicked) { report('clicked'); return; }
        report('');
        if (next === 'off' || manual) return;
        remaining = 24; waiting = true; start();
      };
      const suspend = () => { stop(); restore(); mode = ''; status = ''; waiting = false; };
      return {set, suspend, visibility};
    })();
    document.addEventListener('visibilitychange', banners.visibility);
    """#
}
