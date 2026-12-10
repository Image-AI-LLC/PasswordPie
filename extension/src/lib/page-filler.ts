import { ChangeWatch } from './change-watch';
import { findChangeFields, findLoginFields, looksLikeUsername } from './fields';
import { hasDisabledSignInButton, pressNext, submitForm } from './form-submit';
import type { DeclineReason, FillMessage, FillResult, UnsentReason } from './protocol';

export const WAIT_FOR_FIELDS_MS = 30_000;
export const POLL_MS = 250;
/**
 * An agent's login on a page that shows only the username (a two-step sign-in): how long to wait for a password field
 * before pressing Next. The password then goes in on the next page, or when the same page shows its field.
 */
export const USERNAME_SUBMIT_DELAY_MS = 800;
/** An agent's login whose sign-in button shows but is disabled when the password goes in: how long, and how often, it is looked at again. */
export const SIGN_IN_BUTTON_WAIT_MS = 1_000;
export const SIGN_IN_BUTTON_POLL_MS = 100;

export interface PageEnv {
  document: Document;
  /** `location.origin` of this frame. */
  origin: string;
  /** True in the top frame, or in a frame that is same-origin with the top frame. */
  frameAllowed: () => boolean;
  /**
   * Tells the background the password filled after the answer was sent, and whether the form was then sent; when it was
   * to be sent and was not, why.
   */
  notifyPasswordFilled: (submitted: boolean, unsent?: UnsentReason) => void;
  /** Tells the background a fill with `standing` found, after the answer was sent, a page it does not go into. */
  notifyDeclined?: (reason: DeclineReason) => void;
  /** Tells the background the form the new password went into is being submitted. */
  notifyChanged?: () => void;
  now?: () => number;
}

const valueSetter = Object.getOwnPropertyDescriptor(HTMLInputElement.prototype, 'value')?.set;

/** Sets the value the way typing would, so React/Vue controlled inputs see it. Never submits. */
export function fillInput(el: HTMLInputElement, value: string): void {
  el.focus();
  if (valueSetter) valueSetter.call(el, value);
  else el.value = value;
  el.dispatchEvent(new Event('input', { bubbles: true, composed: true }));
  el.dispatchEvent(new Event('change', { bubbles: true, composed: true }));
}

/** Waiting for fields to appear after a fill arrived: two-step sign-in or an SPA still rendering. */
class Session {
  private usernameEl: HTMLInputElement | null = null;
  private passwordFilled = false;
  /** An agent's login: the form was sent after the password, by this fill. */
  private submitted = false;
  /** An agent's login: the form was to be sent after the password, and had no sign-in button. */
  private unsent: UnsentReason | undefined;
  /** A fill with `standing`: the page is not an account's sign-in form. Nothing is filled from then on. */
  private declined: DeclineReason | undefined;
  /** An agent's login: the password is in and its sign-in button is disabled; it is looked at again until this time. */
  private buttonWaitUntil: number | undefined;
  private buttonTimer: ReturnType<typeof setTimeout> | undefined;
  private usernameTimer: ReturnType<typeof setTimeout> | undefined;
  /** Change mode: the boxes already filled, so a later look does not write over what the person typed since. */
  private readonly filled = new Set<HTMLInputElement>();
  /** Change mode: the boxes given the new password. */
  private readonly freshFilled = new Set<HTMLInputElement>();
  private observer: MutationObserver | undefined;
  private poll: ReturnType<typeof setInterval> | undefined;
  private queued: ReturnType<typeof setTimeout> | undefined;
  private readonly deadline: number;

  constructor(
    private readonly env: PageEnv,
    private readonly msg: FillMessage,
    private readonly now: () => number,
    /** A box took the new password. */
    private readonly newPasswordFilled: (el: HTMLInputElement) => void,
    /** Per document, shared by every fill of it: a form is sent at most once, and Next pressed at most once. */
    private readonly sent: { password: boolean; username: boolean },
    /** A fill with `standing` declined the page, in the answer or later. */
    private readonly onDeclined: (reason: DeclineReason) => void,
  ) {
    this.deadline = now() + Math.min(msg.waitMs ?? WAIT_FOR_FIELDS_MS, WAIT_FOR_FIELDS_MS);
  }

  /** Fills what is there now; keeps watching for the rest. */
  begin(): FillResult {
    this.attempt();
    if (this.declined !== undefined) {
      this.onDeclined(this.declined);
      return { username: false, password: false, declined: this.declined };
    }
    const result: FillResult = { username: this.usernameEl !== null, password: this.passwordFilled };
    if (this.submitted) result.submitted = true;
    if (this.unsent !== undefined) result.unsent = this.unsent;
    // Whether the form went is told later, as for a password that went in late.
    if (this.buttonWaitUntil !== undefined) result.sending = true;
    // A fill with a new password keeps looking: a page may show or enable its confirm box only once the new one is filled.
    if (!this.passwordFilled || this.msg.newPassword !== undefined) this.watch();
    if (!this.passwordFilled) this.planUsernameSubmit();
    return result;
  }

