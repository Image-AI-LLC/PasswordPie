import { SHOW_TIMEOUT_MS, type NativeChannel } from './native-channel';
import {
  EXTENSION_VERSION,
  PROTOCOL_VERSION,
  WEBSITE_URL,
  APP_NOT_RESPONDING,
  CHANGE_WATCH_MS,
  CODE_LIFETIME_MS,
  codeOfAnswer,
  expectCodeOfTabAnswer,
  fillOfTabAnswer,
  originOf,
  parseContentMessage,
  parseFillResult,
  reportableUrl,
  type Credentials,
  type DeclineReason,
  type FillMessage,
  type FrameMessage,
  type LoginResult,
  type SignInAsk,
  type TabFill,
  type TabReason,
  type UnsentReason,
} from './protocol';
import { systemTimers, type TimerHandle, type Timers } from './timers';
import { wantsIcon } from './site-icon';

export const REPORT_DEBOUNCE_MS = 100;
/** How long a tab report waits for the page to say whether it shows a sign-in form. A content script answers in a few. */
export const SIGN_IN_ASK_MS = 200;
/** How long after the note about Premium a click on its Upgrade counts: the note shows for 8 s. */
export const UPGRADE_WINDOW_MS = 10_000;
const WINDOW_ID_NONE = -1;

export interface TabInfo {
  id?: number;
  url?: string;
  active?: boolean;
  /** The icon the browser shows for the tab (Chrome; Safari leaves it out). */
  favIconUrl?: string;
}

export interface FrameInfo {
  frameId: number;
  url: string;
}

export interface MessageSender {
  tab?: TabInfo;
  frameId?: number;
  /** The URL of the frame that sent the message. */
  url?: string;
}

/** The browser APIs the controller uses, injectable for tests. */
export interface TabsAdapter {
  /** The active tab of the last focused window. */
  activeTab(): Promise<TabInfo | undefined>;
  /**
   * Whether a window of this profile has the focus now. Chrome only: its extensions are per profile, so the app must
   * know whether this one's profile is the one in front. Left out where the browser has nothing to say (Safari).
   */
  profileFocused?(): Promise<boolean>;
  frames(tabId: number): Promise<FrameInfo[]>;
  /** Resolves with the frame's answer; rejects or resolves undefined when no content script answered. */
  sendFill(tabId: number, frameId: number, msg: FillMessage): Promise<unknown>;
  /** The two-step code messages; resolves with the frame's answer. */
  sendToFrame(tabId: number, frameId: number, msg: FrameMessage): Promise<unknown>;
  /**
   * Asks one frame whether it shows a sign-in form; resolves with its answer (a boolean), or undefined or a rejection
   * when no content script answered. Left out where the browser side cannot ask: reports then say nothing about it.
   */
  askSignIn?(tabId: number, frameId: number, msg: SignInAsk): Promise<unknown>;
  /** Opens `url` in a new tab of the current window. */
  openTab(url: string): Promise<unknown>;
  /** The tab's icon as base64 PNG (at most 128 × 128 and 64 KB), if the tab is still on `origin`. */
  tabIcon?(tabId: number, favIconUrl: string | undefined, origin: string): Promise<string | undefined>;
}

/** A two-step code field to wait for, after a fill of an account that has one. Holds no secret. */
interface CodeWait {
  origin: string;
  expiresAt: number;
  expiry: TimerHandle;
  asking: boolean;
}

interface Entry extends Credentials {
  tabId: number;
  expiresAt: number;
  expiry: TimerHandle;
  /** An agent's login: press the form's button once the password is in. */
  submit: boolean;
  /** An agent's login: tell the app how it went, once. */
  report: boolean;
  /** An agent's login: its id from the app. */
  loginId?: string;
  /** An agent's login a standing permission let through: it goes only into an account's sign-in form. */
  standing: boolean;
  /** The password is in and the page waits for its sign-in button; a `filled` message says how that ended. */
  sending?: boolean;
}

