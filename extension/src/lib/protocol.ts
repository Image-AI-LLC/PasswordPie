// Message shapes shared by the background, the content script and the native side.
// The native protocol is in docs/BROWSER_EXTENSION.md, "Messages".

export const EXTENSION_VERSION = '0.9.0'; // manifest.ts version (tests/manifest.test.ts)
export const PROTOCOL_VERSION = 1;
export const NATIVE_APP = 'com.passwordpie';
/** Where the toolbar button goes when PasswordPie is not installed or cannot be started. */
export const WEBSITE_URL = 'https://passwordpie.com/';
/** The host's error when it cannot reach PasswordPie: the app is not running. */
export const APP_UNAVAILABLE = 'app-unavailable';
/** The host's error for a `show` when PasswordPie runs but did not answer. */
export const APP_NOT_RESPONDING = 'app-not-responding';
/** The longest the background keeps a fill: the app's pending fill lasts 30 s from the pick. */
export const FILL_LIFETIME_MS = 30_000;
/** How long after a fill the page may show its two-step code field: the app's pending code lasts 30 s from the fill. */
export const CODE_LIFETIME_MS = 30_000;
/** How long after a fill with a new password a submit of its form is told to the app (docs/UX.md, "Reset Password"). */
export const CHANGE_WATCH_MS = 600_000;

export type TabReason = 'activated' | 'updated' | 'focus' | 'poke' | 'startup';

/**
 * How an agent's login went: the password went in, and the form was sent or not; or no password field appeared; or a
 * fill under a standing permission found a page that is not an account's sign-in form, and nothing went in.
 */
export type LoginResult = 'filled' | 'submitted' | 'no-fields' | 'declined';

/** Why a `filled` login was not sent: the form has no Next, Continue, Sign in or Log in button. */
export type UnsentReason = 'no-sign-in-button';

/**
 * Why a fill under a standing permission went nowhere: the page shows a password box with no username box, or a username
 * box that holds another name.
 */
export type DeclineReason = 'password-only' | 'other-username';

function isDeclineReason(value: unknown): value is DeclineReason {
  return value === 'password-only' || value === 'other-username';
}

export interface Credentials {
  origin: string;
  username: string;
  password: string;
  /**
   * Reset Password: the password the app generated and the site does not know yet. It goes into the page's new and
   * confirm boxes, and `password` into the box for the current one.
   */
  newPassword?: string;
}

/** background → content script */
export interface FillMessage extends Credentials {
  type: 'fill';
  /** How long the frame may wait for fields to appear: what is left of the fill's lifetime. */
  waitMs?: number;
  /** An agent's login that asked for it: press the form's own button once the password is in. */
  submit?: boolean;
  /** An agent's login: which one. A page sends at most once per login, however many times its fill arrives. */
  loginId?: string;
  /**
   * An agent's login a standing permission let through: it goes only into an account's sign-in form, one whose username
   * box is empty or holds `username`. Any other page declines it and nothing is filled.
   */
  standing?: boolean;
}

/** content script → background, the answer to a FillMessage */
export interface FillResult {
  username: boolean;
  /** The password went in. For a fill with `newPassword`: the new one did. */
  password: boolean;
  /** The form's button was pressed (a fill with `submit` only). */
  submitted?: boolean;
  /** A fill with `submit`: the password went in, but the form has no sign-in button, so nothing was pressed. */
  unsent?: UnsentReason;
  /** A fill with `standing`: the page is not an account's sign-in form, and nothing was filled. */
  declined?: DeclineReason;
  /**
   * A fill with `submit`: the password went in and the sign-in button is disabled for now. Whether it was pressed comes
   * later, in a `filled` message.
   */
  sending?: boolean;
}

/** background → content script: look for a two-step code field for a while. Carries no secret. */
export interface WatchCodeMessage {
  type: 'watch-code';
  origin: string;
  waitMs: number;
}

/** background → content script: the code for the field found. */
export interface CodeMessage {
  type: 'code';
  origin: string;
  code: string;
}

/** background → content script: the app has no Premium, so say so quietly next to the field. */
export interface CodeHintMessage {
  type: 'code-hint';
  origin: string;
}

export type FrameMessage = WatchCodeMessage | CodeMessage | CodeHintMessage;

/**
 * background → content script: does this frame show a sign-in form? Asked for each tab report. Carries no secret, and
 * the answer is one boolean: nothing about the field, or what is typed in it, leaves the page.
 */
