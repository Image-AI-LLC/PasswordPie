// An agent's login (docs/BROWSER_EXTENSION.md, "Agent logins"): the app marks the fill `report`, and `submit` when the
// agent asked; the page's own button is pressed after the password, and the app is told how it went, once. Nothing about
// it changes an ordinary fill.
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest';
import { FillController } from '../src/lib/controller';
import { PageFiller, USERNAME_SUBMIT_DELAY_MS, type PageEnv } from '../src/lib/page-filler';
import { fillOfTabAnswer, parseContentMessage, parseFillMessage, parseFillResult, type FillMessage } from '../src/lib/protocol';
import { FakeChannel, FakeTabs } from './fakes';
import { input, loadFixture } from './helpers';

const ORIGIN = 'https://example.com';
const FILL = { origin: ORIGIN, username: 'octocat', password: 's3cret' };

describe('agent login: messages', () => {
  it('carries submit and report only when the app set them, and never submit with a new password', () => {
    expect(fillOfTabAnswer({ type: 'tab', id: 1, fill: { ...FILL, submit: true, report: true, loginId: 'L1' } })).toMatchObject({ submit: true, report: true });
    const plain = fillOfTabAnswer({ type: 'tab', id: 1, fill: FILL });
    expect(plain && 'submit' in plain).toBe(false);
    expect(plain && 'report' in plain).toBe(false);
    for (const odd of ['true', 1, null, {}]) {
      const parsed = fillOfTabAnswer({ type: 'tab', id: 1, fill: { ...FILL, submit: odd, report: odd } });
      expect(parsed && ('submit' in parsed || 'report' in parsed)).toBe(false);
    }
    const reset = fillOfTabAnswer({ type: 'tab', id: 1, fill: { ...FILL, newPassword: 'n3w-pass', submit: true, report: true } });
    expect(reset && 'submit' in reset).toBe(false);
    expect(parseFillMessage({ type: 'fill', ...FILL, submit: true })?.submit).toBe(true);
    expect(parseFillMessage({ type: 'fill', ...FILL, newPassword: 'n3w-pass', submit: true })?.submit).toBeUndefined();
    expect(parseFillResult({ username: true, password: true, submitted: true })).toEqual({ username: true, password: true, submitted: true });
    expect(parseContentMessage({ type: 'filled', password: true, submitted: true })).toEqual({ type: 'filled', password: true, submitted: true });
  });

  it('carries standing only for a fill that reports, never with a new password, and only when it is true', () => {
    const standing = { ...FILL, submit: true, report: true, loginId: 'L1', standing: true };
    expect(fillOfTabAnswer({ type: 'tab', id: 1, fill: standing })?.standing).toBe(true);
    expect(fillOfTabAnswer({ type: 'tab', id: 1, fill: { ...standing, report: undefined } })?.standing).toBeUndefined();
    expect(fillOfTabAnswer({ type: 'tab', id: 1, fill: { ...standing, newPassword: 'n3w-pass' } })?.standing).toBeUndefined();
    for (const odd of ['true', 1, null, {}]) {
      expect(fillOfTabAnswer({ type: 'tab', id: 1, fill: { ...standing, standing: odd } })?.standing).toBeUndefined();
    }
    expect(parseFillMessage({ type: 'fill', ...FILL, standing: true })?.standing).toBe(true);
    expect(parseFillMessage({ type: 'fill', ...FILL, standing: 'true' })?.standing).toBeUndefined();
    expect(parseFillMessage({ type: 'fill', ...FILL, newPassword: 'n3w-pass', standing: true })?.standing).toBeUndefined();
  });

  it('reads why a form was not sent and why a page declined, and nothing else', () => {
    expect(parseFillResult({ username: true, password: true, unsent: 'no-sign-in-button' })).toEqual({ username: true, password: true, unsent: 'no-sign-in-button' });
    expect(parseFillResult({ username: false, password: false, declined: 'password-only' })).toEqual({ username: false, password: false, declined: 'password-only' });
    expect(parseFillResult({ username: false, password: false, declined: 'other-username' })?.declined).toBe('other-username');
    expect(parseFillResult({ username: true, password: true, unsent: 'no-button', declined: 'evil' })).toEqual({ username: true, password: true });
    expect(parseFillResult({ username: true, password: true, sending: true })).toEqual({ username: true, password: true, sending: true });
    expect(parseFillResult({ username: true, password: true, sending: 'yes' })).toEqual({ username: true, password: true });
    expect(parseContentMessage({ type: 'filled', password: true, unsent: 'no-sign-in-button' })).toEqual({ type: 'filled', password: true, unsent: 'no-sign-in-button' });
    expect(parseContentMessage({ type: 'filled', password: true, unsent: 'other' })).toEqual({ type: 'filled', password: true });
    expect(parseContentMessage({ type: 'declined', reason: 'password-only' })).toEqual({ type: 'declined', reason: 'password-only' });
    expect(parseContentMessage({ type: 'declined', reason: 'other-username' })).toEqual({ type: 'declined', reason: 'other-username' });
    expect(parseContentMessage({ type: 'declined', reason: 'no-fields' })).toBeUndefined();
    expect(parseContentMessage({ type: 'declined' })).toBeUndefined();
  });
});

