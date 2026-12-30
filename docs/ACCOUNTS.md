# Premium in the browser

How a two-step code gets from the app to a page, and who decides whether it may. The browser extension has **no
account**: it signs in nowhere, asks passwordpie.com nothing and stores nothing. It is a bridge between the browser and
the app. Whether this Mac has Premium is the app's business alone ([CHANNELS.md](CHANNELS.md)). What the user sees is in
"Premium in the browser" in [UX.md](UX.md); the messages are in [BROWSER_EXTENSION.md](BROWSER_EXTENSION.md).

Until 2026-11-11 the extension had an account of its own (it was signed in on passwordpie.com, kept a session and a
week-long pass, and handed the pass to the direct app). That is gone: it put a sign-in between a click on the toolbar
button and the user's passwords, and it made the extension a second place that knew about Premium. No released app and
no extension in the Chrome Web Store ever had it (the store has 0.1.0, from before).

## What is free and what is Premium

| Free (both channels) | Premium (direct download only) |
|---|---|
| Fill the username and password from the panel, on this site or a new tab | AI agents' standing permissions longer than a single session (`8h`, `7d`, `30d`), including cross-Mac approvals (`7d`, `30d`) — see [AGENTS.md](AGENTS.md) |
| Fill the two-step code (TOTP) into the page, including on the next step after the password | |
| The accounts for this site at the top of the panel | |
| The toolbar button, its right-click menu, and scanning a two-step QR code | |

Two-step codes (TOTP) are free in both channels — in the app and in the browser extension. The Mac App Store build is a
pure free app with no in-app purchases and no AI agent access. For the direct download, Premium is bought on
passwordpie.com and activated on the Mac with `passwordpie://activate` ([CHANNELS.md](CHANNELS.md)).

## Who decides

The extension's source is public, so anything it decided could be patched out. It decides nothing about permissions or
codes:

- **Two-step codes in the browser:** `browserCodeAllowed()` in `PremiumChannel.swift` always returns `true`. Every user
  in both channels receives two-step codes when the vault is unlocked and the pending code matches the site.
- **Agent standing permissions (direct download only):** checked by `appHasPremium()` (an offline-signed activation in
  this Mac's keychain). Nothing an extension or agent request sends counts (`BridgeUpgradeTests`, `BridgePremiumTests`,
  `BrowserCodeAccessTests`).

## Codes over the bridge

The full messages are in [BROWSER_EXTENSION.md](BROWSER_EXTENSION.md), "`code`". In short:

1. The pick works as before. When the `tab` answer fills an account that has a two-step code, it says so
   (`"otp": true`) and the app keeps a **pending code** for that browser and the page's site, for 30 seconds. No code
   is computed yet.
2. The extension watches that tab's frames of that origin for a code field, on this page and on the next one.
3. When one appears, the extension sends `code` with the tab's origin, and nothing else.
4. The app checks, in order: unlocked, a pending code for that browser and site, not expired (`browserCodeAllowed()`
   always returns `true`). Then it computes the current code and answers it with the seconds left in its 30-second
   step, and drops the pending code.

Codes are never logged and never written to disk, in the app, the host, the appex or the extension.

## Backward compatibility: `premium: false` and `upgrade`

Current builds always return the code when unlocked and matching. To stay compatible with older Mac app versions (0.2.0
/ 0.3.0), the extension still handles `"premium": false` by showing a quiet note in the corner of the frame for 8
seconds: "PasswordPie Premium fills two-step codes for you." and an **Upgrade** button. The button is not a link. A
click sends the app `upgrade`. On current direct-download builds, `upgrade` opens the Premium window (for AI agent
standing permissions); on current Mac App Store builds, `upgrade` is a no-op because there is no paywall or in-app
purchase.

The background sends `upgrade` only for a click that comes from the frame the note was sent to, within 10 seconds of
sending it, and once per note (`FillController.upgrade`). A page cannot reach the button (a closed shadow root) or send
the message (content scripts take runtime messages from the extension only).