export interface SignInAsk {
  type: 'sign-in';
  origin: string;
}

/** content script → background */
export type ContentMessage =
  | { type: 'focus' }
  | { type: 'ready' }
  | { type: 'filled'; password: true; submitted?: boolean; unsent?: UnsentReason }
  /** A fill with `standing` found, after its answer was sent, a page that is not an account's sign-in form. */
  | { type: 'declined'; reason: DeclineReason }
  /** The form the new password was filled into is being submitted. Carries nothing; sent once per fill. */
  | { type: 'changed' }
  /** An empty code field appeared while the frame was watching. */
  | { type: 'code-field' }
  /** "Upgrade" was clicked in the note about Premium: the app opens its Premium window. */
  | { type: 'upgrade' };

export function isRecord(value: unknown): value is Record<string, unknown> {
  return typeof value === 'object' && value !== null;
}

/** The `id` of an answer, or undefined for a push. */
export function messageId(value: unknown): number | undefined {
  if (!isRecord(value)) return undefined;
  const id = value.id;
  return typeof id === 'number' && Number.isInteger(id) ? id : undefined;
}

/** A fill from the app, and how long it may be kept: what is left of the 30 s since the pick (`expiresIn`, seconds). */
export interface TabFill extends Credentials {
  lifetimeMs: number;
  /** The account has a two-step code: watch for its field. */
  otp: boolean;
  /** An agent's login: press the form's button once the password is in. Left out of every other fill. */
  submit?: true;
  /** An agent's login: tell the app how it went (`login-result`). Left out of every other fill. */
  report?: true;
  /** An agent's login: its id, echoed in `login-result`. */
  loginId?: string;
  /** An agent's login a standing permission let through: only into an account's sign-in form. */
  standing?: true;
}

/** The credentials in a `tab` answer, if it carries a well-formed fill. */
export function fillOfTabAnswer(value: unknown): TabFill | undefined {
  if (!isRecord(value) || value.type !== 'tab') return undefined;
  const fill = value.fill;
  if (!isRecord(fill)) return undefined;
  const { origin, username, password, expiresIn, otp, submit, report, loginId, standing } = fill;
  if (typeof origin !== 'string' || typeof username !== 'string' || typeof password !== 'string') return undefined;
  const newPassword = newPasswordOf(fill);
  const lifetimeMs =
    typeof expiresIn === 'number' && Number.isFinite(expiresIn) && expiresIn > 0
      ? Math.min(expiresIn * 1000, FILL_LIFETIME_MS)
      : FILL_LIFETIME_MS;
  return {
    origin,
    username,
    password,
    ...(newPassword === undefined ? {} : { newPassword }),
    lifetimeMs,
    otp: otp === true,
    // A change-password fill is the person's own: it is never sent for them.
    ...(submit === true && newPassword === undefined ? { submit: true as const } : {}),
    ...(report === true ? { report: true as const } : {}),
    ...(report === true && typeof loginId === 'string' && loginId !== '' ? { loginId } : {}),
    // Only an agent's login, which says how it went, and never a change-password fill.
    ...(standing === true && report === true && newPassword === undefined ? { standing: true as const } : {}),
  };
}

/** A fill's `newPassword`. Anything but a non-empty string is none: the fill is then a plain one. */
function newPasswordOf(fill: Record<string, unknown>): string | undefined {
  const { newPassword } = fill;
  return typeof newPassword === 'string' && newPassword !== '' ? newPassword : undefined;
}

/** A `tab` answer's `expectCode`: a code was just added from a scan for this origin; watch its frames for the field. */
export interface ExpectCode {
  origin: string;
  lifetimeMs: number;
}

export function expectCodeOfTabAnswer(value: unknown): ExpectCode | undefined {
  if (!isRecord(value) || value.type !== 'tab' || !isRecord(value.expectCode)) return undefined;
  const { origin, expiresIn } = value.expectCode;
  if (typeof origin !== 'string') return undefined;
  const lifetimeMs =
    typeof expiresIn === 'number' && Number.isFinite(expiresIn) && expiresIn > 0 ? Math.min(expiresIn * 1000, CODE_LIFETIME_MS) : CODE_LIFETIME_MS;
  return { origin, lifetimeMs };
}

export type CodeAnswer = { kind: 'code'; origin: string; code: string } | { kind: 'no-premium' } | { kind: 'none' };