describe('agent login: the background', () => {
  let channel: FakeChannel;
  let tabs: FakeTabs;
  let controller: FillController;

  function answer(fill: Record<string, unknown>): void {
    channel.answer = (msg) => (msg.type === 'tab' ? { type: 'tab', id: 1, fill } : { type: msg.type, id: 1 });
  }

  function results(): unknown[] {
    return channel.sent.filter((m) => m.type === 'login-result');
  }

  beforeEach(() => {
    vi.useFakeTimers({ toFake: ['setTimeout', 'clearTimeout', 'Date'] });
    channel = new FakeChannel();
    tabs = new FakeTabs();
    controller = new FillController({ channel, tabs });
  });

  afterEach(() => {
    vi.useRealTimers();
  });

  it('asks the page to send the form and reports `submitted` once, with the origin only', async () => {
    answer({ ...FILL, submit: true, report: true, loginId: 'L1' });
    tabs.frameAnswer = () => ({ username: true, password: true, submitted: true });
    controller.report('poke');
    await vi.advanceTimersByTimeAsync(100);
    expect(tabs.fills.map((f) => f.msg.submit)).toEqual([true]);
    expect(results()).toEqual([{ type: 'login-result', url: 'https://example.com/', result: 'submitted', loginId: 'L1' }]);
    expect(JSON.stringify(results())).not.toContain('s3cret');
    await vi.advanceTimersByTimeAsync(40_000);
    expect(results()).toHaveLength(1);
  });

  it('reports `filled` when the agent did not ask to send the form', async () => {
    answer({ ...FILL, report: true, loginId: 'L1' });
    controller.report('poke');
    await vi.advanceTimersByTimeAsync(100);
    expect(tabs.fills[0]?.msg.submit).toBeUndefined();
    expect(results()).toEqual([{ type: 'login-result', url: 'https://example.com/', result: 'filled', loginId: 'L1' }]);
  });

  it('reports `no-fields` when the password never went in before the fill ran out', async () => {
    answer({ ...FILL, report: true, expiresIn: 30, loginId: 'L1' });
    tabs.frameAnswer = () => ({ username: false, password: false });
    controller.report('poke');
    await vi.advanceTimersByTimeAsync(100);
    expect(results()).toEqual([]);
    await vi.advanceTimersByTimeAsync(30_000);
    expect(results()).toEqual([{ type: 'login-result', url: 'https://example.com/', result: 'no-fields', loginId: 'L1' }]);
  });

  it('reports a password that went in late, from a frame of the fill origin only', async () => {
    answer({ ...FILL, submit: true, report: true, loginId: 'L1' });
    tabs.frameAnswer = () => ({ username: true, password: false });
    controller.report('poke');
    await vi.advanceTimersByTimeAsync(100);
    const tab = { id: 1, url: 'https://example.com/login', active: true };
    controller.runtimeMessage({ type: 'filled', password: true, submitted: true }, { tab, frameId: 3, url: 'https://evil.example/' });
    expect(results()).toEqual([]);
    expect(controller.hasEntry(1)).toBe(true); // word from another origin ends nothing
    controller.runtimeMessage({ type: 'filled', password: true, submitted: true }, { tab, frameId: 0, url: 'https://example.com/login' });
    expect(results()).toEqual([{ type: 'login-result', url: 'https://example.com/', result: 'submitted', loginId: 'L1' }]);
  });

  it('reports `no-fields` when the tab closes or another fill replaces it before the password went in', async () => {
    answer({ ...FILL, report: true, loginId: 'L1' });
    tabs.frameAnswer = () => ({ username: true, password: false });
    controller.report('poke');
    await vi.advanceTimersByTimeAsync(100);
    controller.tabRemoved(1);
    expect(results()).toEqual([{ type: 'login-result', url: 'https://example.com/', result: 'no-fields', loginId: 'L1' }]);
    await vi.advanceTimersByTimeAsync(31_000);
    expect(results()).toHaveLength(1);
  });

  it('a stale result about a replaced login carries that login\'s id', async () => {
    answer({ ...FILL, report: true, loginId: 'OLD' });
    tabs.frameAnswer = () => ({ username: true, password: false });
    controller.report('poke');
    await vi.advanceTimersByTimeAsync(100);
    answer({ ...FILL, report: true, loginId: 'NEW' });
    tabs.frameAnswer = () => ({ username: true, password: true });
    controller.report('poke');
    await vi.advanceTimersByTimeAsync(100);
    expect(results()).toEqual([
      { type: 'login-result', url: 'https://example.com/', result: 'no-fields', loginId: 'OLD' },
      { type: 'login-result', url: 'https://example.com/', result: 'filled', loginId: 'NEW' },
    ]);
  });

  it('reports `filled` with `no-sign-in-button` when the page had no sign-in button to press', async () => {
    answer({ ...FILL, submit: true, report: true, loginId: 'L1' });
    tabs.frameAnswer = () => ({ username: true, password: true, unsent: 'no-sign-in-button' });
    controller.report('poke');
    await vi.advanceTimersByTimeAsync(100);
    expect(results()).toEqual([{ type: 'login-result', url: 'https://example.com/', result: 'filled', detail: 'no-sign-in-button', loginId: 'L1' }]);
  });

  it('reports `no-sign-in-button` for a password that went in late, too', async () => {
    answer({ ...FILL, submit: true, report: true, loginId: 'L1' });
    tabs.frameAnswer = () => ({ username: true, password: false });
    controller.report('poke');
    await vi.advanceTimersByTimeAsync(100);
    const tab = { id: 1, url: 'https://example.com/login', active: true };
    controller.runtimeMessage({ type: 'filled', password: true, unsent: 'no-sign-in-button' }, { tab, frameId: 0, url: 'https://example.com/login' });
    expect(results()).toEqual([{ type: 'login-result', url: 'https://example.com/', result: 'filled', detail: 'no-sign-in-button', loginId: 'L1' }]);
  });

  it('waits for the page\'s word while it waits for its sign-in button, and reports what it says', async () => {
    answer({ ...FILL, submit: true, report: true, loginId: 'L1' });
    tabs.frameAnswer = () => ({ username: true, password: true, sending: true });
    controller.report('poke');
    await vi.advanceTimersByTimeAsync(100);
    expect(results()).toEqual([]);
    expect(controller.hasEntry(1)).toBe(true);
    const tab = { id: 1, url: 'https://example.com/login', active: true };
    controller.runtimeMessage({ type: 'filled', password: true, submitted: true }, { tab, frameId: 0, url: 'https://example.com/login' });
    expect(results()).toEqual([{ type: 'login-result', url: 'https://example.com/', result: 'submitted', loginId: 'L1' }]);
    expect(controller.hasEntry(1)).toBe(false);
  });

  it('a fill whose password went in, ended while the page waited for its button, says `filled`, not `no-fields`', async () => {
    answer({ ...FILL, submit: true, report: true, loginId: 'L1' });
    tabs.frameAnswer = () => ({ username: true, password: true, sending: true });
    controller.report('poke');
    await vi.advanceTimersByTimeAsync(100);
    controller.tabRemoved(1);
    expect(results()).toEqual([{ type: 'login-result', url: 'https://example.com/', result: 'filled', loginId: 'L1' }]);
  });

  it('hands the page `standing` only for a fill the app marked so', async () => {
    answer({ ...FILL, report: true, loginId: 'L1', standing: true });
    controller.report('poke');
    await vi.advanceTimersByTimeAsync(100);
    answer({ ...FILL, report: true, loginId: 'L2' });
    controller.report('poke');
    await vi.advanceTimersByTimeAsync(100);
    expect(tabs.fills.map((f) => f.msg.standing)).toEqual([true, undefined]);
  });

  it('reports a page that declined a standing fill once, with its reason and its path only, and drops the fill', async () => {
    tabs.active = { id: 1, url: 'https://example.com/settings/delete?token=t0k#confirm', active: true };
    answer({ ...FILL, submit: true, report: true, loginId: 'L1', standing: true });
    tabs.frameAnswer = () => ({ username: false, password: false, declined: 'password-only' });
    controller.report('poke');
    await vi.advanceTimersByTimeAsync(100);
    expect(results()).toEqual([
      { type: 'login-result', url: 'https://example.com/', result: 'declined', detail: 'password-only', path: '/settings/delete', loginId: 'L1' },
    ]);
    expect(controller.hasEntry(1)).toBe(false);
    // No `no-fields` follows when the fill would have run out.
    await vi.advanceTimersByTimeAsync(40_000);
    expect(results()).toHaveLength(1);
  });

  it('reports a decline the page found late, from a frame of the fill origin only, with that frame\'s path', async () => {
    answer({ ...FILL, report: true, loginId: 'L1', standing: true });
    tabs.frameAnswer = () => ({ username: false, password: false });
    controller.report('poke');
    await vi.advanceTimersByTimeAsync(100);
    const tab = { id: 1, url: 'https://example.com/login', active: true };
    controller.runtimeMessage({ type: 'declined', reason: 'other-username' }, { tab, frameId: 3, url: 'https://evil.example/x' });
    controller.runtimeMessage({ type: 'declined', reason: 'other-username' }, { tab, frameId: 3 });
    expect(results()).toEqual([]);
    expect(controller.hasEntry(1)).toBe(true);
    controller.runtimeMessage({ type: 'declined', reason: 'other-username' }, { tab, frameId: 2, url: 'https://example.com/team/switch?u=a#b' });
    expect(results()).toEqual([
      { type: 'login-result', url: 'https://example.com/', result: 'declined', detail: 'other-username', path: '/team/switch', loginId: 'L1' },
    ]);
    expect(controller.hasEntry(1)).toBe(false);
  });

  it('takes no decline for a fill without standing', async () => {
    answer({ ...FILL, report: true, loginId: 'L1' });
    tabs.frameAnswer = () => ({ username: false, password: false, declined: 'password-only' });
    controller.report('poke');
    await vi.advanceTimersByTimeAsync(100);
    const tab = { id: 1, url: 'https://example.com/login', active: true };
    controller.runtimeMessage({ type: 'declined', reason: 'password-only' }, { tab, frameId: 0, url: 'https://example.com/login' });
    expect(results()).toEqual([]);
    expect(controller.hasEntry(1)).toBe(true);
  });

  it('says nothing for an ordinary fill', async () => {
    answer(FILL);
    controller.report('poke');
    await vi.advanceTimersByTimeAsync(31_000);
    expect(tabs.fills[0]?.msg.submit).toBeUndefined();
    expect(results()).toEqual([]);
  });
});