## The activation token

What passwordpie.com signs for an account with Premium, and the only proof either app accepts. A compact JWS (JWT),
signed with Ed25519 (`alg: EdDSA`, RFC 8037):

    header  {"alg":"EdDSA","typ":"JWT","kid":"pp-1"}
    claims  {"iss":"https://passwordpie.com","aud":"passwordpie-activation","sub":"<user id>","premium":true,
             "plan":"lifetime","iat":1762560000,"exp":1794096000}

- Issued only while the account has Premium, when the person presses Activate. `exp` is the earlier of a year from now
  and the end of the entitlement.
- The private key is a Cloudflare secret of passwordpie.com only. The public key (32 bytes) is
  `EntitlementToken.publicKey` in `PasswordPieCore`.

The app accepts a token only when all of these hold (`EntitlementToken.verifyActivation`, tested in `EntitlementTests`):

1. Three base64url parts, at most 4 KiB in all. The header says `alg: EdDSA`.
2. The Ed25519 signature over `<header>.<claims>` (the ASCII bytes as sent) checks against a trusted key.
3. `iss` is `https://passwordpie.com`; `aud` is `passwordpie-activation` or an array that holds it. A token with
   `aud: passwordpie-app`, the week-long pass the extension used to carry, is not an activation and unlocks nothing.
4. `exp` is in the future; `iat`, if present, is not more than 5 minutes in the future; `nbf`, if present, has passed.
5. `premium` is `true`.

### Keys

| `kid` | Trusted by | Private key |
|---|---|---|
| `pp-1` | every build (`EntitlementToken.publicKey`, `h2YWSwg8b--b6tXhehQ6Ccav0CdLqFR0HLeWj9F6dM0`) | passwordpie.com's Cloudflare secret |
| `pp-test` | debug builds and `make install` (`PP_DEV_EXTENSION`) only (`EntitlementToken.testPublicKey`) | `extension/dev/test-key.json`, public on purpose, for `Scripts/mint-activation-link.mjs` and tests |

A test key that release builds trusted would let anyone mint Premium, so `pp-test` is compiled only into debug builds
and `make install` (which already trusts the public unpacked Chrome extension), never into `make dist-direct` or
`make mas-dev`. `EntitlementToken.verifyActivation` tries each trusted key; the `kid` is informational.

## Keys to redeem

Admins on passwordpie.com make keys in batches, each for "lifetime" or "N days", and export them as CSV. A key works
once, has an expiry date, and redeeming is rate limited. Format: `PPIE-` and 12 characters from
`23456789ABCDEFGHJKLMNPQRSTUVWXYZ` (no 0, O, 1, I), shown in groups of four. Keys are redeemed on passwordpie.com/redeem,
signed in there. The page then offers Activate.

## App Store rules

The Safari extension ships inside the App Store app, so what it does counts as the app's on the App Privacy label, and it
may not point anywhere else to buy (guideline 3.1.1). It does neither: it has no account, makes no request to any site,
and the Mac App Store app has no IAP paywall or Premium pane. For the same reason the Safari build has no **Open
passwordpie.com** line in the button's menu (`menuItems(false)` in `extension/src/lib/toolbar.ts`): that site sells
Premium for the direct download. The one address left in it is the download page, opened only when the app cannot be
started. There is no separate App Store build of the extension any more: `make mas-dev` embeds the same Safari build as
`make install` (`extension/tests/store-build.test.ts` checks the bundle).

## Testing without the site

- `node Scripts/mint-activation-link.mjs [days] [plan] [audience]` prints a `passwordpie://activate` link signed with the
  test key. Open it to give a debug or `make install` build Premium.
- `node extension/dev/mock-site.mjs` serves a two-step sign-in page at `http://localhost:8787/demo/login` (username and
  password, then a six-box code page), for the code fill and the note. It has no account and no API.