  /** An agent's login on a username-only page: press Next if no password field shows up in a moment. Once. */
  private planUsernameSubmit(): void {
    if (this.msg.submit !== true || this.usernameEl === null || this.sent.username || this.usernameTimer !== undefined) return;
    this.usernameTimer = setTimeout(() => {
      this.usernameTimer = undefined;
      // Look once more first: a password field shown in the last moments means this page has both steps. If it filled
      // now, the background hears it here, as from the watch.
      if (!this.passwordFilled && this.now() <= this.deadline) {
        this.attempt();
        if (this.declined !== undefined) {
          this.stop();
          this.lateDecline(this.declined);
          return;
        }
        if (this.passwordFilled) {
          this.stopWatching();
          this.notifyFilled();
          return;
        }
      }
      const username = this.usernameEl;
      if (this.declined !== undefined || this.passwordFilled || this.sent.username || !username?.isConnected || this.now() > this.deadline) return;
      // Only a sign-in step's own Next or Sign in button: a lone email field can also be a reset or newsletter form.
      if (pressNext(username)) this.sent.username = true;
    }, USERNAME_SUBMIT_DELAY_MS);
  }

  stop(): void {
    this.stopWatching();
    if (this.buttonTimer !== undefined) clearTimeout(this.buttonTimer);
    this.buttonTimer = undefined;
  }

  /** Stops looking for fields; a wait for a disabled sign-in button goes on. */
  private stopWatching(): void {
    this.observer?.disconnect();
    this.observer = undefined;
    if (this.poll !== undefined) clearInterval(this.poll);
    this.poll = undefined;
    if (this.queued !== undefined) clearTimeout(this.queued);
    this.queued = undefined;
    if (this.usernameTimer !== undefined) clearTimeout(this.usernameTimer);
    this.usernameTimer = undefined;
  }

  private attempt(): void {
    if (this.msg.newPassword !== undefined) {
      this.attemptChange(this.msg.newPassword);
      return;
    }
    if (this.declined !== undefined) return;
    const { username, password } = findLoginFields(this.env.document);
    // A standing fill looks before it fills anything: only an account's sign-in form takes it.
    if (this.msg.standing === true) {
      // Only a box that says it is for a username counts: a text box next to a password may as well ask to type DELETE.
      this.declined = this.declineReason(username && looksLikeUsername(username) ? username : null, password);
      if (this.declined !== undefined) return;
    }
    if (username && username !== this.usernameEl) {
      fillInput(username, this.msg.username);
      this.usernameEl = username;
    }
    if (password) {
      fillInput(password, this.msg.password);
      this.passwordFilled = true;
      // An agent's login asked for the form to be sent: its own button, once, right after the password went in.
      if (this.msg.submit === true && !this.submitted && !this.sent.password) {
        this.submitted = submitForm(password);
        if (this.submitted) this.sent.password = true;
        else if (hasDisabledSignInButton(password)) this.waitForButton(password);
        else this.unsent = 'no-sign-in-button';
      }
    }
  }

  /**
   * The sign-in button shows but is disabled: look again every 100 ms for up to a second, within the fill's time, and
   * press it once it is enabled. Never anything else: still disabled then, the form is not sent.
   */
  private waitForButton(password: HTMLInputElement): void {
    this.buttonWaitUntil = Math.min(this.now() + SIGN_IN_BUTTON_WAIT_MS, this.deadline);
    const look = (): void => {
      this.buttonTimer = undefined;
      if (!this.sent.password && password.isConnected && this.now() <= (this.buttonWaitUntil ?? 0)) {
        if (submitForm(password)) {
          this.submitted = true;
          this.sent.password = true;
        } else if (hasDisabledSignInButton(password)) {
          this.buttonTimer = setTimeout(look, SIGN_IN_BUTTON_POLL_MS);
          return;
        }
      }
      if (!this.submitted && password.isConnected) this.unsent = 'no-sign-in-button';
      this.buttonWaitUntil = undefined;
      this.env.notifyPasswordFilled(this.submitted, this.unsent);
    };
    this.buttonTimer = setTimeout(look, SIGN_IN_BUTTON_POLL_MS);
  }

  /** The password went in after the answer was sent: the background hears it now, or once the wait for the button ends. */
  private notifyFilled(): void {
    if (this.buttonWaitUntil === undefined) this.env.notifyPasswordFilled(this.submitted, this.unsent);
  }

  /**
   * Why a standing fill does not go into this page, or undefined when it does. A password box with no username box is
   * not an account's sign-in (a password asked again to confirm an action, say), and a username box that holds another
   * name is someone else's. A box this fill already filled holds its own name, or what was typed over it since.
   */
  private declineReason(username: HTMLInputElement | null, password: HTMLInputElement | null): DeclineReason | undefined {
    if (password && !username) return 'password-only';
    if (username && username !== this.usernameEl) {
      const value = username.value.trim();
      if (value !== '' && value !== this.msg.username.trim()) return 'other-username';
    }
    return undefined;
  }