/**
 * The background's logic: reports the active tab to the app and fills the answer into the tab it was for.
 * Credentials live only in `entries` (memory) and are dropped once the password filled, on tab close, or when what was
 * left of the app's 30 s runs out.
 */
export class FillController {
  private readonly channel: NativeChannel;
  private readonly tabs: TabsAdapter;
  private readonly timers: Timers;
  private readonly entries = new Map<number, Entry>();
  private readonly codeWaits = new Map<number, CodeWait>();
  /** The frame of each tab that shows the note about Premium, and until when its Upgrade counts. */
  private readonly hints = new Map<number, { frameId: number; until: number }>();
  /** The tabs given a new password, and for which origin: a submit there is told to the app, once. Holds no secret. */
  private readonly changes = new Map<number, { origin: string; expiry: TimerHandle }>();
  private reportTimer: TimerHandle | undefined;
  private pendingReason: TabReason = 'startup';

  constructor(deps: { channel: NativeChannel; tabs: TabsAdapter; timers?: Timers }) {
    this.channel = deps.channel;
    this.tabs = deps.tabs;
    this.timers = deps.timers ?? systemTimers;
  }

  start(): void {
    this.channel.start({
      onConnect: () => {
        void this.channel.request({ type: 'hello', version: PROTOCOL_VERSION, extension: EXTENSION_VERSION });
        this.report('startup');
      },
      onPoke: () => this.report('poke'),
    });
  }

  /**
   * The toolbar button and the shortcut: ask the app to open its panel, as its own shortcut does. Carries nothing. The host starts the app
   * when it is installed but not running; with no app to answer, the website opens instead, to download it.
   */
  async showPanel(): Promise<void> {
    const answer = await this.channel.request({ type: 'show' }, SHOW_TIMEOUT_MS);
    if (typeof answer === 'object' && answer !== null && 'type' in answer) {
      if (answer.type === 'show') return;
      // Installed and running, but not answering: the download page would not help.
      if (answer.type === 'error' && 'code' in answer && answer.code === APP_NOT_RESPONDING) return;
    }
    await this.tabs.openTab(WEBSITE_URL);
  }

  /** Report the active tab soon; bursts of events within 100 ms make one report. */
  report(reason: TabReason): void {
    this.pendingReason = reason;
    if (this.reportTimer !== undefined) this.timers.clearTimeout(this.reportTimer);
    this.reportTimer = this.timers.setTimeout(() => {
      this.reportTimer = undefined;
      void this.reportNow(this.pendingReason);
    }, REPORT_DEBOUNCE_MS);
  }

  tabActivated(): void {
    this.report('activated');
  }

  tabUpdated(tabId: number, change: { status?: string; url?: string }, tab: TabInfo): void {
    if (change.status === 'complete') {
      void this.refill(tabId, tab.url);
      if (tab.url !== undefined && originOf(tab.url) === this.liveCodeWait(tabId)?.origin) void this.watchCode(tabId);
    }
    if (tab.active && (change.status === 'complete' || change.url !== undefined)) this.report('updated');
  }

  /**
   * `WINDOW_ID_NONE` means no window of this profile has the focus: another app, another Chrome profile's window, or
   * PasswordPie's own panel. The app is told at once, ahead of the debounced report, so it never takes this profile's
   * tab for the page in front once the person has moved on. No tab is reported for a focus lost.
   */
  windowFocusChanged(windowId: number): void {
    const focused = windowId !== WINDOW_ID_NONE;
    if (this.tabs.profileFocused) void this.channel.request({ type: 'focus', focused });
    if (focused) this.report('focus');
  }

  tabRemoved(tabId: number): void {
    this.drop(tabId);
    this.dropCodeWait(tabId);
    this.hints.delete(tabId);
    this.dropChange(tabId);
  }