/** What a `code` answer says. Anything malformed, an error or no answer is `none`. */
export function codeOfAnswer(value: unknown): CodeAnswer {
  if (!isRecord(value) || value.type !== 'code') return { kind: 'none' };
  const otp = value.otp;
  if (isRecord(otp) && typeof otp.origin === 'string' && typeof otp.code === 'string' && /^\d{4,10}$/.test(otp.code)) {
    return { kind: 'code', origin: otp.origin, code: otp.code };
  }
  if (value.premium === false) return { kind: 'no-premium' };
  return { kind: 'none' };
}

export function parseFrameMessage(value: unknown): FrameMessage | undefined {
  if (!isRecord(value) || typeof value.origin !== 'string') return undefined;
  const origin = value.origin;
  if (value.type === 'watch-code' && typeof value.waitMs === 'number' && Number.isFinite(value.waitMs) && value.waitMs >= 0) {
    return { type: 'watch-code', origin, waitMs: value.waitMs };
  }
  if (value.type === 'code' && typeof value.code === 'string') return { type: 'code', origin, code: value.code };
  if (value.type === 'code-hint') return { type: 'code-hint', origin };
  return undefined;
}

export function parseSignInAsk(value: unknown): SignInAsk | undefined {
  if (!isRecord(value) || value.type !== 'sign-in' || typeof value.origin !== 'string') return undefined;
  return { type: 'sign-in', origin: value.origin };
}

export function parseFillMessage(value: unknown): FillMessage | undefined {
  if (!isRecord(value) || value.type !== 'fill') return undefined;
  const { origin, username, password, waitMs } = value;
  if (typeof origin !== 'string' || typeof username !== 'string' || typeof password !== 'string') return undefined;
  const msg: FillMessage = { type: 'fill', origin, username, password };
  const newPassword = newPasswordOf(value);
  if (newPassword !== undefined) msg.newPassword = newPassword;
  if (typeof waitMs === 'number' && Number.isFinite(waitMs) && waitMs >= 0) msg.waitMs = waitMs;
  if (value.submit === true && newPassword === undefined) msg.submit = true;
  if (typeof value.loginId === 'string' && value.loginId !== '') msg.loginId = value.loginId;
  if (value.standing === true && newPassword === undefined) msg.standing = true;
  return msg;
}

export function parseFillResult(value: unknown): FillResult | undefined {
  if (!isRecord(value) || typeof value.username !== 'boolean' || typeof value.password !== 'boolean') return undefined;
  const result: FillResult = { username: value.username, password: value.password };
  if (value.submitted === true) result.submitted = true;
  if (value.unsent === 'no-sign-in-button') result.unsent = value.unsent;
  if (isDeclineReason(value.declined)) result.declined = value.declined;
  if (value.sending === true) result.sending = true;
  return result;
}

export function parseContentMessage(value: unknown): ContentMessage | undefined {
  if (!isRecord(value)) return undefined;
  if (value.type === 'focus') return { type: 'focus' };
  if (value.type === 'ready') return { type: 'ready' };
  if (value.type === 'filled' && value.password === true) {
    return {
      type: 'filled',
      password: true,
      ...(value.submitted === true ? { submitted: true } : {}),
      ...(value.unsent === 'no-sign-in-button' ? { unsent: value.unsent } : {}),
    };
  }
  if (value.type === 'declined' && isDeclineReason(value.reason)) return { type: 'declined', reason: value.reason };
  if (value.type === 'changed') return { type: 'changed' };
  if (value.type === 'code-field') return { type: 'code-field' };
  if (value.type === 'upgrade') return { type: 'upgrade' };
  return undefined;
}

/**
 * The URL sent in a `tab` report: the origin of an http(s) page, as `https://example.com/`, and "" for anything else.
 * Matching needs only scheme, host and port, so a path, query or fragment (reset links, OAuth codes) never leaves the browser.
 */
export function reportableUrl(url: string | undefined): string {
  if (!url) return '';
  try {
    const { protocol, origin } = new URL(url);
    return protocol === 'http:' || protocol === 'https:' ? `${origin}/` : '';
  } catch {
    return '';
  }
}

export function originOf(url: string): string | undefined {
  try {
    const { origin } = new URL(url);
    return origin === 'null' ? undefined : origin;
  } catch {
    return undefined;
  }
}