describe('agent login: the page', () => {
  let filler: PageFiller | undefined;
  let late: boolean[] = [];
  let lateUnsent: Array<string | undefined> = [];
  let declines: string[] = [];

  function makeFiller(): PageFiller {
    const env: PageEnv = {
      document,
      origin: location.origin,
      frameAllowed: () => true,
      notifyPasswordFilled: (submitted, unsent) => {
        late.push(submitted);
        lateUnsent.push(unsent);
      },
      notifyDeclined: (reason) => declines.push(reason),
    };
    filler = new PageFiller(env);
    return filler;
  }

  function submits(): string[] {
    const sent: string[] = [];
    document.querySelector('form')?.addEventListener('submit', (event) => {
      event.preventDefault();
      sent.push((event as SubmitEvent).submitter?.id ?? 'form');
    });
    return sent;
  }

  beforeEach(() => {
    vi.useFakeTimers({ toFake: ['setTimeout', 'clearTimeout', 'setInterval', 'clearInterval', 'Date'] });
    document.body.innerHTML = '';
    late = [];
    lateUnsent = [];
    declines = [];
  });

  afterEach(() => {
    filler?.stop();
    filler = undefined;
    vi.useRealTimers();
  });

  const agentFill: FillMessage = { type: 'fill', ...FILL, submit: true, loginId: 'L1' };

  it('presses the form own button after the password, once', () => {
    document.body.innerHTML = `<form><input id="user" autocomplete="username"><input id="pass" type="password">
      <button id="help" type="button">Help</button><button id="go" type="submit">Sign in</button></form>`;
    const sent = submits();
    expect(makeFiller().handle(agentFill)).toEqual({ username: true, password: true, submitted: true });
    expect(input('pass').value).toBe('s3cret');
    expect(sent).toEqual(['go']);
  });

  it('never sends a form that has no sign-in button: no requestSubmit, no submit(), and it says why', () => {
    document.body.innerHTML = `<form><input id="user" autocomplete="username"><input id="pass" type="password"></form>`;
    const sent = submits();
    const requestSubmit = vi.spyOn(HTMLFormElement.prototype, 'requestSubmit');
    const submit = vi.spyOn(HTMLFormElement.prototype, 'submit');
    try {
      expect(makeFiller().handle(agentFill)).toEqual({ username: true, password: true, unsent: 'no-sign-in-button' });
      expect(input('pass').value).toBe('s3cret');
      expect(sent).toEqual([]);
      expect(requestSubmit).not.toHaveBeenCalled();
      expect(submit).not.toHaveBeenCalled();
    } finally {
      requestSubmit.mockRestore();
      submit.mockRestore();
    }
  });

  it('presses only a button that says sign in: never Submit, Go or another submit button of the form', () => {
    document.body.innerHTML = `<form><input id="user" autocomplete="username"><input id="pass" type="password">
      <button id="pay" type="submit">Submit</button><input id="go" type="submit" value="Go"><button id="del">Delete account</button></form>`;
    const sent = submits();
    expect(makeFiller().handle(agentFill)).toEqual({ username: true, password: true, unsent: 'no-sign-in-button' });
    expect(sent).toEqual([]);
  });

  it('passes over other submit buttons to the first shown, enabled one that says sign in', () => {
    document.body.innerHTML = `<form><input id="user" autocomplete="username"><input id="pass" type="password">
      <button id="other" type="submit">Create account</button><button id="off" type="submit" disabled>Sign in</button>
      <button id="hid" type="submit" hidden>Log in</button><input id="go" type="submit" value="Log in"></form>`;
    const sent = submits();
    expect(makeFiller().handle(agentFill).submitted).toBe(true);
    expect(sent).toEqual(['go']);
  });

  it('with no form, presses nothing near the fields that does not say sign in', () => {
    document.body.innerHTML = `<div><input id="user" autocomplete="username"><input id="pass" type="password">
      <button id="go">Submit</button><div role="button" id="ok">Go</div></div>`;
    const clicked: string[] = [];
    for (const id of ['go', 'ok']) document.getElementById(id)?.addEventListener('click', () => clicked.push(id));
    expect(makeFiller().handle(agentFill)).toEqual({ username: true, password: true, unsent: 'no-sign-in-button' });
    expect(clicked).toEqual([]);
  });

  it('a password field that appears later in a form with no sign-in button is filled, not sent, and the background hears why', async () => {
    document.body.innerHTML = `<form><input id="user" autocomplete="username"><button id="go" type="submit">Submit</button></form>`;
    const sent = submits();
    makeFiller().handle(agentFill);
    const pass = document.createElement('input');
    pass.type = 'password';
    pass.id = 'pass';
    document.querySelector('form')?.insertBefore(pass, document.getElementById('go'));
    await vi.advanceTimersByTimeAsync(300);
    expect(pass.value).toBe('s3cret');
    expect(sent).toEqual([]);
    expect(late).toEqual([false]);
    expect(lateUnsent).toEqual(['no-sign-in-button']);
  });

  it('presses a sign-in button next to fields that have no form', () => {
    document.body.innerHTML = `<div><input id="user" autocomplete="username"><input id="pass" type="password">
      <span role="button" id="cancel">Cancel</span><div role="button" id="go">Log in</div></div>`;
    const clicked: string[] = [];
    for (const id of ['cancel', 'go']) document.getElementById(id)?.addEventListener('click', () => clicked.push(id));
    expect(makeFiller().handle(agentFill).submitted).toBe(true);
    expect(clicked).toEqual(['go']);
  });

  it('sends the form once when the same fill is delivered twice to one page', () => {
    document.body.innerHTML = `<form><input id="user" autocomplete="username"><input id="pass" type="password">
      <button id="go" type="submit">Sign in</button></form>`;
    const sent = submits();
    const page = makeFiller();
    expect(page.handle(agentFill).submitted).toBe(true);
    expect(page.handle(agentFill).submitted).toBeUndefined();
    expect(sent).toEqual(['go']);
  });

  it('a retry, another login, may send the same page again', () => {
    document.body.innerHTML = `<form><input id="user" autocomplete="username"><input id="pass" type="password">
      <button id="go" type="submit">Sign in</button></form>`;
    const sent = submits();
    const page = makeFiller();
    page.handle(agentFill);
    expect(page.handle({ ...agentFill, loginId: 'L2' }).submitted).toBe(true);
    expect(sent).toEqual(['go', 'go']);
  });

  it('presses a sign-in button that sits right under the body, with no form', () => {
    document.body.innerHTML = `<input id="user" autocomplete="username"><input id="pass" type="password"><button id="go">Log in</button>`;
    let clicked = false;
    document.getElementById('go')?.addEventListener('click', () => (clicked = true));
    expect(makeFiller().handle(agentFill).submitted).toBe(true);
    expect(clicked).toBe(true);
  });

  it('presses a Next button that names the username form from outside it', async () => {
    document.body.innerHTML = `<form id="step"><input id="user" autocomplete="username"></form><button id="next" form="step">Next</button>`;
    const sent = submits();
    makeFiller().handle(agentFill);
    await vi.advanceTimersByTimeAsync(USERNAME_SUBMIT_DELAY_MS + 100);
    expect(sent).toEqual(['next']);
  });

  it('on a username step, never clicks a text box that names the form, and finds an image button by its alt', async () => {
    document.body.innerHTML = `<form id="step"><input id="user" autocomplete="username"></form>
      <input type="text" id="decoy" form="step" value="Next"><input type="image" id="go" form="step" alt="Next" src="data:,">`;
    const clicked: string[] = [];
    for (const id of ['decoy', 'go']) document.getElementById(id)?.addEventListener('click', () => clicked.push(id));
    makeFiller().handle(agentFill);
    await vi.advanceTimersByTimeAsync(USERNAME_SUBMIT_DELAY_MS + 100);
    expect(clicked).toEqual(['go']);
  });

  it('never clicks a control outside the form that is not a submit button', () => {
    document.body.innerHTML = `<form id="login"><input id="user" autocomplete="username"><input id="pass" type="password"></form>
      <input type="checkbox" id="remember" form="login"><button id="go" type="submit" form="login">Sign in</button>`;
    const sent = submits();
    makeFiller().handle(agentFill);
    expect((document.getElementById('remember') as HTMLInputElement).checked).toBe(false);
    expect(sent).toEqual(['go']);
  });

  it('never presses a lone email field\'s other buttons: a reset or newsletter form is not a sign-in step', async () => {
    document.body.innerHTML = `<form><input id="user" type="email" autocomplete="email"><button id="reset">Send password reset email</button></form>`;
    const sent = submits();
    makeFiller().handle(agentFill);
    await vi.advanceTimersByTimeAsync(5_000);
    expect(sent).toEqual([]);
  });

  it('never sends the form without `submit`', () => {
    loadFixture('autocomplete.html');
    const sent = submits();
    expect(makeFiller().handle({ type: 'fill', ...FILL })).toEqual({ username: true, password: true });
    expect(sent).toEqual([]);
  });

  it('on a username-only page presses Next once, after a moment without a password field', async () => {
    document.body.innerHTML = `<form><input id="user" autocomplete="username"><button id="next">Next</button></form>`;
    const sent = submits();
    expect(makeFiller().handle(agentFill)).toEqual({ username: true, password: false });
    await vi.advanceTimersByTimeAsync(USERNAME_SUBMIT_DELAY_MS - 50);
    expect(sent).toEqual([]);
    await vi.advanceTimersByTimeAsync(100);
    expect(sent).toEqual(['next']);
    await vi.advanceTimersByTimeAsync(5_000);
    expect(sent).toEqual(['next']);
  });

  it('tells the background when the Next timer finds and fills a late password field', async () => {
    document.body.innerHTML = `<form><input id="user" autocomplete="username"><button id="go" type="submit">Sign in</button></form>`;
    const sent = submits();
    makeFiller().handle(agentFill);
    // The password field shows just before the timer fires, before the watch's next look.
    await vi.advanceTimersByTimeAsync(USERNAME_SUBMIT_DELAY_MS - 30);
    const pass = document.createElement('input');
    pass.type = 'password';
    pass.id = 'pass';
    document.querySelector('form')?.insertBefore(pass, document.getElementById('go'));
    await vi.advanceTimersByTimeAsync(40);
    expect(pass.value).toBe('s3cret');
    expect(sent).toEqual(['go']);
    expect(late).toEqual([true]);
    await vi.advanceTimersByTimeAsync(5_000);
    expect(late).toEqual([true]);
  });

  it('presses Next on a username step that renders after the fill arrived', async () => {
    document.body.innerHTML = `<div id="app"></div>`;
    const sent = submits();
    makeFiller().handle(agentFill);
    document.getElementById('app')!.innerHTML = `<form><input id="user" autocomplete="username"><button id="next">Next</button></form>`;
    const late = submits();
    await vi.advanceTimersByTimeAsync(300 + USERNAME_SUBMIT_DELAY_MS + 100);
    expect(input('user').value).toBe('octocat');
    expect([...sent, ...late]).toEqual(['next']);
  });

  it('fills and sends a password field that appears later, and tells the background', async () => {
    document.body.innerHTML = `<form><input id="user" autocomplete="username"><button id="go">Continue</button></form>`;
    const sent = submits();
    makeFiller().handle(agentFill);
    const pass = document.createElement('input');
    pass.type = 'password';
    pass.id = 'pass';
    document.querySelector('form')?.insertBefore(pass, document.getElementById('go'));
    await vi.advanceTimersByTimeAsync(300);
    expect(pass.value).toBe('s3cret');
    expect(sent).toEqual(['go']);
    expect(late).toEqual([true]);
  });

  const standingFill: FillMessage = { ...agentFill, standing: true };

  it('a standing fill declines a password box with no username box, and fills nothing', () => {
    document.body.innerHTML = `<form><p>Enter your password to continue</p><input id="pass" type="password"><button id="go">Continue</button></form>`;
    const sent = submits();
    expect(makeFiller().handle(standingFill)).toEqual({ username: false, password: false, declined: 'password-only' });
    expect(input('pass').value).toBe('');
    expect(sent).toEqual([]);
  });

  it('a standing fill declines a username box that holds another name, and fills nothing', () => {
    document.body.innerHTML = `<form><input id="user" autocomplete="username" value="mallory"><input id="pass" type="password">
      <button id="go">Sign in</button></form>`;
    const sent = submits();
    expect(makeFiller().handle(standingFill)).toEqual({ username: false, password: false, declined: 'other-username' });
    expect(input('user').value).toBe('mallory');
    expect(input('pass').value).toBe('');
    expect(sent).toEqual([]);
  });

  it('a standing fill goes into a form whose username box is empty or holds the account\'s name', () => {
    for (const value of ['', '  ', ' octocat ']) {
      document.body.innerHTML = `<form><input id="user" autocomplete="username"><input id="pass" type="password">
        <button id="go">Sign in</button></form>`;
      input('user').value = value;
      const sent = submits();
      expect(makeFiller().handle({ ...standingFill, loginId: `L-${value.length}` })).toEqual({ username: true, password: true, submitted: true });
      expect(input('pass').value).toBe('s3cret');
      expect(sent).toEqual(['go']);
      filler?.stop();
    }
  });

  it('a standing fill on a username-only step fills an empty box and presses Next, and declines another name', async () => {
    document.body.innerHTML = `<form><input id="user" autocomplete="username"><button id="next">Next</button></form>`;
    const sent = submits();
    expect(makeFiller().handle(standingFill)).toEqual({ username: true, password: false });
    await vi.advanceTimersByTimeAsync(USERNAME_SUBMIT_DELAY_MS + 100);
    expect(sent).toEqual(['next']);
    filler?.stop();
    document.body.innerHTML = `<form><input id="user" autocomplete="username" value="mallory"><button id="next">Next</button></form>`;
    const again = submits();
    expect(makeFiller().handle({ ...standingFill, loginId: 'L2' })).toEqual({ username: false, password: false, declined: 'other-username' });
    await vi.advanceTimersByTimeAsync(USERNAME_SUBMIT_DELAY_MS + 100);
    expect(input('user').value).toBe('mallory');
    expect(again).toEqual([]);
  });

  it('a standing fill declines a page that renders after it arrived, tells the background once, and stops watching', async () => {
    document.body.innerHTML = `<div id="app"></div>`;
    expect(makeFiller().handle(standingFill)).toEqual({ username: false, password: false });
    document.getElementById('app')!.innerHTML = `<form><input id="pass" type="password"><button id="go">Continue</button></form>`;
    const sent = submits();
    await vi.advanceTimersByTimeAsync(300);
    expect(declines).toEqual(['password-only']);
    expect(input('pass').value).toBe('');
    // A username box shown now makes it a sign-in form, but the fill has stopped: nothing goes in.
    const user = document.createElement('input');
    user.id = 'user';
    user.setAttribute('autocomplete', 'username');
    document.querySelector('form')?.prepend(user);
    await vi.advanceTimersByTimeAsync(5_000);
    expect(input('user').value).toBe('');
    expect(input('pass').value).toBe('');
    expect(sent).toEqual([]);
    expect(declines).toEqual(['password-only']);
    expect(late).toEqual([]);
  });

  it('the Next timer of a standing fill declines a username box swapped for another name, and presses nothing', async () => {
    document.body.innerHTML = `<form id="step"><input id="user" autocomplete="username"><button id="next">Next</button></form>`;
    const sent = submits();
    makeFiller().handle(standingFill);
    await vi.advanceTimersByTimeAsync(USERNAME_SUBMIT_DELAY_MS - 30);
    document.body.innerHTML = `<form><input id="other" autocomplete="username" value="mallory"><input id="pass" type="password">
      <button id="go">Sign in</button></form>`;
    const later = submits();
    await vi.advanceTimersByTimeAsync(40);
    expect(declines).toEqual(['other-username']);
    await vi.advanceTimersByTimeAsync(5_000);
    expect(input('pass').value).toBe('');
    expect([...sent, ...later]).toEqual([]);
    expect(declines).toEqual(['other-username']);
  });

  it('the same standing login delivered again after a decline is declined again, whatever the page shows now', () => {
    document.body.innerHTML = `<form><input id="pass" type="password"><button id="go">Sign in</button></form>`;
    const page = makeFiller();
    expect(page.handle(standingFill).declined).toBe('password-only');
    document.body.innerHTML = `<form><input id="user" autocomplete="username"><input id="pass" type="password"><button id="go">Sign in</button></form>`;
    const sent = submits();
    expect(page.handle(standingFill)).toEqual({ username: false, password: false, declined: 'password-only' });
    expect(input('pass').value).toBe('');
    expect(sent).toEqual([]);
  });

  it('a fill without standing is never declined: a password-only box or another name is filled as before', () => {
    document.body.innerHTML = `<form><input id="pass" type="password"><button id="go">Continue</button></form>`;
    expect(makeFiller().handle(agentFill)).toEqual({ username: false, password: true, submitted: true });
    filler?.stop();
    document.body.innerHTML = `<form><input id="user" autocomplete="username" value="mallory"><input id="pass" type="password"></form>`;
    expect(makeFiller().handle({ type: 'fill', ...FILL })).toEqual({ username: true, password: true });
    expect(input('user').value).toBe('octocat');
    expect(declines).toEqual([]);
  });

  it('a standing fill declines a password box whose only text box does not look like a username', () => {
    document.body.innerHTML = `<form><input id="confirm" name="confirm" placeholder="Type DELETE"><input id="pass" type="password">
      <button id="go">Continue</button></form>`;
    const sent = submits();
    expect(makeFiller().handle(standingFill)).toEqual({ username: false, password: false, declined: 'password-only' });
    expect(input('confirm').value).toBe('');
    expect(input('pass').value).toBe('');
    expect(sent).toEqual([]);
  });

  it('without standing, the same confirm form is filled as before', () => {
    document.body.innerHTML = `<form><input id="confirm" name="confirm" placeholder="Type DELETE"><input id="pass" type="password">
      <button id="go">Continue</button></form>`;
    expect(makeFiller().handle(agentFill)).toEqual({ username: true, password: true, submitted: true });
    expect(input('confirm').value).toBe('octocat');
    expect(input('pass').value).toBe('s3cret');
  });

  it('a standing fill goes into a form whose text box is named like a username', () => {
    document.body.innerHTML = `<form><input id="user" name="login"><input id="pass" type="password"><button id="go">Sign in</button></form>`;
    const sent = submits();
    expect(makeFiller().handle(standingFill)).toEqual({ username: true, password: true, submitted: true });
    expect(input('user').value).toBe('octocat');
    expect(sent).toEqual(['go']);
  });

  it('presses a sign-in button that is enabled a moment after the password went in, once, and says so', async () => {
    document.body.innerHTML = `<form><input id="user" autocomplete="username"><input id="pass" type="password">
      <button id="go" disabled>Sign in</button></form>`;
    const sent = submits();
    const requestSubmit = vi.spyOn(HTMLFormElement.prototype, 'requestSubmit');
    try {
      const page = makeFiller();
      expect(page.handle(agentFill)).toEqual({ username: true, password: true, sending: true });
      setTimeout(() => ((document.getElementById('go') as HTMLButtonElement).disabled = false), 300);
      await vi.advanceTimersByTimeAsync(250);
      expect(sent).toEqual([]);
      expect(late).toEqual([]);
      await vi.advanceTimersByTimeAsync(200);
      expect(sent).toEqual(['go']);
      expect(late).toEqual([true]);
      expect(lateUnsent).toEqual([undefined]);
      // The same login delivered again sends nothing more.
      expect(page.handle(agentFill).submitted).toBeUndefined();
      await vi.advanceTimersByTimeAsync(5_000);
      expect(sent).toEqual(['go']);
      expect(late).toEqual([true]);
      expect(requestSubmit).not.toHaveBeenCalled();
    } finally {
      requestSubmit.mockRestore();
    }
  });

  it('a sign-in button still disabled after a second is not pressed, and the background hears why', async () => {
    document.body.innerHTML = `<form><input id="user" autocomplete="username"><input id="pass" type="password">
      <button id="go" disabled>Sign in</button></form>`;
    const sent = submits();
    const requestSubmit = vi.spyOn(HTMLFormElement.prototype, 'requestSubmit');
    const submit = vi.spyOn(HTMLFormElement.prototype, 'submit');
    try {
      expect(makeFiller().handle(agentFill)).toEqual({ username: true, password: true, sending: true });
      await vi.advanceTimersByTimeAsync(1_100);
      expect(late).toEqual([false]);
      expect(lateUnsent).toEqual(['no-sign-in-button']);
      (document.getElementById('go') as HTMLButtonElement).disabled = false;
      await vi.advanceTimersByTimeAsync(5_000);
      expect(sent).toEqual([]);
      expect(late).toEqual([false]);
      expect(requestSubmit).not.toHaveBeenCalled();
      expect(submit).not.toHaveBeenCalled();
    } finally {
      requestSubmit.mockRestore();
      submit.mockRestore();
    }
  });

  it('a form that goes away during the wait reports filled with no reason, and the new form is not pressed', async () => {
    document.body.innerHTML = `<form id="old"><input id="user" autocomplete="username"><input id="pass" type="password">
      <button id="go" disabled>Sign in</button></form>`;
    const sent = submits();
    expect(makeFiller().handle(agentFill)).toEqual({ username: true, password: true, sending: true });
    await vi.advanceTimersByTimeAsync(150);
    document.body.innerHTML = `<form><input autocomplete="username"><input type="password"><button id="new">Sign in</button></form>`;
    await vi.advanceTimersByTimeAsync(1_100);
    expect(late).toEqual([false]);
    expect(lateUnsent).toEqual([undefined]);
    expect(sent).toEqual([]);
  });

  it('a password field that appears later waits for its disabled sign-in button too, and tells the background once', async () => {
    document.body.innerHTML = `<form><input id="user" autocomplete="username"><button id="go" disabled>Sign in</button></form>`;
    const sent = submits();
    makeFiller().handle(agentFill);
    const pass = document.createElement('input');
    pass.type = 'password';
    pass.id = 'pass';
    document.querySelector('form')?.insertBefore(pass, document.getElementById('go'));
    await vi.advanceTimersByTimeAsync(300);
    expect(pass.value).toBe('s3cret');
    expect(late).toEqual([]);
    (document.getElementById('go') as HTMLButtonElement).disabled = false;
    await vi.advanceTimersByTimeAsync(200);
    expect(sent).toEqual(['go']);
    expect(late).toEqual([true]);
    await vi.advanceTimersByTimeAsync(5_000);
    expect(late).toEqual([true]);
  });
});
