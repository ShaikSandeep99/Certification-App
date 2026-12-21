/*
 * Certification Hub - employee site (Salesforce Site, Visualforce, guest access).
 * Plain JavaScript. Talks to Salesforce only through CertHubSiteController remote actions.
 * Security rules (SDD 7.2):
 *  - sign-in is email + password; passwords are sent only to the server and never stored in the browser
 *  - the session token lives in sessionStorage only (cleared when the tab closes) and is sent with every call
 *  - all dynamic text is written with textContent (never innerHTML)
 *  - voucher codes are never requested or shown here
 */
(function () {
    'use strict';

    var root = document.getElementById('ch-root');
    if (!root) { return; }

    var ACTIONS = {};
    ['signIn', 'requestReset', 'resetPassword', 'changePassword', 'logout', 'getHome', 'getCatalog', 'getRequestPreview', 'submitRequest',
        'cancelRequest', 'scheduleExam', 'getMyCertifications', 'recordResult', 'addCertification',
        'recordMaintenance', 'uploadProof'].forEach(function (name) {
        var attr = 'data-action-' + name.replace(/[A-Z]/g, function (c) { return '-' + c.toLowerCase(); });
        ACTIONS[name] = root.getAttribute(attr);
    });

    var TOKEN_KEY = 'certhub.token';
    var NAME_KEY = 'certhub.firstName';
    var MUST_KEY = 'certhub.mustChange';
    var MIN_LEN = parseInt(root.getAttribute('data-password-min-length'), 10) || 10;
    var state = { home: null, catalog: null, certs: null, flash: null };

    // ---------------------------------------------------------------- DOM helpers (textContent only)
    function el(tag, attrs) {
        var node = document.createElement(tag);
        if (attrs) {
            Object.keys(attrs).forEach(function (k) {
                var v = attrs[k];
                if (v === null || v === undefined || v === false) { return; }
                if (k === 'text') { node.textContent = v; }
                else if (k === 'cls') { node.className = v; }
                else if (k.indexOf('on') === 0 && typeof v === 'function') { node.addEventListener(k.substring(2), v); }
                else if (k === 'value') { node.value = v; }
                else if (k === 'checked') { node.checked = !!v; }
                else if (k === 'disabled') { node.disabled = !!v; }
                else { node.setAttribute(k, v === true ? '' : String(v)); }
            });
        }
        for (var i = 2; i < arguments.length; i++) { append(node, arguments[i]); }
        return node;
    }

    function append(node, child) {
        if (child === null || child === undefined || child === false) { return; }
        if (Array.isArray(child)) { child.forEach(function (c) { append(node, c); }); return; }
        if (typeof child === 'string' || typeof child === 'number') { node.appendChild(document.createTextNode(String(child))); return; }
        node.appendChild(child);
    }

    function clear(node) { while (node.firstChild) { node.removeChild(node.firstChild); } }

    function render(view) { clear(root); append(root, view); window.scrollTo(0, 0); }

    function field(id, label, input, hint) {
        return el('div', { cls: 'field' }, el('label', { 'for': id, text: label }), input, hint ? el('div', { cls: 'muted', text: hint }) : null);
    }

    function kv(label, value) {
        return el('div', { cls: 'kv' }, el('div', { cls: 'lbl', text: label }), el('div', { cls: 'v', text: value || '-' }));
    }

    function badge(text, color) { return el('span', { cls: 'b b-' + (color || 'gray'), text: text }); }

    function note(kind, strong, text, list) {
        return el('div', { cls: 'note n-' + kind, role: kind === 'err' ? 'alert' : null },
            strong ? el('strong', { text: strong + ' ' }) : null, text || '',
            list && list.length ? el('ul', null, list.map(function (t) { return el('li', { text: t }); })) : null);
    }

    function checkLine(passed, text) {
        return el('div', { cls: 'check' },
            el('span', { cls: passed ? 'ok' : 'bad', 'aria-hidden': 'true', text: passed ? '✓' : '✕' }),
            el('span', null, el('span', { cls: 'sr', text: passed ? 'Passed: ' : 'Failed: ' }), text));
    }

    var STATUS_COLOR = {
        'Submitted': 'blue', 'Approved': 'green', 'Voucher Assigned': 'purple', 'Exam Scheduled': 'indigo',
        'Completed': 'gray', 'Rejected': 'red', 'Cancelled': 'gray', 'Voucher Expired (Unused)': 'amber',
        'Planned': 'indigo', 'Passed': 'green', 'Failed': 'red', 'Expired': 'amber', 'Requested': 'blue'
    };

    // ---------------------------------------------------------------- remoting
    function token() { return read(TOKEN_KEY); }

    var memory = {};
    function store(key, value) {
        try {
            if (value === null || value === undefined) { window.sessionStorage.removeItem(key); } else { window.sessionStorage.setItem(key, value); }
        } catch (e) { /* storage unavailable: keep it for this page only */ }
        if (value === null || value === undefined) { delete memory[key]; } else { memory[key] = value; }
    }
    function read(key) {
        try { var v = window.sessionStorage.getItem(key); if (v !== null) { return v; } } catch (e) { /* ignore */ }
        return memory.hasOwnProperty(key) ? memory[key] : null;
    }

    function setSession(t, firstName, mustChange) {
        store(TOKEN_KEY, t || null);
        store(NAME_KEY, t ? (firstName || '') : null);
        store(MUST_KEY, t && mustChange ? '1' : null);
    }
    function mustChange() { return read(MUST_KEY) === '1'; }

    function call(action) {
        var args = Array.prototype.slice.call(arguments, 1);
        return new Promise(function (resolve, reject) {
            if (!window.Visualforce || !ACTIONS[action]) { reject({ code: 'ERROR', message: 'The site is not available right now.' }); return; }
            var params = [ACTIONS[action]].concat(args).concat([function (result, event) {
                if (!event || !event.status) {
                    reject({ code: 'NETWORK', message: 'We could not reach the server. Check your connection and try again.' });
                    return;
                }
                var res;
                try { res = typeof result === 'string' ? JSON.parse(result) : result; } catch (e) { res = null; }
                if (!res) { reject({ code: 'ERROR', message: 'Unexpected response. Please try again.' }); return; }
                if (!res.ok) {
                    if (res.code === 'SESSION') { setSession(null); showSignedOut(res.message); }
                    else if (res.code === 'PASSWORD_CHANGE') { store(MUST_KEY, '1'); showChangePassword(true); }
                    reject(res);
                    return;
                }
                resolve(res.data);
            }, { escape: false, buffer: false, timeout: 120000 }]);
            window.Visualforce.remoting.Manager.invokeAction.apply(window.Visualforce.remoting.Manager, params);
        });
    }

    /** Navigate and show a one-time message on the next screen (avoids double rendering on hashchange). */
    function navigate(hash, flash) {
        state.flash = flash || null;
        if (location.hash === hash) { route(); } else { location.hash = hash; }
    }

    function takeFlash(explicit) {
        var f = explicit || state.flash || null;
        state.flash = null;
        return f;
    }

    function busy(button, text) {
        if (!button) { return function () {}; }
        var old = button.textContent;
        button.disabled = true;
        button.textContent = text || 'Please wait…';
        return function () { button.disabled = false; button.textContent = old; };
    }

    function errorBox(container, err) {
        clear(container);
        if (!err || err.code === 'SESSION' || err.code === 'PASSWORD_CHANGE') { return; }
        var failed = err.data && err.data.failedRules;
        if (failed && failed.length) {
            append(container, note('err', err.message || 'We can\'t submit this request.', '', failed.map(function (r) { return r.message; })));
        } else {
            append(container, note('err', null, err.message || 'Something went wrong.'));
        }
        container.scrollIntoView({ behavior: 'smooth', block: 'center' });
    }

    // ---------------------------------------------------------------- layout
    function brand() {
        return el('div', { cls: 'brand' }, el('div', { cls: 'logo', 'aria-hidden': 'true', text: 'CH' }),
            el('div', { style: 'display:flex;flex-direction:column' }, el('span', { cls: 'brand-name', text: 'Certification Hub' })));
    }

    function shell(active, content) {
        var home = state.home;
        var initials = home ? home.initials : '';
        function link(id, label, hash) {
            return el('a', { href: hash, cls: active === id ? 'on' : null, 'aria-current': active === id ? 'page' : null, text: label });
        }
        var header = el('header', { cls: 'hdr' }, el('div', { cls: 'hdr-in' },
            brand(),
            el('nav', { cls: 'nav', 'aria-label': 'Main' },
                link('home', 'My Requests', '#home'), link('catalog', 'Catalog', '#catalog'), link('certs', 'My Certifications', '#certs')),
            el('div', { cls: 'user' },
                el('a', { href: '#password', cls: active === 'password' ? 'on' : null, text: 'Change password' }),
                el('a', { href: '#', onclick: function (e) { e.preventDefault(); signOut(); }, text: 'Sign out' }),
                el('div', { cls: 'avatar', 'aria-label': home ? home.fullName : '', text: initials }))));
        var main = el('main', { cls: 'main', id: 'main' }, content);
        var footer = el('footer', { cls: 'ftr', text: 'Need help? Contact your Coordinator. Voucher codes are only ever sent by email.' });
        return el('div', { cls: 'app' }, header, main, footer);
    }

    function loading(active) {
        render(shell(active, el('div', { cls: 'loading', text: 'Loading…' })));
    }

    function failPage(active, err) {
        render(shell(active, [note('err', 'Something went wrong.', err && err.message ? err.message : 'Please try again in a few minutes.'),
            el('div', null, el('a', { href: '#home', cls: 'btn btn-s', text: 'Back to My Requests' }))]));
    }

    // ---------------------------------------------------------------- sign in (email + password)
    var EMAIL_RE = /^[^@\s]+@[^@\s]+\.[^@\s]+$/;

    function passwordInput(id, autocomplete) {
        var input = el('input', { id: id, cls: 'inp', type: 'password', autocomplete: autocomplete, maxlength: '128', spellcheck: 'false' });
        var toggle = el('button', { type: 'button', cls: 'btn btn-s', 'aria-controls': id, 'aria-pressed': 'false', text: 'Show',
            style: 'flex:0 0 auto', onclick: function () {
                var show = input.type === 'password';
                input.type = show ? 'text' : 'password';
                toggle.textContent = show ? 'Hide' : 'Show';
                toggle.setAttribute('aria-pressed', show ? 'true' : 'false');
            } });
        return { input: input, node: el('div', { style: 'display:flex;gap:8px;align-items:stretch' }, input, toggle) };
    }

    /** Live password rules (same rules as the server). current may be null. */
    function passwordRules(pw, confirm, current) {
        var box = el('div', { 'aria-live': 'polite' });
        function problems() {
            var v = pw.value || '';
            return [
                { ok: v.length >= MIN_LEN, text: 'At least ' + MIN_LEN + ' characters' },
                { ok: /[A-Za-z]/.test(v) && /[0-9]/.test(v), text: 'At least one letter and one number' },
                { ok: !current || !v || v !== current.value, text: 'Different from your current password' },
                { ok: !!v && v === confirm.value, text: 'Both new passwords match' }
            ];
        }
        function draw() { clear(box); problems().forEach(function (p) { append(box, checkLine(p.ok, p.text)); }); }
        [pw, confirm].concat(current ? [current] : []).forEach(function (i) { i.addEventListener('input', draw); });
        draw();
        return {
            node: box,
            failed: function () { return problems().filter(function (p) { return !p.ok; }).map(function (p) { return p.text; }); }
        };
    }

    function centered(card) { return el('div', { cls: 'center' }, brand(), card, footerNote()); }

    function afterSignIn(d) {
        setSession(d.token, d.firstName, d.mustChangePassword);
        state = { home: null, catalog: null, certs: null, flash: state.flash || null };
        if (d.mustChangePassword) { showChangePassword(true); return; }
        if (!location.hash || location.hash === '#password') { location.hash = '#home'; }
        route();
    }

    function showLogin(message, emailValue) {
        var errBox = el('div');
        var email = el('input', { id: 'ch-email', cls: 'inp', type: 'email', autocomplete: 'username', required: true, value: emailValue || '' });
        var pw = passwordInput('ch-password', 'current-password');
        var signBtn = el('button', { type: 'submit', cls: 'btn btn-p btn-w', text: 'Sign in' });
        var form = el('form', { novalidate: true, onsubmit: function (e) {
            e.preventDefault();
            var value = (email.value || '').trim();
            if (!EMAIL_RE.test(value)) { errorBox(errBox, { message: 'Enter your company email address.' }); return; }
            if (!pw.input.value) { errorBox(errBox, { message: 'Enter your password.' }); return; }
            var done = busy(signBtn, 'Signing in…');
            call('signIn', value, pw.input.value).then(afterSignIn, function (err) { done(); pw.input.value = ''; errorBox(errBox, err); pw.input.focus(); });
        } },
            el('div', { cls: 'card narrow' },
                el('h1', { cls: 'h1', style: 'font-size:24px', text: 'Sign in' }),
                el('div', { cls: 'muted', text: 'Use your company email and your Certification Hub password. New here? Use the temporary password from your welcome email.' }),
                message ? note('info', null, message) : null,
                errBox,
                field('ch-email', 'Company email', email),
                field('ch-password', 'Password', pw.node),
                signBtn,
                el('a', { href: '#', onclick: function (e) { e.preventDefault(); showForgot((email.value || '').trim()); }, text: 'Forgot password?' })));
        render(centered(form));
        (emailValue ? pw.input : email).focus();
    }

    /** Forgot password, step 1 of 2: ask for a reset code. */
    function showForgot(emailValue) {
        var errBox = el('div');
        var email = el('input', { id: 'ch-email', cls: 'inp', type: 'email', autocomplete: 'username', value: emailValue || '' });
        var sendBtn = el('button', { type: 'submit', cls: 'btn btn-p btn-w', text: 'Send reset code' });
        var form = el('form', { novalidate: true, onsubmit: function (e) {
            e.preventDefault();
            var value = (email.value || '').trim();
            if (!EMAIL_RE.test(value)) { errorBox(errBox, { message: 'Enter your company email address.' }); return; }
            var done = busy(sendBtn, 'Sending…');
            call('requestReset', value).then(function (d) { showReset(value, d.message); }, function (err) { done(); errorBox(errBox, err); });
        } },
            el('div', { cls: 'card narrow' },
                el('div', { cls: 'lbl', text: 'Reset password · Step 1 of 2' }),
                el('h1', { cls: 'h1', style: 'font-size:22px', text: 'Forgot your password?' }),
                el('div', { cls: 'muted', text: 'Enter your company email. We will email you a 6-digit code to set a new password.' }),
                errBox,
                field('ch-email', 'Company email', email),
                sendBtn,
                el('a', { href: '#', onclick: function (e) { e.preventDefault(); showLogin(null, (email.value || '').trim()); }, text: 'Back to sign in' })));
        render(centered(form));
        email.focus();
    }

    /** Forgot password, step 2 of 2: code plus new password. */
    function showReset(emailValue, message) {
        var errBox = el('div');
        var code = el('input', { id: 'ch-code', cls: 'inp code-inp', type: 'text', inputmode: 'numeric', autocomplete: 'one-time-code', maxlength: '7' });
        var pw = passwordInput('ch-new', 'new-password');
        var confirm = passwordInput('ch-confirm', 'new-password');
        var rules = passwordRules(pw.input, confirm.input, null);
        var saveBtn = el('button', { type: 'submit', cls: 'btn btn-p btn-w', text: 'Set new password and sign in' });
        var resend = el('button', { type: 'button', cls: 'btn btn-s btn-w', text: 'Send a new code', onclick: function () {
            var done = busy(resend, 'Sending…');
            call('requestReset', emailValue).then(function (d) { done(); clear(errBox); append(errBox, note('info', null, d.message)); }, function (err) { done(); errorBox(errBox, err); });
        } });
        var form = el('form', { novalidate: true, onsubmit: function (e) {
            e.preventDefault();
            var v = (code.value || '').replace(/\D/g, '');
            if (v.length !== 6) { errorBox(errBox, { message: 'Enter the 6-digit code from the email.' }); return; }
            var failed = rules.failed();
            if (failed.length) { errorBox(errBox, { message: 'Your new password does not meet these rules: ' + failed.join('; ') + '.' }); return; }
            var done = busy(saveBtn, 'Saving…');
            call('resetPassword', emailValue, v, pw.input.value).then(function (d) {
                state.flash = 'Your password was changed.';
                afterSignIn(d);
            }, function (err) { done(); errorBox(errBox, err); });
        } },
            el('div', { cls: 'card narrow' },
                el('div', { cls: 'lbl', text: 'Reset password · Step 2 of 2' }),
                el('h1', { cls: 'h1', style: 'font-size:22px', text: 'Set a new password' }),
                note('info', null, message || 'If this email is registered, a code has been sent.'),
                el('div', { cls: 'muted', text: 'Sent to ' + emailValue + '. The code is valid for 3 minutes and can be used once.' }),
                errBox,
                field('ch-code', '6-digit code', code),
                field('ch-new', 'New password', pw.node),
                field('ch-confirm', 'Confirm new password', confirm.node),
                rules.node,
                saveBtn, resend,
                el('a', { href: '#', onclick: function (e) { e.preventDefault(); showLogin(null, emailValue); }, text: 'Back to sign in' })));
        render(centered(form));
        code.focus();
    }

    /** firstLogin: the temporary password was just used, so only the new password is asked for (S03). */
    function showChangePassword(firstLogin) {
        var errBox = el('div');
        var current = firstLogin ? null : passwordInput('ch-current', 'current-password');
        var pw = passwordInput('ch-new', 'new-password');
        var confirm = passwordInput('ch-confirm', 'new-password');
        var rules = passwordRules(pw.input, confirm.input, current ? current.input : null);
        var saveBtn = el('button', { type: 'submit', cls: 'btn btn-p' + (firstLogin ? ' btn-w' : ''), text: firstLogin ? 'Save password and continue' : 'Change password' });
        var form = el('form', { novalidate: true, onsubmit: function (e) {
            e.preventDefault();
            if (current && !current.input.value) { errorBox(errBox, { message: 'Enter your current password.' }); return; }
            var failed = rules.failed();
            if (failed.length) { errorBox(errBox, { message: 'Your new password does not meet these rules: ' + failed.join('; ') + '.' }); return; }
            var done = busy(saveBtn, 'Saving…');
            call('changePassword', token(), current ? current.input.value : '', pw.input.value).then(function () {
                store(MUST_KEY, null);
                navigate('#home', 'Your password was changed.');
            }, function (err) { done(); if (err.code !== 'PASSWORD_CHANGE') { errorBox(errBox, err); } });
        } },
            el('div', { cls: 'card narrow' },
                el('div', { cls: 'lbl', text: firstLogin ? 'First sign-in' : 'Your account' }),
                el('h1', { cls: 'h1', style: 'font-size:22px', text: firstLogin ? 'Set your own password' : 'Change password' }),
                el('div', { cls: 'muted', text: firstLogin
                    ? 'You signed in with a temporary password. Choose your own password to continue.'
                    : 'After the change you stay signed in here and are signed out everywhere else.' }),
                errBox,
                current ? field('ch-current', 'Current password', current.node) : null,
                field('ch-new', 'New password', pw.node),
                field('ch-confirm', 'Confirm new password', confirm.node),
                rules.node,
                saveBtn,
                firstLogin ? el('a', { href: '#', onclick: function (e) { e.preventDefault(); signOut(); }, text: 'Sign out' }) : null));
        if (firstLogin) { render(centered(form)); } else { render(shell('password', form)); }
        (current ? current.input : pw.input).focus();
    }

    function footerNote() { return el('div', { style: 'font-size:12px;color:#4B5563', text: 'Secure site · HTTPS · Need help? Contact your Coordinator.' }); }

    function showSignedOut(message) {
        render(el('div', { cls: 'center' }, brand(),
            el('div', { cls: 'card narrow' },
                el('h1', { cls: 'h1', style: 'font-size:22px', text: 'You’ve been signed out' }),
                el('div', { style: 'font-size:15px', text: message || 'For your security we sign you out after 30 minutes without activity, after 8 hours, or when you choose Sign out.' }),
                el('button', { type: 'button', cls: 'btn btn-p btn-w', text: 'Sign in again', onclick: function () { showLogin(); } })),
            footerNote()));
    }

    function signOut() {
        var t = token();
        setSession(null);
        state = { home: null, catalog: null, certs: null, flash: null };
        if (t) { call('logout', t).then(function () {}, function () {}); }
        try { window.history.replaceState(null, '', window.location.pathname + window.location.search); } catch (e) { /* ignore */ }
        showSignedOut('You have signed out.');
    }

    // ---------------------------------------------------------------- My Requests (home)
    function loadHome() {
        return call('getHome', token()).then(function (h) { state.home = h; return h; });
    }

    function showHome(flash) {
        flash = takeFlash(flash);
        loading('home');
        loadHome().then(function (h) { renderHome(h, flash); }, function (err) { if (err.code !== 'SESSION') { failPage('home', err); } });
    }

    function renderHome(h, flash) {
        var errBox = el('div');
        var parts = [];
        parts.push(el('div', { style: 'display:flex;flex-wrap:wrap;justify-content:space-between;align-items:flex-end;gap:12px' },
            el('div', null, el('h1', { cls: 'h1', text: 'Hello, ' + h.firstName }), el('div', { cls: 'muted', text: 'Your voucher requests and what to do next.' })),
            el('a', { href: '#catalog', cls: 'btn btn-p', text: 'Request a voucher' })));
        if (flash) { parts.push(note('ok', null, flash)); }
        parts.push(errBox);
        (h.actions || []).forEach(function (a) {
            var bits = a.split('|');
            var target = bits[1] === 'certs' ? '#certs' : '#schedule/' + bits[1];
            parts.push(el('div', { cls: 'note n-warn' }, el('strong', { text: 'Action needed: ' }), bits[0] + ' ',
                el('a', { href: target, text: bits[1] === 'certs' ? 'Record result' : 'Schedule your exam' })));
        });
        parts.push(el('div', { cls: 'stats' },
            el('div', { cls: 'card', style: 'gap:6px' }, el('div', { cls: 'lbl', text: 'FY ' + h.financialYear + ' vouchers' }),
                el('div', { cls: 'big', text: h.vouchersUsed + ' of ' + h.vouchersAllowed + ' used' }), el('div', { cls: 'muted', text: 'Year runs ' + h.fyRange })),
            el('div', { cls: 'card', style: 'gap:6px' }, el('div', { cls: 'lbl', text: 'Eligibility' }),
                el('div', { style: 'font-size:16px;font-weight:600;color:' + (h.canRequest ? '#14532D' : '#7F1D1D'), text: h.canRequest ? 'You can request a voucher' : 'Not eligible right now' }),
                el('div', { cls: 'muted', text: h.eligibilitySummary }),
                (h.eligibilityIssues || []).map(function (t) { return el('div', { cls: 'muted', text: t }); })),
            el('div', { cls: 'card', style: 'gap:6px' }, el('div', { cls: 'lbl', text: 'Your Coordinator' }),
                el('div', { style: 'font-size:16px;font-weight:600', text: h.coordinatorName }), el('div', { cls: 'muted', text: 'Approves requests and assigns vouchers' }))));
        var rows = (h.requests || []).map(function (r) {
            var action = null;
            if (r.canSchedule) {
                action = el('a', { href: '#schedule/' + r.id, cls: 'btn btn-p btn-sm', text: r.status === 'Exam Scheduled' ? 'Change date' : 'Schedule exam' });
            } else if (r.canCancel) {
                action = el('button', { type: 'button', cls: 'btn btn-s btn-sm', text: 'Cancel', onclick: function () { confirmCancel(r, errBox); } });
            } else if (r.status === 'Completed') {
                action = el('a', { href: '#certs', text: 'View certification' });
            }
            return el('tr', null,
                el('td', null, el('strong', { text: r.requestNumber })),
                el('td', { text: r.certification }),
                el('td', { text: r.raised + (r.financialYear ? ' · FY ' + r.financialYear : '') }),
                el('td', null, badge(r.status, STATUS_COLOR[r.status])),
                el('td', { text: r.voucherType || '-' }),
                el('td', { text: r.yourShare || '-' }),
                el('td', { text: r.details }),
                el('td', null, action));
        });
        parts.push(el('div', { cls: 'card' }, el('h2', { cls: 'h2', text: 'My requests (' + rows.length + ')' }),
            rows.length ? el('div', { cls: 'scroll' }, el('table', null,
                el('thead', null, el('tr', null, ['Request', 'Certification', 'Raised', 'Status', 'Voucher type', 'Your share', 'Details', 'Action'].map(function (t) { return el('th', { text: t }); }))),
                el('tbody', null, rows))) : el('div', { cls: 'muted', text: 'You have no requests yet. Open the Catalog to request a voucher.' }),
            el('div', { cls: 'muted', text: 'You can cancel a request while it is Submitted or Approved. Voucher codes are only sent by email and never shown here.' })));
        render(shell('home', parts));
    }

    function confirmCancel(r, errBox) {
        var reason = el('textarea', { id: 'ch-reason', cls: 'ta', rows: '3', maxlength: '255' });
        var yes = el('button', { type: 'button', cls: 'btn btn-p', text: 'Cancel request' });
        var overlay = el('div', { cls: 'overlay', role: 'dialog', 'aria-modal': 'true', 'aria-label': 'Cancel request' },
            el('div', { cls: 'card' },
                el('h2', { cls: 'h2', text: 'Cancel ' + r.requestNumber + '?' }),
                el('div', { text: r.certification }),
                field('ch-reason', 'Reason (optional)', reason),
                el('div', { cls: 'row-actions' }, yes, el('button', { type: 'button', cls: 'btn btn-s', text: 'Keep request', onclick: function () { overlay.remove(); } }))));
        yes.addEventListener('click', function () {
            var done = busy(yes, 'Cancelling…');
            call('cancelRequest', token(), r.id, reason.value).then(function (h) {
                overlay.remove(); state.home = h; renderHome(h, 'Request ' + r.requestNumber + ' was cancelled.');
            }, function (err) { done(); overlay.remove(); errorBox(errBox, err); });
        });
        document.body.appendChild(overlay);
        reason.focus();
    }

    // ---------------------------------------------------------------- Catalog
    function showCatalog() {
        loading('catalog');
        Promise.all([state.home ? Promise.resolve(state.home) : loadHome(), call('getCatalog', token())]).then(function (res) {
            state.catalog = res[1];
            renderCatalog(res[1]);
        }, function (err) { if (err.code !== 'SESSION') { failPage('catalog', err); } });
    }

    function options(values, allLabel) {
        return [el('option', { value: '', text: allLabel })].concat(values.map(function (v) { return el('option', { value: v, text: v }); }));
    }

    function uniq(items, key) {
        var seen = {}; var out = [];
        items.forEach(function (i) { var v = i[key]; if (v && !seen[v]) { seen[v] = true; out.push(v); } });
        return out.sort();
    }

    function renderCatalog(items) {
        var q = el('input', { id: 'ch-q', cls: 'inp', type: 'search', placeholder: 'Certification name' });
        var vendor = el('select', { id: 'ch-v', cls: 'inp' }, options(uniq(items, 'vendor'), 'All vendors'));
        var family = el('select', { id: 'ch-f', cls: 'inp' }, options(uniq(items, 'family'), 'All families'));
        var level = el('select', { id: 'ch-l', cls: 'inp' }, options(uniq(items, 'level'), 'All levels'));
        var grid = el('div', { cls: 'cards' });
        function draw() {
            clear(grid);
            var text = (q.value || '').toLowerCase();
            var shown = items.filter(function (i) {
                return (!text || i.name.toLowerCase().indexOf(text) >= 0) && (!vendor.value || i.vendor === vendor.value) &&
                    (!family.value || i.family === family.value) && (!level.value || i.level === level.value);
            });
            if (!shown.length) { append(grid, el('div', { cls: 'muted', text: 'No certifications match your filters.' })); }
            shown.forEach(function (i) {
                var action;
                if (i.state === 'completed') { action = badge('Completed', 'green'); }
                else if (i.state === 'inProgress') { action = badge('Request in progress', 'purple'); }
                else if (i.state === 'needsPrereq') { action = el('span', { cls: 'btn btn-d btn-sm', 'aria-disabled': 'true', text: 'Needs prerequisite' }); }
                else { action = el('a', { href: '#request/' + i.id, cls: 'btn btn-p btn-sm', text: 'Request voucher' }); }
                append(grid, el('div', { cls: 'card', style: 'gap:10px' },
                    el('div', { style: 'font-weight:600;font-size:15px', text: i.name }),
                    el('div', null, badge(i.vendor || 'Other', 'gray'), i.level ? el('span', { cls: 'b b-out', text: i.level }) : null),
                    el('div', { cls: 'muted', text: 'Validity: ' + i.validity + ' · Cost: ' + i.cost }),
                    el('div', { cls: 'muted', text: i.prerequisite ? 'Prerequisite: ' + i.prerequisite + (i.prerequisiteMet ? ' ✓' : ' (not yet passed)') : 'No prerequisite' }),
                    i.description ? el('div', { cls: 'muted', text: i.description }) : null,
                    el('div', { style: 'margin-top:auto' }, action)));
            });
        }
        [q, vendor, family, level].forEach(function (c) { c.addEventListener('input', draw); c.addEventListener('change', draw); });
        draw();
        render(shell('catalog', [
            el('div', null, el('h1', { cls: 'h1', text: 'Certification catalog' }), el('div', { cls: 'muted', text: 'Active certifications only.' })),
            el('div', { cls: 'card', style: 'flex-direction:row;flex-wrap:wrap;align-items:flex-end;gap:16px;padding:16px 20px' },
                el('div', { style: 'flex:2 1 260px' }, field('ch-q', 'Search', q)),
                el('div', { style: 'flex:1 1 160px' }, field('ch-v', 'Vendor', vendor)),
                el('div', { style: 'flex:1 1 160px' }, field('ch-f', 'Product family', family)),
                el('div', { style: 'flex:1 1 160px' }, field('ch-l', 'Level', level))),
            grid]));
    }

    // ---------------------------------------------------------------- Request form
    function showRequest(certId) {
        loading('catalog');
        Promise.all([state.home ? Promise.resolve(state.home) : loadHome(), call('getRequestPreview', token(), certId)]).then(function (res) {
            renderRequest(res[1]);
        }, function (err) { if (err.code !== 'SESSION') { failPage('catalog', err); } });
    }

    function renderRequest(p) {
        var errBox = el('div');
        if (!p.eligible) {
            append(errBox, note('err', 'You can\'t request this voucher yet.', '', p.failedRules.map(function (r) { return r.message; })));
        }
        var date = el('input', { id: 'ch-date', cls: 'inp', type: 'date', min: p.todayIso });
        var just = el('textarea', { id: 'ch-just', cls: 'ta', rows: '4', maxlength: '2000' });
        var decl = el('input', { type: 'checkbox', id: 'ch-decl', style: 'width:20px;height:20px;margin-top:2px' });
        var submit = el('button', { type: 'button', cls: 'btn btn-p', text: 'Submit request', disabled: !p.eligible });
        var details = el('div', { cls: 'card' }, el('h2', { cls: 'h2', text: 'Your details' }),
            el('div', { cls: 'muted', text: 'Filled from the employee master. Ask HR if something is wrong.' }),
            el('div', { cls: 'grid' }, kv('Employee', p.employeeName), kv('Department', p.department), kv('Coordinator', p.coordinatorName),
                kv('Employment type', p.employmentType), kv('Date of joining', p.dateOfJoining),
                kv('Request date · Financial year', p.requestDate + ' · FY ' + p.financialYear)));
        var plan = el('div', { cls: 'card' }, el('h2', { cls: 'h2', text: 'Exam plan' }),
            kv('Certification', p.certification),
            field('ch-date', 'Preferred exam date', date, 'Today or later'),
            field('ch-just', 'Justification', just, 'Why you need this certification (for example a client project).'));
        var declaration = p.declarationRequired ? el('div', { cls: 'card' }, el('h2', { cls: 'h2', text: 'Declaration' }),
            el('div', { style: 'line-height:1.6', text: p.declarationText }),
            el('label', { cls: 'check', 'for': 'ch-decl' }, decl, el('span', { text: 'I have read and accept this declaration (version ' + p.declarationVersion + ').' }))) : null;
        // Voucher type = share the company pays, taken from the voucher that would be used (soonest-expiring in stock)
        var costLines;
        if (p.salaryDeduction) {
            costLines = [kv('Voucher type', p.voucherType), kv('Company pays now', p.companyShare), kv('Salary deduction later', p.deductionAmount)];
        } else if (!p.voucherInStock) {
            costLines = [kv('Voucher type', 'Set when a voucher is purchased'),
                note('info', null, 'Your Coordinator buys a voucher after approval; the voucher email shows your share.')];
        } else {
            costLines = [kv('Voucher type', p.voucherType),
                kv('Company pays', p.companyPct + '% · ' + p.companyShare),
                p.voucherType !== 'Full' ? kv('You pay', p.sharePct + '% · ' + p.employeeShare) : null];
        }
        var costCard = el('div', { cls: 'card' }, el('h2', { cls: 'h2', text: 'Cost' }),
            kv('Estimated cost', p.estimatedCost), costLines);
        var elig = el('div', { cls: 'card' }, el('h2', { cls: 'h2', text: 'Eligibility check' }),
            el('div', { style: 'display:flex;flex-direction:column;gap:10px' }, p.rules.map(function (r) { return checkLine(r.passed, r.passed ? r.label : r.message); })));
        submit.addEventListener('click', function () {
            var problems = [];
            if (!date.value) { problems.push('Choose a preferred exam date.'); }
            if (!(just.value || '').trim()) { problems.push('Enter a justification.'); }
            if (p.declarationRequired && !decl.checked) { problems.push('Tick the declaration to continue.'); }
            if (problems.length) { clear(errBox); append(errBox, note('err', 'Please check the form.', '', problems)); return; }
            var done = busy(submit, 'Submitting…');
            call('submitRequest', token(), JSON.stringify({
                certificationId: p.certificationId, preferredExamDate: date.value, justification: just.value, declarationAccepted: decl.checked
            })).then(function (d) {
                state.home = null;
                renderConfirmation(d.requestNumber, p, date.value);
            }, function (err) { done(); errorBox(errBox, err); });
        });
        render(shell('catalog', [
            el('div', null, el('a', { href: '#catalog', text: '← Back to catalog' }), el('h1', { cls: 'h1', text: 'Request a voucher: ' + p.certification })),
            errBox,
            el('div', { cls: 'cols' },
                el('div', { cls: 'col-main' }, details, plan, declaration,
                    el('div', { cls: 'row-actions' }, submit, el('a', { href: '#catalog', cls: 'btn btn-s', text: 'Cancel' }))),
                el('div', { cls: 'col-side' }, costCard, elig))]));
    }

    function renderConfirmation(requestNumber, p, isoDate) {
        var coordinator = p.coordinatorName || 'Your Coordinator';
        render(shell('home', el('div', { cls: 'card', style: 'max-width:760px;width:100%;margin:0 auto;padding:32px;gap:18px' },
            el('div', { cls: 'logo', style: 'width:52px;height:52px;border-radius:50%;background:#DCFCE7;color:#14532D;font-size:26px', 'aria-hidden': 'true', text: '✓' }),
            el('h1', { cls: 'h1', text: 'Request ' + requestNumber + ' submitted' }),
            el('div', { style: 'font-size:15px', text: p.certification + ' · preferred exam date ' + isoDate + '. We have emailed you and your Coordinator.' }),
            el('h2', { cls: 'h2', style: 'font-size:16px', text: 'What happens next' }),
            el('ol', { style: 'margin:0;padding-left:20px;display:flex;flex-direction:column;gap:8px' },
                el('li', { text: coordinator + ' reviews your request.' }),
                el('li', { text: 'If approved, the voucher code is emailed to you. It is never shown on this site.' }),
                el('li', { text: 'Come back here to schedule your exam before the voucher expires.' }),
                el('li', { text: 'After the exam, record your result and upload your certificate.' })),
            el('div', { cls: 'row-actions' }, el('a', { href: '#home', cls: 'btn btn-p', text: 'Go to My Requests' }), el('a', { href: '#catalog', cls: 'btn btn-s', text: 'Back to catalog' })))));
    }

    // ---------------------------------------------------------------- Schedule exam
    function showSchedule(requestId) {
        loading('home');
        loadHome().then(function (h) {
            var r = (h.requests || []).filter(function (x) { return x.id === requestId; })[0];
            if (!r || !r.canSchedule) { failPage('home', { message: 'This request cannot be scheduled.' }); return; }
            renderSchedule(h, r);
        }, function (err) { if (err.code !== 'SESSION') { failPage('home', err); } });
    }

    function renderSchedule(h, r) {
        var errBox = el('div');
        var date = el('input', { id: 'ch-exam', cls: 'inp', type: 'date', min: h.todayIso, max: r.voucherExpiryIso, value: r.scheduledDateIso || '' });
        var save = el('button', { type: 'button', cls: 'btn btn-p', text: 'Save exam date' });
        save.addEventListener('click', function () {
            if (!date.value) { errorBox(errBox, { message: 'Choose the exam date.' }); return; }
            var done = busy(save, 'Saving…');
            call('scheduleExam', token(), r.id, date.value).then(function (d) {
                state.home = null; state.certs = null;
                navigate('#home', 'Exam date saved: ' + d.examDate + '. You will get a reminder 7 days before.');
            }, function (err) { done(); errorBox(errBox, err); });
        });
        render(shell('home', [
            el('div', null, el('a', { href: '#home', text: '← My Requests' }), el('h1', { cls: 'h1', text: 'Schedule your exam' })),
            errBox,
            el('div', { cls: 'cols' },
                el('div', { cls: 'card col-main' },
                    el('div', { cls: 'grid' }, kv('Request', r.requestNumber), kv('Certification', r.certification), kv('Voucher type', r.voucherType), kv('Your share', r.yourShare), kv('Voucher expires', r.voucherExpiry)),
                    field('ch-exam', 'Exam date', date, 'Choose a date between today and ' + r.voucherExpiry + ' (the voucher expiry).'),
                    el('div', { cls: 'row-actions' }, save, el('a', { href: '#home', cls: 'btn btn-s', text: 'Cancel' }))),
                el('div', { cls: 'card col-side' }, el('h2', { cls: 'h2', text: 'Your voucher code' }),
                    el('div', { style: 'line-height:1.6', text: 'The code was emailed to ' + h.email + (r.assignedOn ? ' on ' + r.assignedOn : '') + '. For security it is never shown on this site.' }),
                    note('info', null, 'Lost the email? Ask your Coordinator. They can see the last 4 characters to identify the voucher.')))]));
    }

    // ---------------------------------------------------------------- My Certifications
    function showCerts(tab, flash) {
        flash = takeFlash(flash);
        loading('certs');
        Promise.all([state.home ? Promise.resolve(state.home) : loadHome(), call('getMyCertifications', token())]).then(function (res) {
            state.certs = res[1];
            renderCerts(res[1], tab || 'all', flash);
        }, function (err) { if (err.code !== 'SESSION') { failPage('certs', err); } });
    }

    function certStatusBadges(c) {
        var out = [badge(c.status, STATUS_COLOR[c.status])];
        if (c.status === 'Passed' && c.daysLeft !== null && c.daysLeft !== undefined && c.daysLeft <= 90) { out.push(badge('Expiring soon', 'amber')); }
        if (c.needsDetails) { out.push(badge('Needs details', 'amber')); }
        return out;
    }

    function renderCerts(data, tab, flash) {
        var list = data.certifications || [];
        if (tab === 'details') { list = list.filter(function (c) { return c.needsDetails; }); }
        function tabBtn(id, label, hash) {
            return el('a', { href: hash, role: 'tab', 'aria-selected': tab === id ? 'true' : 'false', cls: 'btn btn-sm ' + (tab === id ? 'btn-p' : 'btn-s'), text: label });
        }
        var rows = list.map(function (c) {
            var actions = [];
            if (c.canRecordResult) { actions.push(el('a', { href: '#result/' + c.id, cls: 'btn btn-p btn-sm', text: 'Record result' })); }
            // no edit link once the Coordinator has verified the record (server refuses it too)
            else if (c.needsDetails && c.canEditDetails) { actions.push(el('a', { href: '#details/' + c.id, text: 'Add details' })); }
            else if (c.canEditDetails) { actions.push(el('a', { href: '#details/' + c.id, text: 'Update details' })); }
            if (c.canRecordMaintenance) { actions.push(actions.length ? el('span', { text: ' · ' }) : null, el('a', { href: '#maintenance/' + c.id, text: 'Record maintenance' })); }
            var examOrIssue = c.issueDate ? 'Issued ' + c.issueDate : (c.examDate ? 'Exam ' + c.examDate : (c.source === 'Migrated' ? 'From old tracker' : '-'));
            var days = (c.daysLeft === null || c.daysLeft === undefined) ? '-' : (c.daysLeft < 0 ? 'Expired' : c.daysLeft + ' days');
            return el('tr', null,
                el('td', null, el('strong', { text: c.certification })),
                el('td', null, certStatusBadges(c)),
                el('td', { text: examOrIssue }),
                el('td', { text: c.expiryDate || '-' }),
                el('td', null, el('span', { style: c.daysLeft !== null && c.daysLeft <= 90 ? 'font-weight:600;color:#78350F' : null, text: days })),
                el('td', { text: c.status === 'Passed' ? (c.verified ? 'Yes' : 'No') : '-' }),
                el('td', null, actions));
        });
        render(shell('certs', [
            el('div', null, el('h1', { cls: 'h1', text: 'My certifications' }),
                el('div', { cls: 'muted', text: 'Expiry is calculated from the issue or maintenance date plus the certification’s validity.' })),
            flash ? note('ok', null, flash) : null,
            el('div', { role: 'tablist', 'aria-label': 'Certification views', cls: 'tabs' },
                tabBtn('all', 'All (' + data.certifications.length + ')', '#certs'),
                tabBtn('details', 'Needs my details (' + data.needsDetails + ')', '#certs/details'),
                el('a', { href: '#add', cls: 'btn btn-sm btn-s', text: 'Add an older certification' })),
            data.expiringSoon ? note('warn', null, data.expiringSoon + ' certification' + (data.expiringSoon === 1 ? '' : 's') + ' expire' + (data.expiringSoon === 1 ? 's' : '') + ' within 90 days. Complete the maintenance module and record it here to extend the expiry.') : null,
            el('div', { cls: 'card' }, rows.length ? el('div', { cls: 'scroll' }, el('table', null,
                el('thead', null, el('tr', null, ['Certification', 'Status', 'Exam / issue', 'Expiry', 'Days left', 'Verified', 'Action'].map(function (t) { return el('th', { text: t }); }))),
                el('tbody', null, rows))) : el('div', { cls: 'muted', text: tab === 'details' ? 'Nothing needs your details.' : 'No certifications yet.' })),
            data.needsDetails ? note('info', null, 'Records marked "Needs details" were loaded from the old tracker. Add the issue date, credential ID and certificate so your Coordinator can verify them.') : null]));
    }

    function findCert(id) {
        return state.certs ? (state.certs.certifications || []).filter(function (c) { return c.id === id; })[0] : null;
    }

    function withCerts(fn) {
        if (state.certs) { fn(state.certs); return; }
        loading('certs');
        Promise.all([state.home ? Promise.resolve(state.home) : loadHome(), call('getMyCertifications', token())]).then(function (res) {
            state.certs = res[1]; fn(res[1]);
        }, function (err) { if (err.code !== 'SESSION') { failPage('certs', err); } });
    }

    // file picker shared by result / details / add
    function filePicker(maxMb) {
        var chosen = { file: null };
        var input = el('input', { type: 'file', id: 'ch-file', accept: '.pdf,.jpg,.jpeg,.png,application/pdf,image/jpeg,image/png', cls: 'sr' });
        var info = el('div', { cls: 'muted', text: 'PDF, JPG or PNG · up to ' + maxMb + ' MB' });
        var chosenRow = el('div');
        var pick = el('button', { type: 'button', cls: 'btn btn-s btn-sm', text: 'Choose file', onclick: function () { input.click(); } });
        input.addEventListener('change', function () {
            clear(chosenRow);
            var f = input.files && input.files[0];
            if (!f) { chosen.file = null; return; }
            var okType = /\.(pdf|jpe?g|png)$/i.test(f.name);
            if (!okType || f.size > maxMb * 1024 * 1024) {
                chosen.file = null;
                append(chosenRow, note('err', null, 'Only PDF, JPG or PNG files up to ' + maxMb + ' MB can be uploaded.'));
                return;
            }
            chosen.file = f;
            append(chosenRow, el('div', { style: 'display:flex;justify-content:space-between;align-items:center;border:1px solid #D7DCE3;border-radius:8px;padding:10px 12px;gap:10px' },
                el('span', { text: f.name + ' · ' + Math.round(f.size / 1024) + ' KB' }),
                el('button', { type: 'button', cls: 'btn btn-s btn-sm', text: 'Remove', onclick: function () { input.value = ''; chosen.file = null; clear(chosenRow); } })));
        });
        chosen.node = el('div', { cls: 'field' }, el('div', { style: 'font-size:13px;color:#374151;font-weight:500', text: 'Certificate (proof)' }),
            el('div', { cls: 'drop' }, el('div', { text: 'Attach your certificate' }), pick, info, input), chosenRow);
        return chosen;
    }

    function readBase64(file) {
        return new Promise(function (resolve, reject) {
            var reader = new FileReader();
            reader.onload = function () { var s = String(reader.result); resolve(s.substring(s.indexOf(',') + 1)); };
            reader.onerror = function () { reject({ message: 'The file could not be read.' }); };
            reader.readAsDataURL(file);
        });
    }

    function uploadIfAny(recordId, chosen) {
        if (!chosen.file) { return Promise.resolve(); }
        return readBase64(chosen.file).then(function (b64) { return call('uploadProof', token(), recordId, chosen.file.name, b64); });
    }

    function showResult(recordId, mode) {
        withCerts(function (data) {
            var c = findCert(recordId);
            if (!c) { failPage('certs', { message: 'We could not find that certification.' }); return; }
            if (mode !== 'result' && !c.canEditDetails) {
                failPage('certs', { message: 'This certification is verified, so it can no longer be changed here. Ask your Coordinator if something needs correcting.' });
                return;
            }
            renderResult(data, c, mode);
        });
    }

    function renderResult(data, c, mode) {
        var errBox = el('div');
        var isResult = mode === 'result';
        var status = { value: 'Passed' };
        function radio(value) {
            var input = el('input', { type: 'radio', name: 'ch-res', value: value, checked: status.value === value });
            var lab = el('label', { cls: 'choice' + (status.value === value ? ' sel' : '') }, input, ' ' + value);
            input.addEventListener('change', function () {
                status.value = value;
                Array.prototype.forEach.call(document.querySelectorAll('.choice'), function (n) { n.classList.remove('sel'); });
                lab.classList.add('sel');
                issueWrap.style.display = value === 'Passed' ? '' : 'none';
            });
            return lab;
        }
        var examDate = el('input', { id: 'ch-ed', cls: 'inp', type: 'date', max: data.todayIso, value: c.examDateIso || '' });
        var score = el('input', { id: 'ch-sc', cls: 'inp', type: 'number', min: '0', max: '100', step: '0.01', value: c.score === null || c.score === undefined ? '' : String(c.score) });
        var issue = el('input', { id: 'ch-id', cls: 'inp', type: 'date', max: data.todayIso, value: c.issueDateIso || '' });
        var issueWrap = field('ch-id', 'Issue date', issue, 'Required for Passed');
        var credId = el('input', { id: 'ch-cid', cls: 'inp', type: 'text', maxlength: '80', value: c.credentialId || '' });
        var credUrl = el('input', { id: 'ch-url', cls: 'inp', type: 'url', placeholder: 'https://', value: c.credentialUrl || '' });
        var picker = filePicker(data.maxUploadMb || 2);
        var save = el('button', { type: 'button', cls: 'btn btn-p', text: isResult ? 'Save result' : 'Save details' });
        save.addEventListener('click', function () {
            var payload = {
                status: isResult ? status.value : null,
                examDate: examDate.value || null,
                issueDate: issue.value || null,
                score: score.value === '' ? null : Number(score.value),
                credentialId: credId.value,
                credentialUrl: credUrl.value
            };
            var done = busy(save, 'Saving…');
            call('recordResult', token(), c.id, JSON.stringify(payload)).then(function (d) {
                return uploadIfAny(c.id, picker).then(function () { return d; });
            }).then(function (d) {
                state.certs = null; state.home = null;
                var msg = isResult ? 'Result saved.' : 'Details saved.';
                if (isResult && status.value === 'Passed') { msg += ' Your Coordinator will verify the certificate.'; }
                navigate('#certs', msg);
            }, function (err) { done(); errorBox(errBox, err); });
        });
        var formCard = el('div', { cls: 'card col-main' },
            isResult ? el('fieldset', { style: 'border:0;padding:0;margin:0;display:flex;flex-direction:column;gap:8px' },
                el('legend', { style: 'font-size:13px;color:#374151;font-weight:500;margin-bottom:6px', text: 'Result' }),
                el('div', { style: 'display:flex;gap:12px;flex-wrap:wrap' }, radio('Passed'), radio('Failed'))) : null,
            el('div', { cls: 'grid' }, field('ch-ed', 'Exam date', examDate), field('ch-sc', 'Score (%)', score), issueWrap),
            field('ch-cid', 'Credential ID', credId),
            field('ch-url', 'Credential URL', credUrl, 'Trailhead or vendor verification link'),
            picker.node,
            c.proofFileName ? el('div', { cls: 'muted', text: 'Current proof: ' + c.proofFileName + '. A new file replaces it for verification.' }) : null,
            el('div', { cls: 'row-actions' }, save, el('a', { href: '#certs', cls: 'btn btn-s', text: 'Cancel' })));
        var side = el('div', { cls: 'card col-side' }, el('h2', { cls: 'h2', text: 'What happens next' }),
            el('div', { style: 'line-height:1.6', text: isResult
                ? 'Saving Passed completes ' + (c.requestNumber || 'your request') + ' and marks the voucher used. Your Coordinator verifies the certificate. Saving Failed also completes the request.'
                : 'Your Coordinator verifies the details. After verification you can only record maintenance.' }));
        render(shell('certs', [
            el('div', null, el('a', { href: '#certs', text: '← My certifications' }),
                el('h1', { cls: 'h1', text: (isResult ? 'Record your result: ' : 'Certification details: ') + c.certification })),
            errBox, el('div', { cls: 'cols' }, formCard, side)]));
    }

    function showMaintenance(recordId) {
        withCerts(function (data) {
            var c = findCert(recordId);
            if (!c) { failPage('certs', { message: 'We could not find that certification.' }); return; }
            var errBox = el('div');
            var date = el('input', { id: 'ch-md', cls: 'inp', type: 'date', max: data.todayIso, min: c.issueDateIso || null });
            var save = el('button', { type: 'button', cls: 'btn btn-p', text: 'Save maintenance' });
            save.addEventListener('click', function () {
                if (!date.value) { errorBox(errBox, { message: 'Enter the date you completed the maintenance module.' }); return; }
                var done = busy(save, 'Saving…');
                call('recordMaintenance', token(), c.id, date.value).then(function (d) {
                    state.certs = null;
                    navigate('#certs', 'Maintenance recorded. New expiry date: ' + (d.newExpiry || '-') + '.');
                }, function (err) { done(); errorBox(errBox, err); });
            });
            render(shell('certs', [
                el('div', null, el('a', { href: '#certs', text: '← My certifications' }), el('h1', { cls: 'h1', text: 'Record maintenance: ' + c.certification })),
                errBox,
                el('div', { cls: 'card', style: 'max-width:620px' },
                    el('div', { cls: 'grid' }, kv('Issued', c.issueDate), kv('Current expiry', c.expiryDate), kv('Last maintenance', c.maintenanceDate)),
                    field('ch-md', 'Maintenance completed on', date, 'The expiry is recalculated from this date.'),
                    el('div', { cls: 'row-actions' }, save, el('a', { href: '#certs', cls: 'btn btn-s', text: 'Cancel' })))]));
        });
    }

    function showAdd() {
        withCerts(function (data) {
            var errBox = el('div');
            var cert = el('select', { id: 'ch-cert', cls: 'inp' }, [el('option', { value: '', text: 'Choose a certification' })].concat(
                (data.catalog || []).map(function (i) { return el('option', { value: i.id, text: i.name + (i.vendor ? ' (' + i.vendor + ')' : '') }); })));
            var issue = el('input', { id: 'ch-ai', cls: 'inp', type: 'date', max: data.todayIso });
            var examDate = el('input', { id: 'ch-ae', cls: 'inp', type: 'date', max: data.todayIso });
            var credId = el('input', { id: 'ch-ac', cls: 'inp', type: 'text', maxlength: '80' });
            var credUrl = el('input', { id: 'ch-au', cls: 'inp', type: 'url', placeholder: 'https://' });
            var picker = filePicker(data.maxUploadMb || 2);
            var save = el('button', { type: 'button', cls: 'btn btn-p', text: 'Add certification' });
            save.addEventListener('click', function () {
                if (!cert.value || !issue.value) { errorBox(errBox, { message: 'Choose the certification and enter the issue date.' }); return; }
                var done = busy(save, 'Saving…');
                call('addCertification', token(), JSON.stringify({
                    certificationId: cert.value, issueDate: issue.value, examDate: examDate.value || null,
                    credentialId: credId.value, credentialUrl: credUrl.value
                })).then(function (d) {
                    return uploadIfAny(d.recordId, picker).then(function () { return d; });
                }).then(function (d) {
                    state.certs = null; state.home = null;
                    navigate('#certs', 'Certification added. Your Coordinator will verify it.');
                }, function (err) { done(); errorBox(errBox, err); });
            });
            render(shell('certs', [
                el('div', null, el('a', { href: '#certs', text: '← My certifications' }), el('h1', { cls: 'h1', text: 'Add an older certification' })),
                el('div', { cls: 'muted', text: 'Use this for certifications you passed before Certification Hub, or paid for yourself. They count toward eligibility once recorded.' }),
                errBox,
                el('div', { cls: 'card', style: 'max-width:760px' },
                    field('ch-cert', 'Certification', cert),
                    el('div', { cls: 'grid' }, field('ch-ai', 'Issue date', issue), field('ch-ae', 'Exam date (optional)', examDate)),
                    field('ch-ac', 'Credential ID', credId),
                    field('ch-au', 'Credential URL', credUrl, 'Trailhead or vendor verification link'),
                    picker.node,
                    el('div', { cls: 'row-actions' }, save, el('a', { href: '#certs', cls: 'btn btn-s', text: 'Cancel' })))]));
        });
    }

    // ---------------------------------------------------------------- router
    function route() {
        if (!token()) { showLogin(); return; }
        if (mustChange()) { showChangePassword(true); return; }
        var h = (location.hash || '#home').substring(1);
        var parts = h.split('/');
        switch (parts[0]) {
            case 'catalog': showCatalog(); break;
            case 'request': showRequest(parts[1]); break;
            case 'schedule': showSchedule(parts[1]); break;
            case 'certs': showCerts(parts[1] === 'details' ? 'details' : 'all'); break;
            case 'result': showResult(parts[1], 'result'); break;
            case 'details': showResult(parts[1], 'details'); break;
            case 'maintenance': showMaintenance(parts[1]); break;
            case 'add': showAdd(); break;
            case 'password': showChangePassword(false); break;
            default: showHome();
        }
    }

    window.addEventListener('hashchange', route);
    route();
})();
