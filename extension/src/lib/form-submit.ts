// Sending a sign-in form for an agent's login (docs/BROWSER_EXTENSION.md, "Agent logins"). Only after a fill the app
// marked `submit`, which only an approved `passwordpie login --submit` asks for. The form is sent the way a person would:
// its own button is pressed, so the site's handlers and validation run.

/**
 * The words of a sign-in step's own button, the whole label: Next, Continue, Sign in, Log in. Never Submit, Go or Send:
 * a form that says only that may as well be a payment, a deletion or a newsletter. English only, like the extension.
 */
const SIGN_IN_WORDS = /^(next|continue|sign[\s-]?in|log[\s-]?in|login)$/i;
/** What counts as a button in a form, and the only things outside it that may name it with `form="…"`. */
const CONTROLS = ['button', 'input[type="submit"]', 'input[type="image"]', 'input[type="button"]', '[role="button"]'];
/** How far up from the fields a button without a form is looked for. */
const NEARBY_LEVELS = 4;

function isShown(el: HTMLElement): boolean {
  if (el.hidden || el.getAttribute('aria-hidden') === 'true') return false;
  const view = el.ownerDocument.defaultView;
  if (!view) return false;
  if (typeof el.checkVisibility === 'function' && !el.checkVisibility({ visibilityProperty: true })) return false;
  for (let node: Element | null = el; node; node = node.parentElement) {
    if (node.hasAttribute('hidden')) return false;
    const style = view.getComputedStyle(node);
    if (style.display === 'none' || style.visibility === 'hidden') return false;
  }
  return true;
}

function enabled(el: HTMLElement): boolean {
  return !(el as HTMLButtonElement).disabled && el.getAttribute('aria-disabled') !== 'true';
}

function label(el: HTMLElement): string {
  const text =
    el instanceof HTMLInputElement ? (el.type === 'image' ? (el.getAttribute('aria-label') || el.alt || el.value) : el.value) : (el.textContent ?? '');
  return (text || el.getAttribute('aria-label') || '').replace(/\s+/g, ' ').trim();
}

/** No form around the field (a page built from divs): a button near it that says sign in, next or the like. */
function nearbyButton(field: HTMLInputElement, words: RegExp, usable: (el: HTMLElement) => boolean): HTMLElement | undefined {
  let scope: Element | null = field.parentElement;
  for (let level = 0; scope && level < NEARBY_LEVELS; level += 1) {
    const found = [...scope.querySelectorAll<HTMLElement>('button, [role="button"], input[type="button"], input[type="submit"]')].find(
      (el) => words.test(label(el)) && isShown(el) && usable(el),
    );
    if (found) return found;
    // The body is the last place looked: never the whole document's `<html>`.
    if (scope === field.ownerDocument.body) break;
    scope = scope.parentElement;
  }
  return undefined;
}

/**
 * The sign-in button for `field`: in its form, the first shown and enabled control that says Next, Continue, Sign in or
 * Log in (buttons outside the form that name it with `form="…"` belong to it too; only buttons, never a text box or a
 * checkbox); with no form, such a button near the field.
 */
function signInButton(field: HTMLInputElement, usable: (el: HTMLElement) => boolean = enabled): HTMLElement | undefined {
  const form = field.form ?? field.closest('form');
  if (!form) return nearbyButton(field, SIGN_IN_WORDS, usable);
  const candidates = [...form.querySelectorAll<HTMLElement>(CONTROLS.join(', '))];
  if (form.id) {
    const named = `[form="${CSS.escape(form.id)}"]`;
    candidates.push(...form.ownerDocument.querySelectorAll<HTMLElement>(CONTROLS.map((c) => c + named).join(', ')));
  }
  return candidates.find((el) => SIGN_IN_WORDS.test(label(el)) && isShown(el) && usable(el));
}

/**
 * Whether `field` has a sign-in button that shows but is disabled: many sites enable it only once their script has seen
 * the input, a moment after the fill. Then it is worth waiting for.
 */
export function hasDisabledSignInButton(field: HTMLInputElement): boolean {
  return signInButton(field, (el) => !enabled(el)) !== undefined;
}

/**
 * A username-only step of a sign-in (the password comes on the next page): presses its Next or Sign in button. Nothing
 * else, since a lone email field may as well be a password reset or a newsletter form. True when a button was pressed.
 */
export function pressNext(field: HTMLInputElement): boolean {
  const button = signInButton(field);
  if (!button) return false;
  button.click();
  return true;
}

/**
 * Sends the sign-in form `field` is in, as a person would: presses its own Next, Continue, Sign in or Log in button. True
 * when one was pressed. Nothing else is ever pressed, and the form is never sent any other way (no `requestSubmit`, no
 * `submit()`): a form without such a button stays as filled. Never types, never presses Return, and never sends a form of
 * another origin (the content script runs only where the fill may).
 */
export function submitForm(field: HTMLInputElement): boolean {
  return pressNext(field);
}