  runtimeMessage(value: unknown, sender: MessageSender): void {
    const msg = parseContentMessage(value);
    const tabId = sender.tab?.id;
    if (!msg || tabId === undefined) return;
    if (msg.type === 'focus') {
      if (sender.frameId === 0 && sender.tab?.active) this.report('focus');
    } else if (msg.type === 'ready') {
      // A content script started after the answer arrived (document_idle can come after "complete").
      if (sender.frameId !== undefined) {
        void this.fillTab(tabId, sender.frameId);
        void this.watchCode(tabId, sender.frameId);
      }
    } else if (msg.type === 'code-field') {
      if (sender.frameId !== undefined && sender.url !== undefined) void this.requestCode(tabId, sender.frameId, sender.url);
    } else if (msg.type === 'upgrade') {
      this.upgrade(tabId, sender.frameId);
    } else if (msg.type === 'changed') {
      this.changed(tabId, sender);
    } else if (msg.type === 'declined') {
      // A standing fill found, after its answer was sent, a page it does not go into. Only from a frame of its origin.
      const entry = this.entries.get(tabId);
      if (entry && sender.url !== undefined) this.declined(entry, msg.reason, sender.url);
    } else {
      // The password went in after the answer was sent (a field that appeared late, the next page of a sign-in). Only
      // frames of the fill's origin are ever filled, so word from any other frame is not about this fill.
      const entry = this.entries.get(tabId);
      if (!entry || (sender.url !== undefined && originOf(sender.url) !== entry.origin)) return;
      this.passwordIn(entry, msg.submitted === true, msg.unsent);
      this.drop(tabId);
    }
  }

  /**
   * "Upgrade" in the note about Premium: the app opens its Premium window, where it sells or says where to buy. Only from
   * the frame the note was sent to, while it shows, so a page cannot ask for the window.
   */
  private upgrade(tabId: number, frameId: number | undefined): void {
    const hint = this.hints.get(tabId);
    if (!hint || hint.frameId !== frameId || this.timers.now() > hint.until) return;
    this.hints.delete(tabId);
    void this.channel.request({ type: 'upgrade' });
  }

  /**
   * The form the new password was filled into is being submitted: the app asks whether the site took it. Only for a tab
   * that was given a new password, from a frame of that origin, and once. Only the origin goes, as in a tab report.
   */
  private changed(tabId: number, sender: MessageSender): void {
    const change = this.changes.get(tabId);
    if (!change || sender.url === undefined || originOf(sender.url) !== change.origin) return;
    const tabUrl = sender.tab?.url;
    if (tabUrl !== undefined && originOf(tabUrl) !== change.origin) return;
    this.dropChange(tabId);
    // An app from before this message answers with an error; nothing is read from the answer.
    void this.channel.request({ type: 'changed', url: `${change.origin}/` });
  }

  private dropChange(tabId: number): void {
    const change = this.changes.get(tabId);
    if (!change) return;
    this.timers.clearTimeout(change.expiry);
    this.changes.delete(tabId);
  }

  hasEntry(tabId: number): boolean {
    return this.entries.has(tabId);
  }

  /** Whether this profile has the focus, read as the report goes out. Undefined where the browser cannot say. */
  private async profileFocused(): Promise<boolean | undefined> {
    try {
      return await this.tabs.profileFocused?.();
    } catch {
      return undefined;
    }
  }