  /** A decline found by the watch or the Next timer, after the answer went: the background hears it here. */
  private lateDecline(reason: DeclineReason): void {
    this.onDeclined(reason);
    this.env.notifyDeclined?.(reason);
  }

  /**
   * A fill with a new password: the current one where the page asks for it, the new one in the new and confirm boxes.
   * Done once the new password is in; a sign-in page on the way gets the current one and the fill stays for the next page.
   */
  private attemptChange(newPassword: string): void {
    const { username, current, fresh } = findChangeFields(this.env.document);
    if (this.passwordFilled) {
      // The new password is in: only a box that belongs with one still holding it is filled now (a confirm box shown
      // late), and it goes into two boxes at most. A sign-in the page shows after the change is not this fill's.
      const held = [...this.freshFilled].filter((el) => el.isConnected && el.value === newPassword);
      for (const el of fresh) {
        if (held.length >= 2) break;
        if (this.filled.has(el) || !held.some((other) => other.form === el.form)) continue;
        this.fillFresh(el, newPassword);
        held.push(el);
      }
      return;
    }
    if (username && username !== this.usernameEl) {
      fillInput(username, this.msg.username);
      this.usernameEl = username;
    }
    if (current && !this.filled.has(current)) {
      fillInput(current, this.msg.password);
      this.filled.add(current);
    }
    for (const el of fresh) {
      if (this.filled.has(el)) continue;
      this.fillFresh(el, newPassword);
    }
  }

  private fillFresh(el: HTMLInputElement, newPassword: string): void {
    fillInput(el, newPassword);
    this.filled.add(el);
    this.freshFilled.add(el);
    this.passwordFilled = true;
    this.newPasswordFilled(el);
  }

  private watch(): void {
    const view = this.env.document.defaultView;
    const change = this.msg.newPassword !== undefined;
    const check = (): void => {
      const before = this.passwordFilled;
      if (before && !change) return;
      if (this.now() > this.deadline) {
        this.stop();
        return;
      }
      this.attempt();
      if (this.declined !== undefined) {
        this.stop();
        this.lateDecline(this.declined);
        return;
      }
      // A username-only step that rendered after the fill arrived gets its Next too.
      if (!this.passwordFilled) this.planUsernameSubmit();
      if (this.passwordFilled && !before) {
        if (!change) this.stopWatching();
        this.notifyFilled();
      }
    };
    // At most one scan per 100 ms however busy the page is. Only added and removed nodes wake it; a field shown by a
    // class or style change is found by the poll below, so animations and style churn cost nothing.
    const queue = (): void => {
      if (this.queued !== undefined) return;
      this.queued = setTimeout(() => {
        this.queued = undefined;
        check();
      }, 100);
    };
    if (view) {
      this.observer = new view.MutationObserver(queue);
      this.observer.observe(this.env.document, { childList: true, subtree: true });
    }
    // Shadow roots do not report to the document's observer, and attribute changes are not observed.
    this.poll = setInterval(check, POLL_MS);
  }
}

/** The content script's fill logic, one per frame. */
export class PageFiller {
  private session: Session | undefined;
  private changeWatch: ChangeWatch | undefined;
  /**
   * What this page sent for the agent login it is filling: the background may deliver one login's fill twice (the
   * page's ready and its load), and it is sent once. Another login (a retry) starts afresh.
   */
  private sent = { password: false, username: false };
  private sentFor: string | undefined;
  /** A standing login this page declined: its fill, delivered again, is declined again without a look. */
  private declinedFor: { loginId: string; reason: DeclineReason } | undefined;

  constructor(private readonly env: PageEnv) {}

  handle(msg: FillMessage): FillResult {
    if (msg.origin !== this.env.origin || !this.env.frameAllowed()) return { username: false, password: false };
    this.stop();
    const declined = this.declinedFor;
    if (msg.standing === true && declined !== undefined && declined.loginId === msg.loginId) {
      return { username: false, password: false, declined: declined.reason };
    }
    const { notifyChanged } = this.env;
    // The origin and frame checks above are the only way here: the new password goes where the current one may.
    const changeWatch =
      msg.newPassword !== undefined && notifyChanged ? new ChangeWatch(this.env.document, msg.newPassword, notifyChanged) : undefined;
    this.changeWatch = changeWatch;
    if (msg.loginId !== this.sentFor) {
      this.sent = { password: false, username: false };
      this.sentFor = msg.loginId;
    }
    const onDeclined = (reason: DeclineReason): void => {
      if (msg.loginId !== undefined) this.declinedFor = { loginId: msg.loginId, reason };
    };
    this.session = new Session(this.env, msg, this.env.now ?? Date.now, (el) => changeWatch?.add(el), this.sent, onDeclined);
    return this.session.begin();
  }

  stop(): void {
    this.session?.stop();
    this.session = undefined;
    this.changeWatch?.stop();
    this.changeWatch = undefined;
  }
}

/** Top frame, or a frame whose top is the same origin. */
export function sameOriginWithTop(win: Window): boolean {
  if (win.top === win) return true;
  try {
    return win.top !== null && win.top.location.origin === win.location.origin;
  } catch {
    return false;
  }
}