  /**
   * Whether the page reported shows a sign-in form: asked of the tab's frames of the reported origin, the ones a fill
   * could reach. True as soon as one says so; false when every one answered and none does; undefined when that is not
   * known (not a web page, a frame with no content script, or no answer within `SIGN_IN_ASK_MS`). Only this word goes to
   * the app, never anything about the field.
   */
  private showsSignIn(tabId: number | undefined, url: string): Promise<boolean | undefined> {
    const ask = this.tabs.askSignIn?.bind(this.tabs);
    const origin = url === '' ? undefined : originOf(url);
    if (!ask || tabId === undefined || origin === undefined) return Promise.resolve(undefined);
    const msg: SignInAsk = { type: 'sign-in', origin };
    return new Promise((resolve) => {
      let settled = false;
      const finish = (known: boolean | undefined): void => {
        if (settled) return;
        settled = true;
        this.timers.clearTimeout(timeout);
        resolve(known);
      };
      const timeout = this.timers.setTimeout(() => finish(undefined), SIGN_IN_ASK_MS);
      const askFrames = async (): Promise<void> => {
        const frames = (await this.tabs.frames(tabId)).filter((frame) => originOf(frame.url) === origin);
        const answers = await Promise.all(
          frames.map(async (frame) => {
            let answer: unknown;
            try {
              answer = await ask(tabId, frame.frameId, msg);
            } catch {
              return undefined; // no content script in that frame (yet)
            }
            if (answer === true) finish(true);
            return answer;
          }),
        );
        finish(frames.length > 0 && answers.every((answer) => answer === false) ? false : undefined);
      };
      askFrames().catch(() => finish(undefined));
    });
  }

  private async reportNow(reason: TabReason): Promise<void> {
    let tab: TabInfo | undefined;
    try {
      tab = await this.tabs.activeTab();
    } catch {
      tab = undefined;
    }
    const url = reportableUrl(tab?.url);
    const tabId = tab?.id;
    const [focused, signIn] = await Promise.all([this.profileFocused(), this.showsSignIn(tabId, url)]);
    const answer = await this.channel.request({
      type: 'tab',
      url,
      reason,
      ...(focused === undefined ? {} : { focused }),
      ...(signIn === undefined ? {} : { signIn }),
      // This extension checks the page a standing fill goes into, and says why a submit did not happen.
      checksForms: true,
    });
    if (wantsIcon(answer) && tabId !== undefined) void this.sendIcon(tabId, tab?.favIconUrl, url);
    const fill = fillOfTabAnswer(answer);
    // A code just added from a scan of this page: watch for its field, as after a fill. Nothing secret in it.
    const expected = expectCodeOfTabAnswer(answer);
    if (!fill && expected && tabId !== undefined && url !== '' && expected.origin === originOf(url)) {
      this.expectCode(tabId, expected.origin, expected.lifetimeMs);
      await this.watchCode(tabId);
      return;
    }
    // The fill is for the tab this report named, and only for the origin of the URL reported.
    if (!fill || tabId === undefined || url === '' || fill.origin !== originOf(url)) return;
    this.keep(tabId, fill);
    if (fill.otp) this.expectCode(tabId, fill.origin);
    else this.dropCodeWait(tabId);
    await this.fillTab(tabId);
    await this.watchCode(tabId);
  }

  private expectCode(tabId: number, origin: string, lifetimeMs = CODE_LIFETIME_MS): void {
    this.dropCodeWait(tabId);
    const expiry = this.timers.setTimeout(() => this.dropCodeWait(tabId), lifetimeMs);
    this.codeWaits.set(tabId, { origin, expiresAt: this.timers.now() + lifetimeMs, expiry, asking: false });
  }

  private dropCodeWait(tabId: number): void {
    const wait = this.codeWaits.get(tabId);
    if (!wait) return;
    this.timers.clearTimeout(wait.expiry);
    this.codeWaits.delete(tabId);
  }

  private liveCodeWait(tabId: number): CodeWait | undefined {
    const wait = this.codeWaits.get(tabId);
    if (wait && this.timers.now() >= wait.expiresAt) {
      this.dropCodeWait(tabId);
      return undefined;
    }
    return wait;
  }

  /** Asks the tab's frames of the wait's origin (or just `onlyFrameId`) to look for a code field. */
  private async watchCode(tabId: number, onlyFrameId?: number): Promise<void> {
    const wait = this.liveCodeWait(tabId);
    if (!wait) return;
    let frames: FrameInfo[];
    try {
      frames = await this.tabs.frames(tabId);
    } catch {
      return;
    }
    const msg: FrameMessage = { type: 'watch-code', origin: wait.origin, waitMs: Math.max(0, wait.expiresAt - this.timers.now()) };
    const targets = frames.filter(
      (frame) => originOf(frame.url) === wait.origin && (onlyFrameId === undefined || frame.frameId === onlyFrameId),
    );
    await Promise.all(targets.map((frame) => this.tabs.sendToFrame(tabId, frame.frameId, msg).catch(() => undefined)));
  }

  /** A frame found an empty code field: ask the app, once per fill, and fill or hint in that frame. */
  private async requestCode(tabId: number, frameId: number, frameUrl: string): Promise<void> {
    const wait = this.liveCodeWait(tabId);
    if (!wait || wait.asking || originOf(frameUrl) !== wait.origin) return;
    wait.asking = true;
    // Whether there is Premium is the app's to say: it answers with the code, or that it has none to give.
    const answer = codeOfAnswer(await this.channel.request({ type: 'code', url: `${wait.origin}/` }));
    if (this.codeWaits.get(tabId) === wait) this.dropCodeWait(tabId);
    if (answer.kind === 'code' && answer.origin === wait.origin) {
      await this.tabs.sendToFrame(tabId, frameId, { type: 'code', origin: wait.origin, code: answer.code }).catch(() => undefined);
    } else if (answer.kind === 'no-premium') {
      this.hints.set(tabId, { frameId, until: this.timers.now() + UPGRADE_WINDOW_MS });
      const hint: FrameMessage = { type: 'code-hint', origin: wait.origin };
      await this.tabs.sendToFrame(tabId, frameId, hint).catch(() => undefined);
    }
  }

  /** The app has an account on this site but no icon for it: send the one the browser shows for the tab. */
  private async sendIcon(tabId: number, favIconUrl: string | undefined, url: string): Promise<void> {
    const origin = originOf(url);
    if (!origin || !this.tabs.tabIcon) return;
    let png: string | undefined;
    try {
      png = await this.tabs.tabIcon(tabId, favIconUrl, origin);
    } catch {
      return;
    }
    if (png) await this.channel.request({ type: 'icon', origin, png }).catch(() => undefined);
  }

  private keep(tabId: number, fill: TabFill): void {
    this.drop(tabId);
    const credentials: Credentials = { origin: fill.origin, username: fill.username, password: fill.password };
    if (fill.newPassword !== undefined) credentials.newPassword = fill.newPassword;
    const expiry = this.timers.setTimeout(() => this.expire(tabId), fill.lifetimeMs);
    this.entries.set(tabId, {
      ...credentials,
      tabId,
      expiresAt: this.timers.now() + fill.lifetimeMs,
      expiry,
      submit: fill.submit === true,
      // Without an id the app could not tell which login a result is about: such a fill reports nothing.
      report: fill.report === true && fill.loginId !== undefined,
      ...(fill.loginId === undefined ? {} : { loginId: fill.loginId }),
      standing: fill.standing === true,
    });
    // The newest fill decides: a plain one after it ends the wait for a submit.
    this.dropChange(tabId);
    if (fill.newPassword !== undefined) {
      // The app waits for one change, the newest: a tab given a new password before this one says nothing any more,
      // or its submit would be asked about under the newer account's name.
      for (const other of [...this.changes.keys()]) this.dropChange(other);
      const changeExpiry = this.timers.setTimeout(() => this.dropChange(tabId), CHANGE_WATCH_MS);
      this.changes.set(tabId, { origin: fill.origin, expiry: changeExpiry });
    }
  }

  /** The fill ran out. */
  private expire(tabId: number): void {
    this.drop(tabId);
  }

  /** The password of `entry` went in: an agent's login says how it went, once, and why the form was not sent. */
  private passwordIn(entry: Entry, submitted: boolean, unsent: UnsentReason | undefined): void {
    if (!entry.report) return;
    if (submitted) this.sendResult(entry, 'submitted');
    else this.sendResult(entry, 'filled', unsent === undefined ? {} : { detail: unsent });
  }

  /**
   * A frame of the fill's origin declined a standing fill: nothing went in, and nothing will. The app hears it once,
   * with the frame's path (no query, no fragment), which it shows the owner only, and the fill is dropped.
   */
  private declined(entry: Entry, reason: DeclineReason, frameUrl: string): void {
    if (!entry.standing || this.entries.get(entry.tabId) !== entry) return;
    let path: string;
    try {
      const url = new URL(frameUrl);
      if (url.origin !== entry.origin) return;
      path = url.pathname;
    } catch {
      return;
    }
    this.sendResult(entry, 'declined', { detail: reason, path });
    this.drop(entry.tabId);
  }

  /** Only the origin goes, as in a tab report; a `declined` adds the page's path. The answer says nothing. */
  private sendResult(entry: Entry, result: LoginResult, extra: { detail?: UnsentReason | DeclineReason; path?: string } = {}): void {
    if (!entry.report || entry.loginId === undefined) return;
    entry.report = false;
    void this.channel
      .request({ type: 'login-result', url: `${entry.origin}/`, result, ...extra, loginId: entry.loginId })
      .catch(() => undefined);
  }

  private drop(tabId: number): void {
    const entry = this.entries.get(tabId);
    if (!entry) return;
    // An agent's login dropped before its password went in (it ran out, the tab closed, another fill replaced it) says
    // so, rather than leave the app to guess. After the password went in, `report` is already off.
    if (entry.report) this.sendResult(entry, entry.sending === true ? 'filled' : 'no-fields');
    this.timers.clearTimeout(entry.expiry);
    this.entries.delete(tabId);
  }

  private liveEntry(tabId: number): Entry | undefined {
    const entry = this.entries.get(tabId);
    if (entry && this.timers.now() >= entry.expiresAt) {
      this.drop(tabId);
      return undefined;
    }
    return entry;
  }

  /** The tab finished loading: a page of the same origin gets the fill again (two-step sign-in). */
  private async refill(tabId: number, url: string | undefined): Promise<void> {
    const entry = this.liveEntry(tabId);
    if (!entry || url === undefined || originOf(url) !== entry.origin) return;
    await this.fillTab(tabId);
  }

  /** Sends the fill to the tab's frames of the entry's origin (or just `onlyFrameId`, if it is one of them). */
  private async fillTab(tabId: number, onlyFrameId?: number): Promise<void> {
    const entry = this.liveEntry(tabId);
    if (!entry) return;
    let frames: FrameInfo[];
    try {
      frames = await this.tabs.frames(tabId);
    } catch {
      return;
    }
    if (this.liveEntry(tabId) !== entry) return; // closed, filled or expired meanwhile
    const msg: FillMessage = {
      type: 'fill',
      origin: entry.origin,
      username: entry.username,
      password: entry.password,
      ...(entry.newPassword === undefined ? {} : { newPassword: entry.newPassword }),
      waitMs: Math.max(0, entry.expiresAt - this.timers.now()),
      ...(entry.submit ? { submit: true } : {}),
      ...(entry.loginId === undefined ? {} : { loginId: entry.loginId }),
      ...(entry.standing ? { standing: true } : {}),
    };
    const targets = frames.filter(
      (frame) => originOf(frame.url) === entry.origin && (onlyFrameId === undefined || frame.frameId === onlyFrameId),
    );
    await Promise.all(
      targets.map(async (frame) => {
        let answer: unknown;
        try {
          answer = await this.tabs.sendFill(tabId, frame.frameId, msg);
        } catch {
          return; // no content script in that frame (yet)
        }
        const result = parseFillResult(answer);
        if (result?.declined !== undefined) {
          this.declined(entry, result.declined, frame.url);
        } else if (result?.password && this.entries.get(tabId) === entry) {
          // The page waits a moment for a disabled sign-in button, and says how it went in a `filled` message.
          if (result.sending === true) {
            entry.sending = true;
            return;
          }
          this.passwordIn(entry, result.submitted === true, result.unsent);
          this.drop(tabId);
        }
      }),
    );
  }
}
