# UX notes

How PasswordPie should feel, and why. Each section describes one behavior from the user's side, so it can be
reused for the website and for demo videos. A new behavior is written here before it is built.
Visual rules live in [DESIGN.md](../DESIGN.md).

## Pick up where you left off

**In one line:** copy a username, paste it, and press the shortcut again. Your account is still selected, so the
password is one keystroke away.

### The problem

Signing in takes more than one copy. You find the account, copy the username, and switch back to paste it. Then you
need the password, and the search box is empty. You type the same search again to reach the account you had a few
seconds ago.

### What happens now

For 10 seconds after the menu closes, opening it again brings back what you were looking at:

- the search text and its results
- the selected account, also inside a submenu such as Favorites or a folder

The copy shortcuts work straight away, with no typing and no arrow keys.

| Shortcut | Copies |
|---|---|
| ⌃⌘C | Username |
| ⇧⌘C | Password |
| ⌥⌘C | One-time password |

Every time the menu closes, the 10 seconds start again. You can copy the username, then the password, then the
one-time code, with one search.

The search text comes back selected. If you want something else, just type: the first letter replaces the old search.

### When it starts fresh

| What you did | Next time you open the menu |
|---|---|
| Copied, filled, clicked elsewhere, or pressed the shortcut to close | Same search and account, for 10 seconds |
| Waited 10 seconds or more | Empty search |
| Pressed Esc to close | Empty search. Esc means you are done. |
| Locked, auto-locked, or switched database | Empty search, and only after unlocking |
| The selected account was deleted or no longer matches | Same search, first result selected |

Esc works as before: the first press clears the search, and the next press closes the menu.

### Privacy

- The search text and the selected account are held in memory only, never written to disk, and locking clears them.
- Passwords are not part of what comes back. The details popover stays closed, so a password you revealed is hidden
  again. Press → to open the details of the selected account.

### Demo script

Use a database with two accounts on one site, so the video shows that the right one stays selected.

1. Press the menu shortcut and type `github`. Press ↓ to select the second account.
2. Press ⌃⌘C. The menu closes. Paste the username into the sign-in form.
3. Press the menu shortcut. The search and the same account are back. Do not touch anything else.
4. Press ⇧⌘C. The menu closes. Paste the password.
5. Press the menu shortcut, then press Esc twice to clear the search and close. Press the shortcut again: empty search.
6. Search again, copy, and wait 10 seconds. Press the shortcut: empty search.

## Premium: two-step codes

**In one line:** PasswordPie is free to install and free to use. Only two-step codes need Premium (and, in the
downloaded app, agents' standing permissions that outlast the agent session: see "Do not ask me every time"). You get it
where you got the app, in the App Store or on passwordpie.com, and nothing ever asks you to sign in: not the app, and
not the browser extension.

### The problem

A password manager that also makes your two-step codes saves a trip to your phone at every sign-in. That is the one
thing worth paying for. Everything else, including storing the secret itself, stays yours for free.

For a while the browser extension had an account of its own: you signed in to it, and it carried Premium to the app.
That put a sign-in between a click on the toolbar button and your passwords. The extension is a bridge between the
browser and the app, and nothing more. Whether you have Premium is the app's business alone: it knows, it shows Upgrade
to unlock on the code's row when you do not, and it sends you to the right place to buy.

### What happens now

The free version does everything except make a code: search, copy, fill, edit, import, Touch ID, pinned windows.

An item with a two-step code still says so. Its "one-time password" row sits under the password and its strength bar,
with a small lock after its name, six dots where the code would be, and an **Upgrade to unlock** button. The row is as
tall as a live code's, so nothing moves when Premium arrives. Clicking the row or the button opens a small Premium
window. VoiceOver reads the row as locked and included with Premium.

Where Premium comes from depends on where the app came from.

| | App Store app | Downloaded app |
|---|---|---|
| Premium comes from | A purchase on your Apple Account, or activation from passwordpie.com | Activation from passwordpie.com, where you buy it |
| Upgrade to unlock, on a code's row, opens | The plans, bought through Apple | The Premium window, whose **Get Premium** opens passwordpie.com |
| Signing in | Never. There is no account in this version. | Only on passwordpie.com, to buy and to press Activate. Never in the app or the browser extension. |
| What the app sends over the network | Nothing | Nothing. Its separate updater asks GitHub for a newer version once a week: see [Updates that install themselves](#updates-that-install-themselves) |

| Plan | What you pay |
|---|---|
| Lifetime | One payment, in your local currency. |
| Yearly | A subscription that renews each year until you cancel it. |

The downloaded app needs Premium for codes. This replaces the decision of 2026-11-05 that its codes were free for everyone
(see "Premium" in [CHANNELS.md](CHANNELS.md) for the switch that brings that back). Neither app has a sign-in: the
downloaded one gave it up on 2026-11-10, and the browser extension gave up its own on 2026-11-11, so the two differ only
in how Premium is bought.

### The App Store app: no account

A password manager that keeps everything on your Mac should not need an account, so this version has none. It has no
sign-in, it asks for no email, and it never talks to passwordpie.com.

1. Press a plan. Apple's purchase sheet opens. Confirm.
2. The codes appear: the row in an open popover or pinned window turns into a live code. There is nothing to relaunch and
   nothing to type in.

Apple remembers the purchase. On another Mac with the same Apple Account, Premium is already there; Restore Purchases asks
Apple again if it has not arrived. An Ask to Buy approval unlocks the codes by itself. All of it works offline once Apple
has told this Mac about the purchase.

### Activation from passwordpie.com, in either app

If you already have Premium on passwordpie.com, you do not pay again. The website does the signing in, and the app only
receives the result.

1. On passwordpie.com, signed in, open Settings > Premium and press **Activate**.
2. Your browser asks to open PasswordPie. Allow it.
3. The Premium window opens and says Premium is on through November 9, 2027. The codes are unlocked. (The App Store app
   says "Premium is on through November 9, 2027."; the downloaded app shows that date in its status and confirms "The
   activation link worked.")

The app checks the signature on what it received, without going online. Activation lasts a year, or until your Premium
ends if that is sooner, for every plan, lifetime included. Press the button again to renew it; you never need to wait for
it to run out.

The App Store app never mentions the website, because App Store rules do not allow it to point elsewhere to buy. In it, a
link that is damaged or out of date says "This activation link is not valid or has run out." and changes nothing. The
downloaded app says which: "This activation link has run out." or "This activation link is not valid.", each followed by
"Press Activate on passwordpie.com for a new one."

### The downloaded app

The downloaded app has no sign-in either, and it cannot sell through Apple. Premium is bought on passwordpie.com and
reaches this Mac by activation, the same one as above:

1. On a locked code's row, press **Upgrade to unlock**. The Premium window opens. **Get Premium** opens passwordpie.com to buy,
   once or yearly; **Redeem a Key** opens passwordpie.com/redeem.
2. After the payment or the key, the page shows **Activate**. Press it and allow the browser to open PasswordPie.
3. The Premium window says Premium is on, and until when. The codes are unlocked, in the app and in the browser.

It lasts a year and needs no browser extension. To renew it, or to bring Premium to another Mac, press Activate in your
account settings on passwordpie.com.

The Premium window says what this Mac has and what to do next:

| What this Mac has | The Premium window says |
|---|---|
| Nothing | "Free", what Premium gives, **Get Premium** and **Redeem a Key**, then "Already have Premium? Press Activate in your account settings on passwordpie.com." and **Open Account Settings** |
| An activation | "Premium is on. Activated through November 9, 2027. To renew it, press Activate in your account settings on passwordpie.com again, at any time." and **Open Account Settings**. In its last 30 days, also: "Premium on this Mac ends on November 9, 2027. Renew it before then to keep your two-step codes." |
| The activation ran out | "Premium is off. The activation from passwordpie.com ended on November 9, 2027. Press Activate in your account settings to renew it." and the choices of "Nothing" |

### What the shortcuts do

A shortcut for a code never does nothing, and it never empties your clipboard.

| What you press | With Premium | Without Premium |
|---|---|---|
| ⌥⌘C in the menu, on an item with a code | Copies the code, closes the menu | Closes the menu, opens the Premium window. The clipboard is unchanged. |
| ⌥⌘C with a pinned window, in any app | Copies the code | Opens the Premium window. The clipboard is unchanged. |
| ⌥⌘C on an item with no code | Nothing to copy, same as before | Nothing to copy, same as before |
| ⌥Return, ⇧Return (Open and Fill, Fill) | Types the username and password | Types the username and password |

Fill never types a code, on either version.

### Your data stays yours

Going free or letting a subscription end never touches your database. The secret stays in the KeePass
file exactly as it was, and saving keeps it. Import brings codes in too. You can still add or change a secret in the
item editor, and other KeePass apps can still read it. Get Premium again and the codes come back.

### Offline

**App Store app.** Nothing here needs a connection. Apple's record of a purchase is on this Mac, and an activation is
checked by its signature.

**Downloaded app.** The app never goes online either. An activation is signed by passwordpie.com; the app checks the
signature itself, so it cannot be made up, and it lasts its year with no connection at all.

### When Premium ends

- **Yearly runs out or is cancelled.** Codes lock when the paid year ends.
- **Apple refunds a purchase.** The App Store app locks the codes as soon as Apple tells this Mac.
- **An activation runs out.** Codes lock on that date, unless a purchase through Apple is also there.
- **A refund on passwordpie.com.** An activation already in either app cannot be taken back, because the app never talks
  to the site; it stops counting on the date it shows, and the site gives no new one.

The app keeps no Premium flag of its own. What can unlock codes is Apple's verified purchase, or a signed activation,
and only while its signature checks and it has not run out.

### Preferences

**App Store app:** a Premium pane with what you have and until when, the plans you can still buy, Restore Purchases and
Manage Subscription. If you hold both plans, it reminds you that the yearly one keeps renewing until you cancel it.

**Downloaded app:** a Premium pane with the words and buttons of the Premium window. No sign-in, no email, no Sign Out.

### When something goes wrong

| What happened | What you see |
|---|---|
| The App Store cannot be reached, or lists no plans | "The App Store did not return the plans", and Try Again |
| A purchase needs approval, such as Ask to Buy | "Waiting for approval". Premium unlocks by itself when it is approved. |
| You cancel the purchase | "Purchase cancelled." The plans stay. |
| The purchase fails | The reason from the App Store. The plans stay. |
| You already own the plan | The plan says "Owned" and cannot be bought twice. |
| Restore finds nothing | "No purchases to restore on this Apple Account." |
| An activation link is damaged or out of date (App Store app) | "This activation link is not valid or has run out." |
| An activation link has run out (downloaded app) | "This activation link has run out. Press Activate on passwordpie.com for a new one." |
| An activation link is damaged, or is not an activation (downloaded app) | "This activation link is not valid. Press Activate on passwordpie.com for a new one." |

### Demo script

Use a database with one login that has a two-step code. For the App Store app, a sandbox Apple Account.

1. Press the menu shortcut, search for the login, and press → to open its details. The row shows the lock, six dots and Upgrade to unlock.
2. Copy something else to the clipboard. Press ⌥⌘C. The Premium window opens with the plans, and no sign-in anywhere.
   Paste: your clipboard is unchanged.
3. Pin the login with ⌘O. Buy Lifetime. The window closes, and the pinned window now shows a live code with its countdown.
4. Press ⌥⌘C and paste the code.
5. Turn Wi-Fi off and press ⌥⌘C again. The code still copies.
6. Activation from the website: on a Mac with no purchase, press Activate on passwordpie.com and allow the browser to open
   PasswordPie. The window says Premium is on, and the codes unlock.

For the downloaded app (`make install`, or a debug build in a bundle signed the same way: only those trust the test key):

1. Press ⌥⌘C on the login: the Premium window opens with Get Premium, Redeem a Key and Open Account Settings. No sign-in
   anywhere.
2. Open an activation link (`node Scripts/mint-activation-link.mjs`): the window says Premium is on through a date a year
   away. Press ⌥⌘C: the code copies.
3. Quit the browser and PasswordPie, open PasswordPie again: still on.

## The newest password wins

**In one line:** change a password in Chrome, and PasswordPie fills the new one next time. The old one is a click away.

This is the version downloaded from passwordpie.com. The App Store version does not read Chrome.

### The problem

You change a password when a site asks, and Chrome saves it. Your database still holds the old one. Filling it fails,
and you have to work out which of the two values is right.

### What happens now

The newest password wins, whichever side it came from. There is no Save button, no notice and no list of conflicts on
the main screen. Older passwords go into a collapsed **previous passwords** section in the account's details, and one
click brings any of them back.

- Return, Copy, Fill and the browser extension always use the saved password.
- Chrome is never changed. Restoring an old password here does not change the website or Chrome either.
- For 7 days after a Chrome update the label reads `password · [Chrome] updated 2 days ago`. Passwords you changed
  here have no icon.
- An account with anything synced from Chrome has a small Chrome badge on its icon. A favorite shows only its star.

### Which password is newest

| Chrome's password | What happens |
|---|---|
| Changed later than the saved one | It becomes the saved password. The old one goes to previous passwords. |
| Older, or changed at exactly the same time | The saved password stays. Chrome's goes to previous passwords. |
| No date, a date of 0, or a date in the future | The saved password stays. Chrome's goes to previous passwords as `date unknown`. |
| Several Chrome profiles disagree | The latest change wins. The others go to previous passwords. |

Chrome's date is when that login's password last changed. The saved password's date is when PasswordPie changed it. If
PasswordPie did not, it is the time of the oldest saved version still holding this password, so favoriting an account
does not make its password look new.

### When it does not replace anything

A password is replaced only on the same account: one live saved item, the same username with the same capitals, the
same scheme, host and port, and an ordinary sign-in form. Anything else stays a separate row, so nothing overwrites
another account.

- An item marked keep-separate never takes a Chrome password.
- An item that serves several sites is not changed by one of them. Chrome's password goes to its previous passwords,
  and you can adopt it there.
- A database PasswordPie cannot write back in place, such as a CSV, is left alone.

### Previous passwords

Below strength, closed by default, with its count: `▸ previous passwords (2)`. Each row shows when the password was set
on top, and the value with **Restore** and **Copy** on the right. A Chrome password that was never used shows **Use** and
`not used yet`.

- Up to 10 passwords, each kept for 90 days from when it entered the list. Your own history setting does not affect it.
- The password most recently replaced is always kept. Passwords from Chrome that were never used go first.
- **Restore** takes one click and no confirmation, because the password it replaces moves into the same list. Chrome's
  change that you just undid does not come back. If you change the password in Chrome again later, that newer change wins.
- `⋯` on the open header has **Clear Previous Passwords**, which asks first, because it cannot be undone.

Keyboard: up and down move between rows. On a previous password, Return copies and never fills, and ⌘Return restores.
After Restore, the selection moves to the `previous passwords` header, where Return only folds the list.

### Many at once

More than 10 updates inside 24 hours, including the first time after upgrading, write nothing. One row appears in the
panel, and the panel still works normally:

`12 passwords changed in Chrome   Review   ×`

**Review** lists the accounts, read-only, with one **Apply 12 Updates** button. **×** keeps the saved passwords and does
not ask about that batch again. Chrome's values stay under previous passwords.

### When something goes wrong

It is silent when it works. If the update cannot be written, the details show:

`[Chrome] Couldn't update. Using the saved password.`  **Try Again**

The database is only replaced after the new file reads back correctly and the file on disk is still the one PasswordPie
opened, so another app's or a sync client's change is never overwritten. A failed Restore shows on its own row and
changes nothing.

### Settings

Under the Chrome switch in Preferences > Browsers: "Newer Chrome passwords replace saved ones. Chrome isn't changed."

### Demo script

Use a test database with `github.com` / `ann`, and Chrome signed in to the same account.

1. Change the password in Chrome. Press `⌘\`: the row shows the Chrome badge, and the details say `updated just now`.
2. Open **previous passwords (1)**. Press ⌘Return: the old password is back, and the Chrome one is in the list.
3. Change it in Chrome again: the newer change wins.
4. Change a dozen passwords, or use a database that is behind: the panel shows `12 passwords changed in Chrome`. Click
   **Review**, then **Apply 12 Updates**.

## Lock

**In one line:** press ⌘L and the vault locks with a click you can hear. The menu shows that it locked, then gets
out of your way.

### The problem

Locking used to be two clicks deep, in the gear menu. When it happened, the menu just vanished, so you could not tell
whether the vault locked or the menu only closed. And locking the Mac with the power button left the vault open: the
next person to press the shortcut saw every account.

The first version of the lock scene then showed the whole 360 pt lock screen inside whatever size the menu had. A
short menu cut off its top half, logo and all. And while a password was being checked, the form vanished and left
"Unlocking…" over a large empty space.

### What happens now

| What you do | What happens |
|---|---|
| Press ⌘L with the menu open | The vault locks. |
| Choose Lock in the gear menu | The same. ⌘L is shown next to it. |
| Lock the Mac: the power button, ⌃⌘Q, or the Lock Screen menu item | The vault locks, even if the screen never goes dark. |

Locking with the menu open plays a short scene, about 1.2 seconds in all:

1. The menu folds up into a small card, with the logo, "Locked" and the database name. The card keeps the menu's
   width and hangs from its top-left corner, so it is the same card whether the menu was a long list or a single
   line. The list is covered at once, and there is no password field, so nothing you type goes anywhere.
2. The logo settles and you hear the macOS padlock click, the same sound as the padlock in System Settings.
3. The card lifts slightly and fades out. Your screen is clear again.

Press the menu shortcut while it fades, and the card grows into the lock screen, ready for your password.

Locking while the menu is closed (idle, sleep, screen lock) is silent. Nobody wants a click from a Mac that is going to
sleep.

The sounds follow the system setting "Play user interface sound effects" in Sound settings. Turn that off and
PasswordPie is quiet too.

### Unlock

The lock screen is only as tall as what it holds: no empty band between Unlock and the Open / New links.

Press Return or Unlock and the form stays exactly where it is while the password is checked. The field and the links
dim, the button says "Unlocking…", and the logo's rim turns. Nothing moves or empties.

- **Right password.** The padlock's opening click plays, the form fades and the menu takes over.
- **Wrong password.** The window shakes, the password stays selected so you can retype it, and the line under the
  database name says what went wrong in red, in place of "Your passwords, kept safe." Typing puts the line back.

### Why ⌘L

⌘L is Lock in KeePassXC, Bitwarden and Strongbox, so it is the key people already try. It works only while the
PasswordPie menu is open, so it never takes ⌘L from another app, such as the address bar in a browser. The system's
own Lock Screen is ⌃⌘Q, which locks the Mac and, now, the vault with it.

### Settings

"When the screen locks or the screen saver starts" in Preferences covers the screen lock. It is on by default.

### Demo script

1. Press the menu shortcut and search for an account.
2. Press ⌘L. The menu folds into the Locked card, the padlock clicks, and the card fades away.
3. Press the menu shortcut. The lock screen is there, with an empty search behind it. Unlock: the form stays put,
   the button says "Unlocking…", then the padlock opens.
4. Lock again, then type a wrong password: the window shakes and the line under the database name turns red.
5. Press the power button once to lock the Mac. Log back in and press the menu shortcut: the vault is locked.

## Fill in the browser

**In one line:** in Chrome or Safari, press `⌘\` and the accounts for the site you are on are already at the top.
Press Return and PasswordPie fills the sign-in form. It never presses Sign In for you.

### The problem

Fill used to type: it pressed keys into whatever had focus. If the caret was in the wrong field, or the page was still
loading, the password went somewhere else. And to fill the site you were looking at, you first had to search for it,
although the browser already knew where you were.

### What happens now

With the PasswordPie extension in Chrome or Safari:

1. Press `⌘\` on a sign-in page. Above the usual menu, a group named after the site (`GITHUB.COM`) lists the accounts for
   that site, the first one selected. Accounts count as the same site when their website shares the domain you would
   register: `github.com`, `www.github.com` and `gist.github.com` are one site; `alice.github.io` and `bob.github.io` are two.
   An account's reset link counts as one of its websites here: on the page where you change the password, the account
   is listed and fills too ("A reminder to change a password").
2. Press Return. The panel closes and the username and password appear in the form. The page does not submit.

Typing in the search box works as always: the first letter replaces the site group with search results.

Clicking the PasswordPie button in the browser's toolbar does the same as `⌘\`: the panel opens over the browser with
the site's accounts at the top. There is no popup in between, and nothing to sign in to. ⌥⇧P in the browser does the same
(Chrome lets you change it under `chrome://extensions/shortcuts`). If PasswordPie is installed but not running, the button
starts it and then opens the panel. If it is not installed, it opens passwordpie.com in a new tab, to download it.
Right-click the button for **Scan QR code on this page** (see "Scan a two-step QR code") and, in Chrome, **Open
passwordpie.com**.

| What you press on an account | The site in the browser is the account's site | Another site, and the page shows a sign-in form | Another site, no sign-in form |
|---|---|---|---|
| Return | Fills this page | Adds this site to the account and fills this page | Opens the account's website in a new tab of the same browser, and fills it when it loads |
| ⇧Return (Fill) | Fills this page | The same as Return | The same as Return: a new tab, then fill |
| ⌥Return (Open and Fill) | Opens the website in a new tab and fills it | The same: a new tab | The same |

The middle column is "An account you pick on another site's sign-in page", below.

Return fills from the account's details too. Press → to see the username and password, then Return: with the username or
password selected it fills, exactly as Return on the account's row does. On the other fields of the details (the one-time
password, a website, notes, your own fields) Return keeps doing what that field's button does: open, or copy.

A sign-in that asks for the username first and the password on the next step gets both: the username now, and the password
when its field appears, within 30 seconds.

Without the extension, or in any other app, Fill types the username and password as before.

**Return without the extension.** Return on a login needs the extension to fill a page. Without it (not added yet, a
profile without it, a browser you did not allow, or one that has to restart first: "A browser that updated itself"),
Return used to open the account's website in a new tab and type there, even when you were already on that site's
sign-in page. Now it looks at the page in front first:

| The page in front | Return |
|---|---|
| A page of the account's site that shows a password box, with the caret in the username field (a text field of the page that is not the password box) | Types the username and password into this page, as ⇧Return does. No new tab |
| Anything else: another site, no password box, the caret in the password box, in the address bar or nowhere, a frame inside the page | Opens the account's website in a new tab and types there, as before |

PasswordPie reads this from the browser's window with the Accessibility access it already has for typing, after the
panel has closed and right before it types. It is as careful as it is because typing is blind: keys go wherever the
caret is. In the address bar they would go to the search suggestions; with the caret in no field they would be the
page's keyboard shortcuts. So when PasswordPie cannot tell that the caret is in a sign-in form of the account's own
site, it opens the website as it always did. It reads only where the caret is and whether the page has a password
box, never what is typed in any field. Put the caret in the username field before you press `⌘\`.

It does this only in a browser it can tell by its signature: Safari, or a browser built on Chromium signed by its
developer. Any app can call itself a browser and say it shows your bank's sign-in page; PasswordPie does not type a
password on Return into an app on its word alone. Over an app that is not a browser, Return can type a password, but
only into the password box that had the caret when you opened the menu, for the account you picked yourself ("Return
types into an app's password box"): no page is choosing the account there. A browser that has to restart first ("A browser that updated
itself") cannot be told that way, so there Return opens the website as before. ⇧Return types into the app in front,
whatever it is, as it always did: that is what it is for.

### An account you pick on another site's sign-in page

**In one line:** on a sign-in page, the account you pick fills that page, and the page's site is added to the account,
so next time it is already at the top.

**The problem.** One account often signs in at more than one address: a company account on each of the company's
tools, a Microsoft account on `live.com` and `office.com`, a shop's account on its checkout domain. You open the panel
on a sign-in page because you want to sign in there. But when the account you picked did not list that site,
PasswordPie opened the account's own website in a new tab and filled that one. The page you were on stayed empty, and
an account with no website at all asked for Accessibility access to type instead.

**What happens now.** The page in front shows a sign-in form, and you pick an account that does not list its site
(by searching, or from Favorites):

1. Press Return. The panel closes, and the username and password go into the page you are on. No new tab opens.
2. The site is added to the account as one more website, such as `https://portal.northwind.example`. An account that
   had no website gets it as its website.
3. A small bubble at the bottom of the screen says "portal.northwind.example is now a website of Northwind SSO", with
   **Undo**. It never takes the keyboard, leaves after 6 seconds, and waits while the pointer is on it. Undo takes the
   website off the account again; what was filled stays in the form.
4. The next time you press `⌘\` on that site, the account is in the site's group at the top, and Return fills it.

Return from the account's details does the same, and so does ⇧Return. ⌥Return still opens the account's own website
in a new tab.

A sign-in form means a password field on the page, or a username field that the site marks as one or that the caret is
in. The extension tells PasswordPie only yes or no.

**When it does not apply.**

- The page shows no sign-in form: Return opens the account's website in a new tab and fills it, as before.
- The page is plain `http://` (other than this Mac's own `localhost`): nothing is added, and Return works as before.
  Add such an address in the editor if you want it.
- The extension is older than 0.8.0. It does not say whether the page has a sign-in form, so Return works as before.
- Without the extension, Fill types the username and password as before.
- The account has no password to fill.
- The database could not be saved: nothing is added and nothing is filled, and PasswordPie says why, as for any save.
- An account from Chrome is saved into your database with the new website, as when you star it. Chrome is not changed.

**Look at the address first.** The site's group at the top lists only the accounts of the site you are on, so a
look-alike address never offers you an account by itself. An account you search for and pick on a sign-in page goes
into that page, as if you had typed it there, and the bubble names the site that was added. If that is not the site
you meant, press **Undo** and do not submit the form. Undo takes the website off the account; it cannot take back what
is already in the page, and a page can read its own fields. If you filled a page you do not trust, change that
password.

### Getting the extension

When Chrome is in front and the profile you are using has no connected extension, the panel's first line, above the
search box, is **Add Chrome Extension…** with Chrome's icon. Click it to open PasswordPie's page in the Chrome Web
Store, in that Chrome profile. Once the extension is installed and talking to PasswordPie, the line goes away.

Safari has the same line, **Enable Safari Extension…**. It opens Safari's Extensions settings with PasswordPie selected,
where you turn it on.

The same two are always in **Preferences > Browsers**, under Extensions, whether or not a browser is in front. Each browser has
a line that says where it stands (**Connected**, **Connected in 2 profiles**, **Not connected**; **On** or **Off** for
Safari) and its button: **Add Chrome Extension…**, and **Enable Safari Extension…** (**Open Safari Settings…** once it
is on). **Add Chrome Extension…** stays there after Chrome is connected, because another profile may still need it.
**Browser Extensions…** in the gear menu, and in the menu that Option-clicking the menu bar icon opens, goes straight
to that pane.

Chrome is in the version downloaded from passwordpie.com. The App Store version has Safari only, for now. Other browsers
built on Chromium get the same line and the same rows once you allow them ("Other browsers built on Chrome").

### More than one Chrome profile

Chrome keeps extensions per profile, so the PasswordPie extension in your work profile does nothing for your personal
one. PasswordPie goes by the profile whose window is in front:

- **A profile with the extension.** The site group is that window's tab, and Return fills that tab. A tab in another
  profile is never filled, even when it is on the same site.
- **A profile without it.** The first line is **Add Chrome Extension…**, and it opens the store page in that profile.
  Until it is installed there, PasswordPie does not go by what another profile's extension says: the site group comes
  from the window's address when PasswordPie has Accessibility access, and is left out when it has not, and Fill types
  the username and password, as in any app without the extension ("Return without the extension").
- **An Incognito window** counts as a profile without the extension, until you turn on "Allow in Incognito" for
  PasswordPie in `chrome://extensions`.

To add the extension to another profile later, bring a window of that profile to the front in Chrome, then choose
**Add Chrome Extension…** in Preferences: the store page opens in the profile you used last.

### A browser that updated itself

**In one line:** a browser that updated itself in the background keeps filling, without being restarted.

**The problem.** Chrome, and the browsers built on it, update themselves while they run: the app on your disk becomes
the new version, and the windows you have open keep running the old one until you restart the browser, which can be
days later. PasswordPie lets a browser in only after checking its signature, and that check reads the app on disk. Disk
and running browser no longer matched, so PasswordPie stopped trusting a browser it had been filling all week. The
panel then said **Add Chrome Extension…**, although the extension was installed, and Return opened the site again in a
new tab instead of filling the page you were on.

**What happens now.**

- **A browser PasswordPie has already checked keeps working.** PasswordPie remembers each browser it checked, by the
  exact program that was running. After the update, macOS itself still says which program the open browser is.
  When that is one PasswordPie checked, it is the same browser: the site's accounts are at the top and Return fills,
  as before the update. You notice nothing. A browser you did not allow stays not allowed.
- **A browser PasswordPie has not checked since it started must restart, and the panel says so.** PasswordPie keeps
  what it checked in memory only. So when the browser updated first and PasswordPie was started (or restarted, or
  updated) afterwards, it has nothing to know the open browser by. With that browser in front, the panel's first line
  is then **Restart Chrome to Reconnect**, with the browser's icon, where **Add Chrome Extension…** would
  be. For another browser it names it: **Restart “ego lite” to Reconnect**. The line is not a button:
  PasswordPie does not quit your browser. Restart the browser when it suits you (Chrome shows **Relaunch** in its own
  menu), and the line is gone.
- **Until then, ⇧Return types as in any app, and Return opens the website in a new tab.** PasswordPie cannot tell
  which browser this is before it restarts, and on Return it types only into a browser it can tell ("Return without
  the extension", above).

**When it does not apply.**

- A browser without the PasswordPie extension keeps **Add Chrome Extension…**: only a browser whose extension tried
  to connect is told to restart.
- A browser you said no to keeps **Allow “ego lite” to Fill Passwords…**, unless it has to restart first: it cannot
  be asked about before that.
- Safari is not affected: its extension is part of PasswordPie and is checked another way.
- Only in the version downloaded from passwordpie.com, like Chrome's extension itself.

**Why it is safe.** PasswordPie writes down a browser only after the full signature check passed, and only in its
own memory, where no other program can add to the list. What it trusts later is the Mac's own word that the running
program is still exactly the one that passed. A program that was changed, or one that was debugged, does not get
that word. Nothing that would have been refused before is let in.

#### Demo

1. Chrome with the extension, PasswordPie running. Open github.com/login, press `⌘\`: GITHUB.COM is at the top, Return
   fills.
2. Let Chrome update itself (**Chrome > About Google Chrome** downloads it and shows **Relaunch**). Do not relaunch.
3. Press `⌘\` on github.com/login again: the same group, and Return fills. Before, the first line was
   **Add Chrome Extension…**.
4. Quit PasswordPie and open it again, Chrome still not relaunched. Press `⌘\` in Chrome: the first line is
   **Restart Chrome to Reconnect**.
5. Relaunch Chrome. Press `⌘\`: the line is gone, and Return fills through the extension.
6. Return without the extension: in a Chrome profile that does not have it, open github.com/login, click the
   username field, press `⌘\`, pick the account, Return. The username and password are typed into this page, and no
   new tab opens. Click the address bar first and do it again: a new tab opens, as before.

### Other browsers built on Chrome

**In one line:** Edge, Brave, Arc, Vivaldi, ego lite and every other browser built on Chromium work like Chrome, after
you allow each one once.

These browsers run the same PasswordPie extension, from the Chrome Web Store. PasswordPie needs no update for a new
one: it recognizes a browser built on Chromium by the browser itself, finds where that browser keeps its extensions,
and connects it there.

1. Add the PasswordPie extension to the browser from the Chrome Web Store. (Edge asks you to turn on "Allow extensions
   from other stores" first.) When the browser is in front without the extension, the panel's first line is
   **Add Chrome Extension…** with that browser's icon, and it opens the store page in that browser.
2. The first time the browser connects, PasswordPie asks, once, in a window of its own:

   > PasswordPie
   > **Allow “ego lite” to fill passwords?**
   >
   > ego lite (with its icon)
   > Signed by CITRO LABS PTE. LIMITED
   >
   > It gets the username and password of each account you pick.
   > **Only allow it if you added the PasswordPie extension to ego lite yourself.**
   > You can change this in Preferences > Browsers.
   >
   > **Don't Allow** · **Allow**

   The two buttons look the same and neither is the default: Return and Escape answer nothing, so a key pressed by
   accident neither lets a browser in nor shuts it out. Click **Allow**. PasswordPie keeps working while the window
   waits, and the browser stays unconnected until you answer.
3. That answer stays. **Allow**: the browser works exactly like Chrome, profiles included: `⌘\` puts the site's accounts
   at the top, and Return fills the page. **Don't Allow**: its extension gets nothing, and Fill types the username and
   password as in any app. PasswordPie does not ask again by itself. To be asked again:

   - With that browser in front, the panel's first line is **Allow “ego lite” to Fill Passwords…** with the browser's
     icon, where **Add Chrome Extension…** would be. Click it, and the question opens again.
   - Click the PasswordPie button in that browser's toolbar. The question opens again, instead of the panel.

   The same question, the same two buttons. A browser you said no to cannot make the question come back more than once
   every 10 seconds.

Google Chrome, and Chrome Beta, Dev and Canary, are never asked about: they are signed by Google.

Why it asks: the extension reaches PasswordPie through a small helper that the browser starts. Any program could start
that helper and claim to be a browser. PasswordPie lets in a program only when it is a browser built on Chromium,
signed by a developer Apple knows, and allowed by you. Your answer is tied to that browser and its developer: another
app with the same name, signed by someone else, is asked about again.

**Preferences > Browsers** lists each browser you answered, under Chrome: its icon and name, where it stands
(**Connected**, **Connected in 2 profiles**, **Allowed**, or **Not allowed**), and a button that changes your answer,
**Don't Allow** or **Allow**. **Don't Allow** disconnects it at once.

#### When it does not apply

- A browser not signed by a developer Apple knows, such as a Chromium you built yourself, is never connected. Fill
  types the username and password.
- A browser opened for the first time after PasswordPie started can take up to a minute to connect: the extension
  tries again every minute, and at once when you switch tabs.
- A browser started with its own `--user-data-dir` outside `~/Library/Application Support` is not found.
- Firefox and other browsers not built on Chromium have no PasswordPie extension yet.
- Like Chrome, only in the version downloaded from passwordpie.com.
- Agent logins go to Google Chrome or Safari only, never to another browser built on Chrome.

#### Demo

1. Install ego lite. Add PasswordPie to it from the Chrome Web Store.
2. Within a minute PasswordPie asks: **Allow “ego lite” to fill passwords?** Click **Allow**.
3. In ego lite, open github.com/login and press `⌘\`. The top group is GITHUB.COM. Press Return: both fields fill.
4. Open **Preferences > Browsers**: ego lite says **Connected**. Click **Don't Allow**: it says **Not allowed**, and
   `⌘\` on the same page no longer fills through the extension.
5. With ego lite in front, press `⌘\`: the first line is **Allow “ego lite” to Fill Passwords…**. Click it, then
   **Allow** in the question: ego lite says **Connected** again.

### What it will not do

- Fill a page from another site than the account's by itself. The domain is checked by PasswordPie, not by what the page
  says, and a look-alike domain is offered no account. Only an account you pick yourself on a sign-in page goes into
  another site's page, and that site is then added to the account, with Undo ("An account you pick on another site's
  sign-in page").
- Fill a frame from another site inside the page, such as an ad or an embedded widget.
- Fill a plain `http://` page with an account saved for `https://`.
- Fill anything while PasswordPie is locked.
- Hold on to a request: if no matching page shows up within 30 seconds, it is dropped. Each Return fills once.

### Privacy

- The site of the tab you are on (such as `https://github.com`, never the page or anything after it) goes from the
  extension to PasswordPie on your Mac, to find the accounts for it, with a yes or no on whether the page shows a
  sign-in form (nothing about the form or what is typed in it). Chrome's extension also says whether a window of
  its profile is in front, and nothing else about your windows. It is kept in memory only, never written to disk or
  to a log, and never sent anywhere else.
- The username and password go only to the page you asked to fill, and only while PasswordPie is unlocked.
- The extension and PasswordPie check each other: Chrome lets only PasswordPie's extension start PasswordPie's helper, and
  PasswordPie answers only programs signed by Image AI, LLC.

### Demo script

Use a database with a GitHub login, and the PasswordPie extension installed in Chrome.

1. Open Chrome without the extension. Press `⌘\`: the first line is "Add Chrome Extension…". Install it; press `⌘\` again:
   the line is gone.
2. Go to github.com/login. Press `⌘\`. The top group is GITHUB.COM, with the login selected. Press Return: both fields fill,
   and the page stays on the sign-in form.
3. Reload the page. Press `⌘\`, press → to open the login's details, then Return: both fields fill the same way.
4. Go to example.com. Press `⌘\`, type `github`, press Return. A new tab opens github.com/login and fills it.
5. Open the sign-in page of a site no account lists, such as `http://localhost:8787/demo/login` from
   `extension/dev/mock-site.mjs`. Press `⌘\`, type `github`, press Return: no new tab opens, both fields fill on this
   page, and a bubble says "localhost:8787 is now a website of GitHub", with Undo. Press `⌘\` again: the top group is
   LOCALHOST:8787 with GitHub in it. Do it once more and click Undo: the group is gone.
6. Lock PasswordPie with ⌘L and try again: nothing is filled until you unlock.
7. Repeat 2 to 5 in Safari after "Enable Safari Extension…".
8. Two Chrome profiles, the extension only in the first, both on github.com/login. In the first, `⌘\` shows GITHUB.COM
   and Return fills. Click the second profile's window and press `⌘\`: the first line is "Add Chrome Extension…", and
   ⇧Return types into this window; the first profile's tab stays empty. Click the line: the store page opens in the
   second profile.
9. Open Preferences from the gear menu's Browser Extensions…: Chrome says "Connected", with Add Chrome Extension… next
   to it.

## Site icons without telling anyone

**In one line:** accounts show their site's logo, and PasswordPie never asks an icon service for one. The best-known sites'
logos come with the app; the browser extension fills in the rest as you visit your own sites.

### The problem

A logo next to each account makes the list quick to scan. The usual way to get logos is to ask an online icon service
for every website in the database. That tells the service which sites you have accounts on, which is exactly what a
password manager should keep to itself.

### What happens now

- The logos of the 100 most popular sites (Google, GitHub, Wikipedia, …) are built into PasswordPie. Those accounts show
  their logo from the first launch, offline.
- Any other account shows its letter tile at first. The next time you open that site in Chrome or Safari with the
  PasswordPie extension, the extension hands PasswordPie the site's own icon, the one the tab shows. The account's
  row picks it up straight away, and it stays from then on.
- PasswordPie asks the extension for an icon only when the tab's site has an account in your database and that account
  has no logo yet. On every other site, the extension sends nothing.
- Without the extension, accounts outside the top 100 keep their letter tile.

### Where the logos live

- Logos from the extension are kept in PasswordPie's cache folder on this Mac (`~/Library/Caches`), under scrambled
  names. They are not written into your database file, so your KeePass file does not change and other KeePass apps are
  not affected. They are not synced to your other Macs.
- macOS may clear the cache to free space; the logos come back the next time you visit those sites.
- Later, there may be an option to save them into the database as KeePass custom icons, so they sync with it.

### What it will not do

- Ask Google or any icon service for a logo, so no icon service learns which sites you have accounts on. The app itself
  makes no network request for icons. The extension downloads the logo only from where the page you are on already
  loads it (the site, or the image host the page names), over https (plain http only from a page that is itself plain
  http), without cookies, and only when PasswordPie asked for it.
- Ask for a logo of a site you have no account for, or learn which pages you visit: the extension tells PasswordPie only
  the site of the tab, as it already does to find accounts.
- Take an icon it did not ask for, an icon for another site than the one it asked about, or something that is not a small
  image.

### Demo script

Use a database with a GitHub login and a login for a smaller site (say `news.ycombinator.com`), and the PasswordPie
extension in Chrome. Turn off Wi-Fi.

1. Press `⌘\`. GitHub shows its logo; the smaller site shows its letter tile.
2. Turn Wi-Fi back on and open the smaller site in Chrome. Press `⌘\`: its row now shows the site's logo.
3. Quit PasswordPie and open it again: the logo is still there.

## Premium in the browser

**In one line:** with Premium, the two-step code fills itself on the page after the password, so a sign-in with a code
is one Return.

### The problem

Filling the username and password got you to the "Enter the 6-digit code" page, and there you had to open PasswordPie
again, find the item and copy its code.

### What happens now

1. Press `⌘\` on a sign-in page and Return on an account that has a two-step code. The username and password fill, as
   before.
2. Press Sign In. When the page asks for the code, within 30 seconds, PasswordPie fills it: into one field, or one digit
   per box when the page splits it. It does not press Verify for you.

The code also fills when it is on the same page as the password. It fills once per Return; if the site rejects it, copy
a fresh one from the panel.

The extension has no account and no sign-in. It asks PasswordPie on this Mac for the code, and the app answers when it
has Premium: a purchase in the App Store version, an activation in the downloaded one (see "Premium: two-step codes").

### The toolbar button

A click on the toolbar button opens PasswordPie, as `⌘\` does. It never opens a popup: the extension has nothing of its
own to show.

Right-click the button for the rest. These lines are above the browser's own (Pin, Manage Extension…):

| Line | What it does |
|---|---|
| **Scan QR code on this page** | Reads the two-step QR code the page shows. See "Scan a two-step QR code". |
| **Open passwordpie.com** | Opens the website in a new tab. In Chrome only: the Safari extension also ships inside the App Store app, which does not send you to a site that sells Premium. |

The same scan is in the page's own right-click menu, as **Scan QR code with PasswordPie**, so you can right-click the QR
code itself.

### Without Premium

The username and password still fill. On the code page, a small note appears in the corner for 8 seconds:
"PasswordPie Premium fills two-step codes for you. Upgrade". It takes no focus and fills nothing. **Upgrade** opens the
Premium window of PasswordPie on this Mac, the one a locked code's row opens: the plans in the App Store version, Get
Premium on passwordpie.com in the downloaded one. The extension itself links to no shop, and is the same in both.

### Privacy

- The code is made on your Mac when the page asks for it, goes only to that page, and is never saved or logged.
- The extension knows nothing about Premium. It asks for the code, and gets one or does not.
- The extension stores nothing in the browser: no account, no session, no token.

### Demo script

Use the demo pages (`node extension/dev/mock-site.mjs`, then `pnpm build:chrome`) and a database item "Demo" with website
`http://localhost:8787`, username `ada`, any password, and two-step code
`otpauth://totp/Demo:ada?secret=JBSWY3DPEHPK3PXP&issuer=Demo`. Build the app with `make install` (or a debug build in a
bundle signed the same way: the bridge checks signatures); only those trust the test key.

1. Click the toolbar button: the PasswordPie panel opens over the browser. No popup.
2. Open `http://localhost:8787/demo/login`, press `⌘\`, Return on Demo, then Sign In. The code page shows six empty
   boxes and the note in the corner. Click Upgrade in the note: the Premium window of PasswordPie opens.
3. Open an activation link (`node Scripts/mint-activation-link.mjs`): the window says Premium is on.
4. Repeat 2: the six boxes fill. Press Verify: "Welcome back, Sam".
5. Right-click the toolbar button: Scan QR code on this page and Open passwordpie.com (Safari: the scan only).

## A new database says what to do next

**In one line:** open PasswordPie on a new, empty database and the menu leads with a "Get Started" group: the ways to
fill it, each with one line on what it does.

### The problem

A first-time user with an empty database saw one row, Password Generator, already highlighted. Resting the pointer on
it did nothing, because the row was selected before the pointer got there and hover only reacted to a change of row.
There was nothing else in the menu and no hint of where passwords come from. A first fix added the three actions as
plain menu rows under a greyed-out "No items yet", after the generator; they read like any other menu command, and
said nothing about what they lead to.

### What happens now

The menu of an empty database (nothing outside the Recycle Bin) is:

- A **GET STARTED** group header, in place of "No items yet".
- Two-line rows, each with an orange icon tile, a title and one line under it:
  - **Import Passwords…** — "From a browser or a password manager". Opens Preferences at Import, which leads
    through the export and takes the file ("Import with a guide"), in both builds.
  - **Sync Chrome Passwords…** — "Search what Chrome saved on this Mac". Opens Preferences at Browsers. Only in the
    download from passwordpie.com; the App Store app cannot read Chrome. It does not turn sync on by itself: that asks
    macOS for the Chrome key, and you should see why first. With sync on, Chrome's passwords show up in search next to
    your own, read from Chrome's files on this Mac, and Chrome is never changed.
  - **New Item** — "A login, card, identity, note or password". Opens a submenu of those five kinds, as New Item
    in the gear menu does; each opens the editor on its form ("A form for each kind of item").
- A separator, then **Password Generator**, last. Resting the pointer on it opens the generator after 0.2 s, like any
  submenu.

Import Passwords… is selected when the menu opens. The arrow keys move through the actions and the generator; Return or
a click runs a row and hides the menu. The pointer on an action row only selects it. VoiceOver reads a row's title, then
its line.

The group goes away with the first item, and the menu is the usual one, with the generator back near the top. When the
browser is on a site with saved accounts, those come first and hold the first selection, as always. Searching an empty
database still says "No items found".

Hover works the same for any row that is selected but not open: the first row of a full menu (Favorites, or the site
the browser is on) opens when the pointer moves onto it, and an account the arrow keys moved to shows its details.

### Demo script

1. Choose New Database… in the gear menu and create one. The menu shows "Get Started", Import Passwords… highlighted,
   the other actions, and Password Generator at the bottom.
2. Move the pointer onto Password Generator: the generator opens.
3. Choose Import Passwords…: Preferences opens at Import, on the list of sources. Close it.
4. Open the menu, choose New Item → Login, and save an item. Open the menu again: the group is gone, and the item's
   category is there.

## Scan a two-step QR code

**In one line:** when a website shows the QR code for two-step sign-in, PasswordPie reads it from the page or from a
screenshot, so the code lands in the right item without typing a secret.

### The problem

Turning on two-step sign-in, a site shows a QR code and asks for the 6-digit code it makes. PasswordPie took only the
secret as text: you had to find the site's "can't scan it?" link, copy a long Base32 string and paste it into the item
editor. Most people gave up and used their phone.

### What happens now

**From the browser (with the extension).** On the page that shows the QR code:

1. Right-click the QR code (or anywhere on the page) and choose **Scan QR code with PasswordPie**. Or right-click the
   PasswordPie button in the toolbar and choose **Scan QR code on this page**.
2. PasswordPie opens an **Add Two-Step Code** window over the browser: the site and account the QR code names, and the
   item to add it to, already chosen. The best guess is the item for this site whose username is that account; other
   items for the site are listed under it. An item on another site that only names the issuer is listed, not chosen. You
   can search for any other item, or choose **New Item**.
3. Press **Add**. The window shows the current code, with **Copy**. If the page has a field for the code, the extension
   fills it, as it does after a sign-in. Press the site's Verify button yourself.

If PasswordPie is locked, it asks you to unlock first, then shows the window. Nothing is saved until you press Add.

A scan that finds nothing to hand over says why in a small note in the corner of the page, for 8 seconds, like the note
about Premium. When the page cannot show a note (a browser page, such as Settings), the toolbar button carries a "!" for
a few seconds and its tooltip says why.

**From a screenshot or an image, in the item editor.** Press ⌃⇧⌘4 and drag over the QR code: macOS copies it to the
clipboard. In the item's editor, click the QR button at the end of the **One-time password** row. The row fills in, and
the current code shows under it. The button's menu also has **Choose Image…**. You can also drag an image (or its file)
onto the row, or paste it into the field with ⌘V. A copied `otpauth://` link works the same way.

Scanning and saving the secret is free. Seeing the code needs Premium: without it, the window and the editor show the
code row locked, six dots and **Upgrade to unlock**, as an item's details do.

### Replacing a code

If the item already has a two-step code, Add asks **Replace the existing code?** first. Replace keeps the old one in the
item's history in the database file, where KeePassXC and other KeePass apps show it, so a slip can be undone.

### What it will not do

- Scan anything you did not ask it to. The extension looks at the page only when you choose Scan in a right-click menu;
  a page cannot ask for it, and nothing scans by itself.
- Send the picture or the secret anywhere. The QR code is read on your Mac (the app uses macOS's own Vision) and inside the
  browser extension. The secret goes only from the extension to PasswordPie on this Mac. Nothing is stored in the browser
  or logged.
- Tell the page or the extension what is in your database. The extension hands the QR code over and learns only that
  PasswordPie got it.
- Keep a scan you did not confirm: it is dropped after 2 minutes, when you press Cancel, or when you scan another one.
- Record the screen or use the camera. On a page whose QR code the extension cannot read directly, it takes one picture of
  the visible tab, as a screenshot would, and only after you chose Scan.
- Counter-based (HOTP) codes, Steam codes, and Google Authenticator's "Transfer accounts" export. Each gets a plain message.

### When something goes wrong

| What happened | What you see |
|---|---|
| No QR code on the page or in the image | "No QR code found." |
| The clipboard has no image and no `otpauth://` link | "Copy a screenshot of the QR code first, or an otpauth:// link." |
| A QR code that is not for two-step sign-in | "This QR code is not a two-step code. Two-step QR codes start with otpauth://." |
| A counter-based code | "This is a counter-based (HOTP) code. PasswordPie makes time-based codes only." |
| Google Authenticator's export | "This is a Google Authenticator export. Scan the QR code the website shows instead." |
| A damaged secret, or unusual settings | One line saying which: the secret, the number of digits (6 to 8), the time step, or the algorithm (SHA1, SHA256, SHA512) |
| Two minutes passed before Add | "This scan has expired. Scan the QR code again." |
| The item was moved to the trash or removed before the code was saved | "That item is no longer in the database. Choose another." The scan stays. |
| PasswordPie is not running | The extension starts it, as a click on its toolbar button does |

### Demo script

Use a database with an item "Demo" (website `http://localhost:8787`, username `ada`), and a page showing the QR code for
`otpauth://totp/Demo:ada?secret=JBSWY3DPEHPK3PXP&issuer=Demo`.

1. Open the page in Chrome. Right-click the QR code and choose Scan QR code with PasswordPie. The Add Two-Step Code
   window shows Demo and ada, with the Demo item chosen. Press Add: the code shows, counting down. Copy it.
   Right-click a page without a QR code and choose the same: the note in the corner says "No QR code found on this page."
   Right-click the toolbar button and choose Scan QR code on this page: the same window.
2. Scan again and press Add: "Replace the existing code?" Press Replace.
3. Lock PasswordPie with ⌘L and scan again: the unlock screen opens first, then the window.
4. In PasswordPie, open a new item's editor. Press ⌃⇧⌘4 over the QR code, then click the QR button in the One-time password
   row: the link fills in and the code shows. Save.
5. Copy some text and click the QR button: "Copy a screenshot of the QR code first, or an otpauth:// link."

## Updating from PasswordPie 0.1.0

PasswordPie 0.1.0 had another identity on the Mac. The next version is the same app under the name it keeps from now on,
so macOS treats it as new in a few places.

### What carries over

Your databases, the list in Preferences, the shortcuts and every other setting. The Chrome extension keeps working, with
the version you have and with the next one.

### What asks again, once

- **The master password.** The first unlock is with the master password; Touch ID works again from the next lock.
- **A key file**, if a database has one: choose it on the lock screen once more.
- **Accessibility access**, at the first Fill: macOS asks again. In System Settings, PasswordPie may be listed twice;
  turn on the one that is off. The other one can be removed with −.
- **The Safari extension**: turn PasswordPie on again in Safari > Settings > Extensions.
- **AutoFill**, if you turned PasswordPie on in System Settings > General > AutoFill & Passwords: turn it on again there.
- **Premium**: press Activate in your account settings on passwordpie.com again.

Nothing asks about what the old version kept in the keychain: it is left alone. One prompt can come from Chrome, not
from the update: with Chrome passwords turned on, macOS asks once more whether PasswordPie may use "Chrome Safe
Storage". Choose Always Allow, as the first time.

## A key file that stays on this Mac

**In one line:** give a database a second key, a small file that stays on your Mac. A copy of the database that leaks
from a cloud folder cannot be opened with the master password alone, and every day you still unlock with just the
password or Touch ID.

### The problem

A KeePass database is one file, usually in a cloud folder so it reaches every device. If that folder leaks and the
master password is weak or reused, everything in it is readable, two-step secrets included. Encrypting the two-step
field separately would not help: the same password would open it. What helps is a second key the thief does not have,
the way 1Password's Secret Key stays on your devices. KeePass has one already, the key file, and KeePassXC, KeePassium
and Strongbox all understand it. PasswordPie could only use one for old KeePass 1 imports.

### What happens now

**Preferences > Database > Key file**, for the database that is open:

- **Add Key File…** makes a new key file: 32 random bytes in the KeePass XML 2.0 format that KeePassXC writes. You
  choose where to save it. PasswordPie reads the saved file back and checks it, then saves the database again,
  locked with the password and the key file. Saving it in the database's own folder asks again, because that folder is
  usually the one that syncs.
- **Use Existing Key File…** uses a file you already have, such as one from KeePassXC.
- **Remove Key File…** goes back to the password alone.
- **Forget Key File** forgets it on this Mac only. The database still needs it; the next unlock asks for the file.

Each change asks first, with the same warning: *Without this key file, the database cannot be opened, and PasswordPie
cannot recover it. Keep a backup somewhere else: not in the database's folder, and not in the same cloud storage.*

The database is written to a new file first. PasswordPie opens that file with the new keys, and only then replaces the
database. If anything fails, the database is left as it was and still opens with the old keys. The copy PasswordPie
keeps beside the database (`.snapshot`) is replaced too, so no file in that folder opens with the password alone.
Older copies elsewhere, such as your cloud's version history or a Time Machine backup, still open with the old keys.

**Unlocking.** The first time a database opens with a key file, PasswordPie keeps the key file in this Mac's login
keychain, for that database only. From then on the lock screen shows the file's name under the password field, and you
type the password or use Touch ID as before. The × next to the name forgets it, like Forget Key File. Choosing the
file again on the lock screen keeps it again after the next unlock.

**A new database** can have a key file from the start: Add Key File… on the New Database screen, under the two
password fields, makes a new one or uses an existing one.

**Change Master Password…** sits below it: the current password, then the new one twice. The key file stays as it
is.

A wrong password with a key file says "Incorrect password or key file." A damaged key file (a KeePass XML file whose
checksum does not match) says so, instead of blaming the password.

A database another app gave a key file (KeePassXC, KeePassium, Strongbox) opens the same way: choose the key file on
the lock screen once. PasswordPie reads every KeePass key file format: XML 1.0 and 2.0, a 32-byte file, a 64-character
hex file, and any other file, whose contents become the key.

### When it does not apply

- Imported files (CSV, 1Password, Bitwarden, Proton Pass) have no key file. A KeePass 1 database with a key file keeps
  it: the `.kdbx` written from it uses the same password and key file.
- Changing keys needs a `.kdbx` that PasswordPie can write, opened and unlocked.
- No hardware keys (YubiKey) and no challenge-response.
- Databases you already have are never given a key file or changed by themselves.

### Privacy

The key file never leaves this Mac. PasswordPie keeps a copy of its contents in the login keychain, next to the
Touch ID secret, so the App Store version needs no access to the place you saved it. Removing the database from the
list in Preferences forgets it too; the file you saved stays where it is.

### Demo script

1. Open a database and choose Preferences > Database > Add Key File…. Read the warning, choose Continue, and save the
   key file to Documents.
2. Lock with ⌘L. Open the menu: the lock screen shows the key file's name. Type the master password: it unlocks.
3. Copy the `.kdbx` to another folder and open that copy in KeePassXC with the password only: it refuses. Add the key
   file: it opens.
4. On PasswordPie's lock screen, click × next to the key file's name. Type the password: the window shakes, "Incorrect
   password." The password alone no longer opens it.
5. Choose Key File…, pick the file in Documents, and unlock. The name is back for the next time.

## Edit every field of an item

**In one line:** the editor shows everything an item holds: add a second website, and rename, change or delete
any other field, including the ones an import brought in.

### The problem

The editor had one Website box and no rows for anything else. An account that works on two sites (a shop and its
checkout domain) could only get its second website from an automatic merge or from Chrome. Fields from an import or a
merge (`no_name_eeaae`, `Group (2)`, a second title) showed in the details and, on a merged item, as a read-only list
in the editor. There was no way to fix or delete them.

### What happens now

The editor is one sheet: the site icon, the title and a star for Favorite at the top, then rows with the name on the
left and the value beside it.

**Websites.** Under the last Website row is **Add Website**. Press it for one more row; each website ends with a **−**
that removes it. Every website counts the same: search finds the item by any of them, and Fill offers the item on any
of them. Websites that came from a merge, from Chrome or from an import are rows here too.

- Remove or clear the first website and the next one takes its place.
- An empty row is dropped when you save.

**Other fields.** Every field without a row of its own is listed under **Other fields**: its name on the left, its
value on the right, and a **−** that deletes it. Both the name and the value can be changed. A protected field shows
dots; the eye in its row shows the value. **Add Field** at the end adds an empty row: type a name and a value.

- A row with no value is dropped when you save. A value with no name is saved as "Field".
- A name another field already has gets a number: a second "PIN" is saved as "PIN (2)".
- Nothing changes until Save. Cancel keeps the item as it was.

**Unnamed form fields.** Some imports save every input of a sign-in form, and give the ones without a name a made-up
one such as `no_name_eeaae`. These are kept apart, in one folded line under Other fields: "Unnamed form fields" and how
many. Open it to see them. **Remove All…** deletes them together, after asking; **−** deletes one. Give one a real
name and, from the next time you open the editor, it is listed with the other fields.

**Merging.** The last group has **Merge with matching accounts**, on by default: accounts with the same website,
username and password become one item. Turn it off to keep this item on its own. A merged item says "Merged from 2
accounts" there, with **Split…**.

**Cards, identities, notes.** Each kind of item has its own form ("A form for each kind of item"). Websites and
Merging belong to the Login form, Password reminder to Login and Password; Other fields, Add Field and the one-time
password are in every form.

### When it does not apply

- A merged item's **Split** restores the accounts from before the merge, with the fields they had then. A field you
  deleted from the merged item comes back in the account it came from.
- Chrome is never changed. Editing a Chrome login's websites saves a copy in your database, as any other edit of it.
- The one-time password, previous passwords and PasswordPie's own bookkeeping are not in the list; they have their
  own rows or none.
- Cards and identities are not filled in the browser yet.

### Demo script

1. Open an item for `https://store.steampowered.com` and choose Edit. Press Add Website, type
   `https://checkout.steampowered.com/login/`, and Save. The details show two websites. Open the checkout page in
   Chrome and open PasswordPie: the item is offered.
2. Edit it again and press − on the second website. Save: one website.
3. Edit an imported item with a field `no_name_eeaae`. Press − on that row and Save: the details no longer show it.
4. Choose New Item → Credit Card, type a card number and Save: the item is under Credit Cards.
5. Edit an item with four `no_name_…` fields: under Other fields is one line, "Unnamed form fields 4". Open it,
   rename one to "Language" and Save. Edit again: Language is under Other fields, and the line says 3. Open it, press
   Remove All…, confirm, and Save.

## A form for each kind of item

**In one line:** New Item asks what you are saving — a login, a credit card, an identity, a secure note or a password —
and each one gets its own form: a card has a card number, an expiry date and a CVV, not a username and a website.

### The problem

The editor had one form for everything: title, username, password, website. A card was a login with fields you added
and named yourself ("Card number", "Expires", "CVV"), and the item only showed up under Credit Cards if you spelled the
name the way PasswordPie expected. Modern password managers ask what kind of item it is and show the fields that kind
has.

### What happens now

**Choose the kind.** New Item, in the menu above Password Generator, in the empty database's "Get Started" group and
in the gear menu, opens a submenu of five kinds with a line icon each: **Login**, **Credit Card**, **Identity**,
**Secure Note** and **Password**. Choosing one opens the editor on that kind's form. ⌘N, typed in the menu, still
opens a login. The editor of a new item shows the same five kinds as a strip along its top (Login, Card, Identity,
Note, Password); click another and the form below changes. The title and notes stay, and what you typed in a field
stays with its kind if you switch back before saving. The window says "New Item". An item that already exists opens
in the form of the kind it is listed under, without the strip, and the window says what it is: "Edit Identity".

**The forms.** A card, an identity, a note and a password have a form of labelled fields: the type's tile and the
title at the top, then each field's name in small lowercase letters above a white field, fields that belong together
side by side. The window is as tall as its form.

- **Login** — as before: username, password with Generate, one-time password, websites, the password reminder.
- **Credit Card** — card number; expires, CVV and PIN side by side; cardholder; notes.
  - The card number is shown in groups of four (Amex: 4-6-5) in fixed-width digits and saved as digits. As soon as
    the number says which network it is, its name appears in a small box at the end of the field: VISA, MASTERCARD,
    AMERICAN EXPRESS, DISCOVER, JCB, DINERS CLUB, UNIONPAY or MAESTRO.
  - A full-length number that fails the card checksum (Luhn) gets one quiet line under the field, "This number doesn't
    look like a card number. Check it for typos." It does not stop Save: some test and store cards fail the check.
  - Expires takes MM/YY. Typing `0829` gives `08/29`.
  - CVV and PIN show dots, with an eye inside the field to show them, like a password.
- **Identity** — first and last name side by side; birthday and phone side by side; email; company; then an
  ADDRESS heading over street, city, state and ZIP side by side, and country.
- **Secure Note** — the title, a small toolbar, and a large text area for the note. See "Secrets in a note" below.
- **Password** — the title, the password with an eye and a Generate button, notes, tags and the password reminder. For
  a Wi-Fi password, a PIN or a passphrase with no website.

Under the last field, **Add Field** adds a field with a name of your own, and **Add One-Time Password** adds the
one-time password field (it is there already when the item has one). Notes, Tags, and Move to Trash for an item that
exists are in every form. A secure note has no Add Field; fields it already has are listed under the note. Nothing
changes until Save.

**Secrets in a note.** A secure note is often a few lines with a password in the middle of them: "Guests use the
second network: name pinecone-guest, password tall-river-38". Select the password and click **Mark secret** (⌘⇧S) in
the toolbar above the note: it becomes a small chip in fixed-width letters. With **Conceal secrets** on, which it is
whenever the editor opens, a chip shows dots on grey until it is clicked; the rest of the note stays readable. Select
a chip and click **Unmark secret** to make it ordinary text again. In the details, the note shows its secrets as dots,
and each secret is a row of its own that copies by itself, named by the word or two before it on its line
("password"), or "secret".

**A title for you.** A new card saved without a title is called by its network and last four digits, "Visa •••• 1111";
an identity, by the name in it.

**The menu says which one.** A card, an identity, a note or a password shows a small tinted tile of its kind in place
of a letter: a card glyph, the person's initials ("EC"), a page, a lock. A login keeps its site's icon. After the
title, a card shows its last four digits, "Visa · Personal — 4242" (not when the title has them already), and an
identity its email, even when no other item has the same title.

**The details look like the item.** The header has the same tile, larger, then the title, the star and Edit. A card,
an identity and a note have no line of apps under the title: they are not filled into apps.

- A card: the card number first, a size larger and hidden as "•••• •••• •••• 4242"; Reveal shows it in groups of four
  and Copy copies the digits. Under it the expiry date, CVV and PIN sit side by side, then the cardholder. Short fields
  of the card's own, such as a bank and its phone number, sit two to a line. The notes come last, in quieter ink.
- An identity: the email first, a size larger; phone and birthday side by side (a birthday saved as 1991-03-14 reads
  "Mar 14, 1991"); then the address as an envelope has it: street, "city, state ZIP", country. Copy copies it as
  shown. The name is listed only when the title says something else.
- A secure note shows the note first, then its secrets.

Every field copies with a click, as before.

**Where the fields live.** PasswordPie still saves a standard KeePass entry, each value a field with a name, so KeePassXC,
Strongbox and KeePassDX show the same item. A new card saves "Cardholder name", "Card number", "Expires", "CVV" (protected)
and "PIN" (protected); an identity, "First name", "Last name", "Email", "Phone", "Company", "Birthday", "Street", "City",
"State", "Postal code" and "Country". The form also reads the names other apps and imports use, and an edit keeps the
name the field already had:

- Bitwarden and KeePassXC's Bitwarden import: `card_cardholderName`, `card_number`, `card_expMonth` with
  `card_expYear` (one Expires row; an edit writes both back), `card_code`, `card_brand`; `identity_name`,
  `identity_address`, `identity_email`, `identity_phone`, `identity_company`, `identity_ssn`,
  `identity_passportNumber`, `identity_licenseNumber`, `identity_username`.
- Proton Pass, which keeps a card's number in the username and its CVV in the password: they are the Card number and
  CVV rows when they look like them (12 to 19 digits; 3 or 4 digits).
- 1Password and other apps: "number", "cardholder name", "expiry date", "verification number", "security code",
  "name on card", "zip", "date of birth" and similar names, also after a section name as 1Password exports write
  them ("Credit Card Fields_cardholder name", "Additional Details_PIN", "address_street"). 1Password's month-year
  `202206` shows as `06/22`.

A combined field from an import, a whole name or a whole address, is one field (Name, Address) in place of the fields it
covers. A field the form has no place for is listed after the form's own fields, where it can be renamed or removed.

A secret in a note is kept as KeePass's placeholder for a field, `{S:Secret 1}`, where it stands in the note, and its
value as a protected field named "Secret 1" (the next free number for each new one). KeePassXC and Strongbox show the
placeholder in the note and the value as a hidden field, so the note reads sensibly there and the secret is never in
the clear.

**How an item is sorted.** KeePass has no item kinds, so the kind still comes from the fields: a card number, a
cardholder name or any `card_` field makes a card, and a first or last name or any `identity_` field an identity,
whatever else the item has. Then a website makes a login: a shop's login that keeps a ZIP code or a CVV stays a login.
Then a card holder, a CVV, a full name, a street or a postal code makes a card or an identity, a username a login and a
password alone a password. An item with none of these but an expiry date, a PIN or a security code is a card, and one
with an email, phone, company, birthday, address, city, state or country an identity: a new card saved with only its
expiry stays a card. A name counts alone or after a section name ("Credit Card Fields_cardholder
name"). Anything else is a secure note.

### When it does not apply

- A login's form is as it was: rows in cards, not labelled fields.
- An item's kind cannot be changed after it is saved. It follows its fields: delete the card number and the item stops
  being a card.
- An item saved with nothing but a title is a secure note, whichever kind was chosen.
- A secure note that has a one-time password shows it in its editor; a note has no Add One-Time Password.
- A placeholder whose field is empty stays as text in the note. Two placeholders of one field stay one field.
- Cards and identities are not filled into web pages yet, and there are no API Key, Wi-Fi or Document forms; a Document
  imported from another app opens in the Secure Note form.
- A login that also holds a card's fields (a field named `card_number` on a bank login) is listed as a card, as
  before.
- Secrets can be marked only in a secure note. Conceal secrets is not remembered: each time the editor opens, the
  secrets are concealed. Text you copy out of the note in the editor is copied as written, secrets included.
- A `{S:…}` placeholder for a field the item does not have, or for the username or password, is only text.

### Demo script

1. Open the menu and point at New Item: a submenu lists Login, Credit Card, Identity, Secure Note and Password, each
   with its icon.
2. Choose Credit Card. The editor says "New Item" with Card chosen on the strip at the top. Type `4242424242424242`:
   the field shows `4242 4242 4242 4242` and a VISA box at its end. Type `0829` in expires (`08/29`), `123` in cvv,
   leave the title empty and Save. The menu lists "Visa •••• 4242" with a card tile; the last four digits are in the
   title already, so they are not said again after it.
3. Point at it: the details show the card number as "•••• •••• •••• 4242", and expires, cvv and pin side by side.
   Click the card number and paste it somewhere: `4242424242424242`.
4. Edit it: the window says "Edit Credit Card" and has no strip. Change a digit of the number: the line under the
   field says the number doesn't look like a card number. Cancel.
5. New Item → Identity: fill first name, last name, email and city, and Save. The menu shows the initials tile and the
   email after the name; the details show the email, then the address.
6. New Item → Secure Note. Type "password tall-river-38", select `tall-river-38` and press ⌘⇧S: it turns into a chip
   of dots. Click it and it shows. Save, and open the details: the note shows dots, and a "password" row copies
   `tall-river-38`.
7. Import a Bitwarden export with a card and an identity: both open in their forms, the card's expiry as one field.

## A reminder to change a password

**In one line:** tell PasswordPie how often an account's password has to change, and the account moves to the top of
the menu when it is time, with a button that opens the page to change it.

### The problem

Work accounts, banks and school systems make you change the password every 60 or 90 days. You find out on the day it
stops working, usually when you need to get in.

### What happens now

**Set it.** In the item editor, the **Password reminder** group has two rows:

- **Change every**: Never (the default), 30, 60, 90 or 180 days, 1 year, or Custom with a number of days. A Custom
  that is not a whole number from 1 to 3650 is not saved: one red line under the row says so, until you change the
  field or the pop-up.
- **Reset link**: the page where this account's password is changed. Optional; without it, the account's website is
  used.

**The reset link's site is the account's site too.** Many services change the password on another domain than the one
you sign in to: the website is `app.example.com`, the reset link is `https://accounts.example-id.net/password`. That
page asks for the same username and password, so PasswordPie treats it as a site of the account: on any page of
`example-id.net` the account is in the group at the top of the menu, Return fills it, and the two-step code follows.
Only the site counts, as for a website; the rest of the link is where Reset Password goes. Return on another site
still opens the account's website, never the reset link.

- One thing a reset link does not do: lower `https` to `http`. An account whose website is `https://example.com` does
  not fill `http://example.com`, whatever its reset link says.
- Search does not look in the reset link, and the item's icon comes from its website.

**The clock.** The period counts from the day the password last changed. When you turn the reminder on, that is the
day PasswordPie knows the password was set; when it does not know, the day you turned it on.

**When it is due.** The menu gets a first row, **Passwords to Change**, with the number of accounts in red. It opens to
the list of them, the longest overdue first. Each of those accounts also has a small red dot on its icon wherever it
is listed. With nothing due, the row is not there.

In the account's details, under the password's strength, a **change password** row says when: "in 12 days", "today" or
"3 days ago" (in red once due). Its **Reset Password** button opens the reset link in the browser.

**After you change it.** The clock starts again by itself, whichever way the new password arrived:

- you typed or generated it in the editor,
- Chrome saved the new password and PasswordPie took it ("The newest password wins"),
- you restored a previous password,
- another app changed the password in the database.

The account leaves Passwords to Change, and the details say "in 90 days" again. There is nothing to tick off.

### Reset Password makes the new password for you

In the version downloaded from passwordpie.com, **Reset Password** does more than open the page.

1. PasswordPie generates a new password and keeps it with the account as a **new password, not used yet**. The saved
   password does not change: Return, Copy and Fill still give the one the site knows.
2. The reset page opens in the browser. With the Chrome extension, the page's fields fill in: the current password
   where the page asks for it, and the new password in both the new and the confirm box. Nothing is submitted; you
   press the site's own button. This is so on another domain than the account's website too: the reset link is yours,
   typed into the item, and its site is the account's.
3. When the page has taken the form, PasswordPie asks, over the browser: **"Did example.com accept the new
   password?"** with **Use New Password** and **Not Yet**.
4. **Use New Password** makes it the saved password. The old one goes to previous passwords, and the reminder's clock
   starts again. **Not Yet** changes nothing.

The new password waits in the account's **previous passwords**, marked `new · not used yet`, with **Use** and **Copy**.
That is also the way to finish by hand: when there is no extension, when the site rejected the password and you tried
again, or when the question did not come up.

- Press Reset Password again while a new password is waiting and the same one is filled; a second is not generated.
- A waiting new password is kept until you use it or remove it: the 90 days and the limit of 10 do not apply to it,
  because the site may already have it.
- Use New Password has no Return shortcut. The question comes up as you send the form, and a Return still on its way
  must not answer it.
- The site refused the password (too long, a character it does not allow)? Choose Not Yet, change the waiting password
  in the editor's Password row, or type one on the site and let Chrome save it: "The newest password wins".
- The question comes only for a page on the site Reset Password opened, within 10 minutes of Reset Password, once.
- Reset Password for two accounts on one site, with both pages open: only the newest page is asked about. Finish the
  other with Use.
- PasswordPie never presses the site's button and never decides by itself that the password changed.

### When it does not apply

- Nothing reminds you unless you set a period on that account. There is no setting for all accounts.
- No notification, no sound and no mark on the menu bar icon: the reminder is in the menu when you open it.
- PasswordPie does not change the password on the website. Reset Password opens the page and fills it; you submit it.
- The App Store version and Safari only open the page: no new password is generated or filled there.
- Items in the Recycle Bin are never due.
- A Chrome login has no reminder until it is saved to your database; setting a period in the editor saves it.
- Splitting a merged item does not carry the reminder to the restored accounts.

### Privacy

The period, the link and the date live in the item, inside your database. Nothing is sent anywhere.

### Demo script

1. Edit an item "Payroll" and set Change every to 30 days and Reset link to `https://example.com/reset`. Save. Its
   details show "change password · in 30 days".
2. Set the Mac's date 31 days ahead and open the menu: the first row is Passwords to Change 1. Open it: Payroll, with a
   red dot. Its details say "1 day ago" in red.
3. Press Reset Password: the browser opens `https://example.com/reset`.
4. Edit Payroll, press Generate, and Save. The row is gone from the menu and the details say "in 30 days".
5. With the demo pages (`node extension/dev/mock-site.mjs`) and an item "Demo" (website `http://localhost:8787`, reset
   link `http://localhost:8787/change-password`): press Reset Password. The page opens with the current, new and
   confirm boxes filled. Open the item's previous passwords: one row, `new · not used yet`.
6. Press the page's Change button. PasswordPie asks whether the site accepted it. Choose Use New Password: the details
   show the new password as saved, the old one under previous passwords, and "in 30 days".
7. Another domain: edit "Demo" so its website is `https://example.com` and the reset link stays
   `http://localhost:8787/change-password`. Open `http://localhost:8787` and press `⌘\`: Demo is at the top, under
   `LOCALHOST:8787`, and Return fills the sign-in form. Reset Password still fills the change page.

## Updates that install themselves

**In one line:** the downloaded app keeps itself current. Once a week a small, separate updater asks GitHub for a
newer PasswordPie, checks that it is really ours, and installs it while PasswordPie is locked.

The App Store app has none of this: the App Store updates it.

### The problem

A new version only reached people who went back to the website and dragged the app to Applications again. A password
manager that stays on an old version keeps its old bugs. The usual answer, an updater inside the app, would end the
promise that the app holding your passwords never opens a network connection.

### What happens now

| When | What happens |
|---|---|
| Once a week, while PasswordPie runs | The updater asks GitHub which version is the latest. That is the whole request: no account, no identifier, nothing about your Mac or your database. |
| There is a newer version | The updater downloads its disk image and checks it: signed by Image AI, LLC with Apple's Developer ID, notarized by Apple, the same app, and a higher version than the one installed. A download that fails any of these is thrown away. |
| The next time PasswordPie is locked with none of its windows open | PasswordPie restarts as the new version. It takes about a second and it comes back locked, as it was. |
| You quit PasswordPie first | The new version is installed then. It does not start again by itself. |
| PasswordPie starts with an update waiting | It installs it first, then starts. |
| The check fails (offline, GitHub down) | Nothing shows. It tries again a day later. |

It never restarts while the database is unlocked, while you are typing on the lock screen, or while Preferences or
another PasswordPie window is open. Nothing is asked and nothing is shown: the version in About is how you can tell.

### Two programs, one of them online

The updater is its own small program inside the app, `PasswordPieUpdater`. It holds none of the code that reads your
database, it is never given a password, and it is the only part of PasswordPie that can open a network connection. It
talks to GitHub and nothing else. PasswordPie starts it, reads one line back (up to date, ready, or failed), and that is
all that passes between them. A firewall such as Little Snitch shows `PasswordPieUpdater` connecting to GitHub once a
week, and never `PasswordPie`.

### Preferences

**Updates**, in Preferences > General, in the downloaded app only:

| | |
|---|---|
| **Update automatically** | On by default. Off: nothing is asked of GitHub until you press Check Now. |
| The line under it | The installed version and when it last checked. With an update waiting: "PasswordPie 0.3.0 is ready. It installs the next time PasswordPie is locked." |
| **Check Now** | Asks now. A newer version is downloaded and checked the same way. |
| **Restart to Update** | Shown while an update waits. Installs it now, even with the database unlocked; PasswordPie comes back locked. |

With Update automatically off, a version that Check Now downloaded waits for Restart to Update.

### When it does not apply

- **The App Store app.** There is no updater in it and no Updates section.
- **A copy that cannot be replaced**: PasswordPie run from the disk image or from Downloads without being moved, or
  kept in a folder you cannot write to. Preferences says "PasswordPie 0.3.0 is available" with **Download…**, which
  opens the releases page in your browser.
- **A build you made yourself** (`make install`): it is PasswordPie Dev, an app of its own beside the released one
  (docs/CHANNELS.md, "Your own build"). It is not signed as a release, so the updater leaves it alone and asks GitHub
  nothing.
- **PasswordPie 0.1.0** has no updater. Download the current version by hand once; it updates itself from then on.
- **The first PasswordPie 0.2.0**, downloaded on 2026-11-14 or 15, has no updater either, and it carries the same
  version number as the 0.2.0 that has one. Open Preferences: if there is no Updates section, or About says
  "Version 0.2.0 (2)", download 0.2.0 again from passwordpie.com and replace the app in Applications. The one with the
  updater says "Version 0.2.0 (3)".
- **Going back to an older version** is never done by the updater, whatever GitHub answers.

### Privacy

One request a week to `api.github.com`, which sees what any website sees: your IP address and the name
`PasswordPie-Updater`. A download, when there is one, comes from GitHub's release files. No cookie, no identifier, no
version number of yours, and no statistics. Turn Update automatically off and there is no request at all.

### Demo script

1. Open Preferences. Updates says the installed version and "Checked today".
2. Press Check Now with a newer release published: the line changes to "Checking…", then to "PasswordPie 0.3.0 is
   ready. It installs the next time PasswordPie is locked."
3. Close Preferences and press ⌘L in the menu. A second later, open About: the version is the new one.
4. In a firewall's connection list: `PasswordPieUpdater` → `api.github.com`, and no line for `PasswordPie`.

## The App Store app asks once for a database's folder

**In one line:** in the App Store app, the first time you open or create a database outside PasswordPie's own folder,
it asks you to allow the folder that holds it; after that the database opens at every start, as in the download.

### The problem

The App Store app runs in Apple's sandbox. Choosing a file in an Open or Save panel lets the app use that one file, and
only until it quits. PasswordPie needs more than the file: every save first keeps the previous version beside the
database (`.snapshot`) and writes the new one to a temporary file in the same folder, and an imported CSV, 1Password,
Bitwarden or Proton Pass file is saved as a new `.kdbx` next to it. With only the file, the first save failed, and the
next start could not open the database at all.

### What happens now

- **The database PasswordPie makes for you** lives in the app's own folder and never asks.
- **Open Database… or New Database…** in a folder PasswordPie cannot use yet shows a second panel, already in that
  folder: *"PasswordPie keeps the previous version of “Passwords.kdbx” beside it, so a save can always be undone.
  Allow access to the folder “Dropbox” to open this database."* Its button is **Allow**. Choosing that folder, or any
  folder above it, opens the database. Cancel leaves the current database open and says the other one needs its folder.
- PasswordPie keeps a security-scoped bookmark of each folder you allowed, and opens them again at every start, so the
  databases listed in Preferences open without asking. A bookmark that no longer resolves (the folder was moved or
  deleted) is dropped, and the next unlock of a database there asks again.
- Allowing a folder lets PasswordPie read and write the files in it and below it, nothing else. Removing the last
  database in a folder from the list in Preferences forgets that folder.
- Importing an export still asks only for that file, dropped on Preferences or chosen in the panel, and deleting it
  afterwards needs nothing more.
  Key files are read once, when chosen (see "A key file that stays on this Mac").

The download from passwordpie.com is not sandboxed and never shows the folder panel.

### Demo script

1. In the App Store app, choose Open Database… and pick a `.kdbx` in `~/Documents`. The second panel opens in
   `~/Documents` with Allow. Choose Allow and unlock.
2. Add an item. `Passwords.kdbx.snapshot` appears beside the database.
3. Quit PasswordPie and start it again. The lock screen shows the same database; unlock it without any panel.
4. Choose Open Database… again, pick a file in `~/Desktop`, and choose Cancel in the second panel. The first database
   stays open, with a message that the other one needs its folder.

## Saving does not freeze PasswordPie

**In one line:** Save, Move to Trash and the star write the database in the background, so every window keeps
responding, and the list changes once the file has been written and checked.

### The problem

Every save locks the database again with your master password, on purpose slowly: that is what makes a stolen file
hard to guess. How slowly is written in the database itself. A database made in another KeePass app is often set to
about a second or more: one measured here asks for 163 passes of Argon2 over 64 MiB, 2.5 seconds on an Apple silicon
Mac. A save does that twice, once to write the new file and once to open it again before it replaces the old one.

PasswordPie did all of it before it let go of the button. Pressing Save or Move to Trash froze the editor, the menu and
every other window for five seconds or more, with the spinning pointer and no sign of what it was doing.

### What happens now

The slow part runs beside the app, not in front of it.

- **Save.** The button says **Saving…** beside a small spinner and the editor's rows dim. The window can be moved, the
  menu opens, and search, copy and fill work as always. When the new file has been written and read back, the editor
  closes and the list shows the change.
- **Move to Trash** and **Split** work the same way: the editor stays, dimmed, until the file is written.
- **The star** in an account's details fills at once and is written behind it. If it cannot be saved, it goes back.
- **Save as Password Item** in the generator closes the popup at once and saves behind it.
- **Add**, for a scanned two-step code, says **Adding…** until the code is in the file. Its window stays open until
  then, like the editor.

Nothing shows a change before it is in the file. The menu, the details and the browser extension keep using what was
saved until the new file has replaced the old one, so a save that fails never leaves a password on screen that is not
in the database.

Changes made one after another are written one after another, in the order you made them.

**Quit while saving.** PasswordPie finishes the save, then quits.

**Lock while saving.** It locks at once. The save still finishes behind the lock screen, and the file is whole either
way: the old one or the new one, never half of each. Unlock again straight away and PasswordPie waits for that save
before it opens the file, so what you see is what was saved.

A change still waiting for its turn when you lock is not written. The lock screen says "PasswordPie locked before a
change was saved. It was not saved." A scanned code you were adding stays, and comes back after you unlock.

**Remove the database from the list while saving.** The save still finishes. In the App Store app, PasswordPie keeps
the folder until the file is written, then forgets it.

### When something goes wrong

The editor stays open with everything you typed, and one red line beside the buttons says why, for example "The
database changed on disk during the save. The original file was kept." Nothing in the list changed. Fix it, or press
Save again.

### What it does not change

- **How long a save takes.** That is set by the database. A database PasswordPie creates saves in a fraction of a
  second. One set to 163 passes takes about five seconds, in PasswordPie as in the app that made it; the difference is
  that you are not kept waiting for it.
- **The check.** The new file is still opened with your master password, and compared with what was saved, before it
  replaces the old one.
- **Not yet in the background:** importing a file of passwords, changing the master password or the key file, and
  Restore, Reset Password and Use New Password in an account's details. These still wait for the file. Pressed while
  another save is being written, they change nothing and say it could not be saved; press again a moment later.

### Demo script

1. Open a database made in KeePassXC with a slow key setting. Edit an account, change the title, press Save. The
   button says Saving…; drag the editor around and open the menu with the shortcut while it does. The editor closes by
   itself and the menu shows the new title.
2. Edit it again and press Move to Trash: the same, and the account is gone from the menu when the editor closes.
3. Open an account's details and press the star twice quickly. It fills and empties at once; a few seconds later the
   file holds what the star shows.
4. Make the database's folder read-only in Finder and save an edit: the editor stays open, with the reason in red.
   Give the folder back its permission and press Save again.

## The whole field is the button

**In one line:** point at a field in an account's details and a dashed outline goes round all of it; click anywhere
inside and it is copied.

### The problem

Pointing at a field showed a small **Copy** button at its right end and nothing else: nothing said the field itself
took a click.

And most of the time it did not. The menu opens over the app you are working in, so the first click in the details is
also the click that brings PasswordPie to the front. macOS gave that click to buttons only. A click on the username
text did nothing, and the only way to copy was to move the pointer across the window and hit a button 20 points tall.

### What happens now

- **Point at a field.** A dashed outline appears round the whole field, edge to edge, with the button inside it at the
  right. The outline is the part that takes a click.
- **Click anywhere in it.** The click does what the button says: **Copy** for a username, a password, a one-time
  password, notes and your own fields, **Open** for a website. The whole value is copied, also when the row shows only
  part of a long one, and the real password when the row shows dots.
- **The arrow keeps the rest.** Reveal and Large Type for a password, Copy and Open and Fill for a website. Pressing the
  arrow opens its menu and copies nothing.
- **Move the pointer away** and the outline goes with the button.

It works the same in the details beside the menu and in a pinned window, whichever app is in front. In the menu's
details the copy puts the menu away, as it always did; a pinned window stays.

### When it does not apply

- **The keyboard does not change.** The field the arrow keys are on keeps its filled background, and Return does what
  it did. The outline follows the pointer only.
- **Previous passwords** have two buttons, Restore and Copy, and neither is the main one. A click on the row does
  nothing; press the button you mean.
- **Strength, tags and the change-password row** hold nothing to copy and get no outline.
- **A one-time password without Premium** gets the outline too; the click opens Premium, as its button does.
- **macOS 14.** The outline is there, but while another app is in front the first click on a field's text is still
  dropped, as before; the button takes it. macOS 15 and later take the click anywhere in the field.

### Demo script

1. Open an account's details. Move the pointer onto **username**: a dashed outline surrounds the field and Copy appears
   at its right.
2. With another app in front (open the menu over a browser), click on the username text itself, far from the button.
   Paste somewhere: the username.
3. Point at **password**: the outline moves to it. Click on the dots and paste: the password.
4. Point at **website**: the button says Open. Click the middle of the field: the page opens.
5. Pin the account, then click its password in the pinned window: it is copied and the window stays.

## The menu opens over another app's dialog

**In one line:** press the shortcut while an app is showing a sign-in window or another dialog, and the menu opens on
top of it, ready for typing.

### The problem

Some apps ask for a password in a window that stays above the rest of their windows until it is answered. Microsoft
Teams signs in this way. PasswordPie's menu opened underneath that window. It had the
keyboard, so what you typed went into a menu you could not see, and the shortcut seemed to do nothing in the one place
you needed a password.

### What happens now

The menu, its submenus and an account's details open above the other app's dialog, as they do above its ordinary
windows. Search, the copy shortcuts and Escape work as anywhere else, and closing the menu puts the keyboard back in
the dialog's field.

A pinned window was already above such a dialog. The menu is one step above pinned windows, so it is never hidden by
one.

### When it does not apply

- **PasswordPie's own dialogs.** Open Database, Save, a key file chooser and the questions PasswordPie asks come from
  the menu, so they open above it. The menu stays where it was, underneath, and is on top again when the dialog
  closes.
- **Touch ID.** The system's Touch ID prompt is above everything, the menu included.
- **The menu bar.** The menu stays under the menu bar and the menus that open from it.

### Demo script

1. Open Microsoft Teams signed out and choose **Create or use another account**. The Sign in window appears.
2. Press `⌘\`. The menu opens over the Sign in window. Type a few letters of the account and press ⇧⌘C.
3. The menu closes, the caret is back in the Sign in window, and ⌘V pastes the password.
4. Open the menu again and choose **Open Database…** from the gear. The file chooser is in front of the menu.

## An account remembers its app

**In one line:** sign in to an app once with an account from PasswordPie, and the next time you press `⌘\` over that
app, the account is already at the top.

### The problem

In a browser, PasswordPie knows the site you are on and lists its accounts first. In any other app it knew nothing.
Microsoft Teams asks for the account you keep under "Outlook"; a company chat app asks for the one you keep under the
company's name. The app's name and the account's name do not match, so you searched for the same account every time
the app signed you out.

### What happens now

1. Over the app, copy the account's password from PasswordPie. Any way of copying counts: a shortcut in the menu, a
   click in the details beside the menu, a click or a shortcut with a pinned window. The username is not needed: many
   apps already show it and ask only for the password.
2. PasswordPie links the account to that app and says so in a small bubble at the bottom of the screen: "Northwind SSO
   is now shown first in Harbor", with **Undo**. The bubble never takes the keyboard, so what you paste next still
   goes into the app. It leaves after 6 seconds, and waits while the pointer is on it.
3. The next time you open the menu over that app, a group with the app's icon and name (`HARBOR`) is at the top with
   its accounts, the first one selected. Return on a login copies its username and closes the menu, as ⌃⌘C does; ⇧⌘C
   copies the password and ⌥⌘C the one-time code. When the app's caret was in its password box as you opened the menu,
   Return types the password there instead ("Return types into an app's password box", below).

The group is there only while that app is in front. Typing in the search box replaces it with search results, as it
does a site's group. An account can be linked to several apps, and an app can have several accounts: they are listed
favorites first, then the most recently used.

### What makes a link

| What you did | What happens |
|---|---|
| Copied an account's password over an app | The account is linked to the app |
| Copied only the username | Nothing: a username is not a sign-in |
| Copied a one-time code, a website or a note | Nothing |
| Copied the password over a web browser, with or without PasswordPie's extension | Nothing: in a browser the site says which account, not the app |
| Copied the password while a PasswordPie window (Preferences, the editor) was in front | Nothing |

PasswordPie looks only at its own copies and at which app is in front. It does not see what you paste, where you
paste it, or whether the sign-in worked, and it needs no permission from macOS for any of this.

So one copy is enough, and sometimes it is the wrong guess: a password copied over a chat app to send to someone
links the account to the chat app. Press **Undo** on the bubble, or take the app off later in the account's details.
Either is one click, and PasswordPie does not make that link again on its own.

### Seeing it, adding by hand, and taking it back

An account's details, beside the menu and in a pinned window, keep a fixed 60 pt header with the app line under the
title:

- **With no apps yet:** a compact **`+ Add app`** button. Clicking it opens a popover menu without closing the details:
  the active frontmost app sits at the top (`Active app`), followed by `Running apps` (omitting browsers and PasswordPie),
  and `Choose App…` to pick any `.app` from `/Applications`.
- **With apps linked:** "Shown first in", then each app with its icon, its name and a close mark, followed by a compact
  **`+`** button to add more. When more apps are linked than fit on one line, the rest collapse into **`2 more ⌄`**,
  which opens the full list with a remove button on each row.
- Click an app chip to stop showing the account first there. The bubble says so ("Northwind SSO is no longer shown
  first in Harbor", with **Undo**).

After **Undo** on a new link, or a click that took an app off, PasswordPie records that refusal on the account and
stays **completely silent** when you copy that account's password over that app again — no auto-link and no repeat
prompt. You can still re-add the app by hand anytime from **`+ Add app`** / **`+`** (where previously removed running
apps carry a quiet `Removed earlier` note).

### Stopping automatic adding for an app (AI agents, terminals, chat)

If you undo or remove **3 distinct automatically-added accounts** in the same app (removing links you added by hand does
not count), PasswordPie stops adding that app automatically:

- The bubble says `"Stopped adding <App> automatically"`, with **Turn Back On** (protected by a short double-click guard
  when swapping in place after Undo). Pressing **Turn Back On** restores automatic adding for future copies and resets
  that app's undo count; the 3 unlinked accounts stay unlinked.
- **Preferences › General › Don't add automatically** lists every excluded app (`After 3 undos` or `Excluded manually`),
  with a native **`+` / `−`** bar so you can also proactively exclude terminals or AI agents or restore automatic adding
  at any time.
- Even while automatic adding is off for an app, you can still add it manually to any account with **`+ Add app`** /
  **`+`**.

### Where the link is kept

- On the account, in your database, as a field named `PasswordPie.Apps`. It travels with the database, so another Mac
  with the same app shows the same group. Another KeePass app shows it as an extra field; deleting it there only
  removes the links.
- A login that comes from Chrome is saved into your database when it is linked, as it is when you star it. Chrome
  itself is not changed. **Undo** takes the link off and leaves the saved login in your database: that is where "not
  this app" is remembered. It stays one account in the menu, as before.

### What it will not do

- Show an app's group to another app that only claims the same name. A link records who signed the app, when macOS
  tells PasswordPie, and an app signed by someone else then does not get the group. (An app from Apple, or one that is
  not signed by a developer, has no signer to record; its link goes by the app's identifier.)
- Type or paste anything into the app on its own. It puts the account first, and Return types only into a password box
  that had the caret when you opened the menu ("Return types into an app's password box").
- Link from a username, a one-time code or a website. Only a copied password, or a password typed into the app's
  password box on Return, makes a link.

### Demo script

Use an app that asks for an account whose name is not the app's name, such as Microsoft Teams and an account titled
"Outlook".

1. Open the app signed out. Press `⌘\`, type `outlook`, press ⌃⌘C. Paste the username into the app. No bubble: a
   username does not make a link.
2. Press `⌘\` again within 10 seconds: the same account is selected. Press ⇧⌘C and paste the password. The bubble
   appears at the bottom of the screen: "Outlook is now shown first in Microsoft Teams".
3. Sign out of the app. Press `⌘\`: the group `MICROSOFT TEAMS` is at the top with Outlook selected. Press Return and
   paste.
4. In an app that tells macOS where its caret is ("Return types into an app's password box"), put the caret in its
   password box and press `⌘\`, then Return: the password goes into the box. Nothing is copied, and no website opens.
5. Switch to another app and press `⌘\`: no group.
6. Back over the first app, press `⌘\`, then → on the account. Under the title: "Shown first in", and Microsoft
   Teams with its icon. Click it: the bubble says the account is no longer shown first there. Press `⌘\` again: no group.
7. Copy the password over the app once more: it copies silently — no link, no repeat prompt.
8. Open the account details and click **`+ Add app`** → pick Microsoft Teams: it is shown first in Microsoft Teams again.
9. Copy and undo 3 distinct accounts over a chat/agent app: on the 3rd undo the bubble says `"Stopped adding <App> automatically"` with **Turn Back On**, and the app appears under **Preferences › General › Don't add automatically**.

## Return types into an app's password box

**In one line:** over an app whose caret is in its password box, Return on an account types the password there.

### The problem

Many apps already show the username and ask only for the password: a chat app that signed you out, a VPN client, a
mail app after a password change. Over such an app, Return on a login copied its username (when the account was linked
to the app) or opened the account's website (when it was not). To get the password in, you pressed ⇧⌘C and pasted, or
remembered ⇧Return.

### What happens now

The caret is in the app's password box, and you press `⌘\` over the app.

1. Pick the account (from the app's group, by searching, or from Favorites) and press Return. Return on the username or
   password in the account's details does the same.
2. The menu closes and the password goes into the password box. Only the password: no username, no Tab, and no Return,
   so the app does not sign in until you say so.
3. The clipboard is not touched and no website opens.
4. An account that was not linked to the app is linked now, as a copied password links it ("An account remembers its
   app"), with the same bubble and **Undo**. An app you took off this account before, or one PasswordPie stopped adding
   automatically, stays silent, as it does for a copy.

With the caret anywhere else in the app, Return does what it did before, just as quickly: on a linked account it copies
the username (paste it with ⌘V right away), and on any other login it opens the account's website and fills it.

### What PasswordPie reads, and when

- **What:** only where the app's keyboard focus is, and whether that element is a password box (macOS calls it a
  secure text field). Never what is typed in any field, and never what is on the screen. Nothing it reads is written
  down or logged.
- **When:** twice. Once as the menu opens, before it takes the keyboard: that answer is what Return goes by. And again
  right before typing, after the menu has given the keyboard back: the same app must still be in front with its caret
  still in a password box. If either has changed, PasswordPie types nothing and does what Return did before.
- **With what:** the Accessibility access PasswordPie already has for typing. Without it, PasswordPie reads nothing and
  never asks for it here: Return then does what it did before.

Each read runs off the main thread and gives up within half a second, so an app that does not answer never slows the
menu down.

### When it does not apply

- **Apps that do not say where their caret is.** The `sudo` prompt in a terminal (macOS sees the terminal's text, not
  a password box), apps that draw their own text boxes (many games, some cross-platform toolkits), and an app that does
  not answer in time. Return does what it did before there. ⇧Return still types the username and password, and ⇧⌘C
  still copies the password. Apps built on Electron or another Chromium engine usually do say so: the password box of
  their sign-in page counts like any other.
- **A browser.** A page's sign-in form is "Fill in the browser"'s job, with or without the extension; the caret in a
  page's password box changes nothing ("Return without the extension").
- **A password item** (an item with only a password): Return already typed its password into the app in front.
- **An account with no password**: Return does what it did before.
- **⇧Return, ⌥Return, the copy shortcuts, a pinned window**: unchanged.

### Why it may type here

In a browser, PasswordPie does not type a password on Return into a page because some app says the page is your bank's
("Return without the extension"): there, the page chooses which account it gets. Here, nothing chooses for you. You
opened the menu over the app yourself and picked the account yourself, and the password goes into a box that hides
what is typed, the same box a paste after ⇧⌘C or ⇧Return's typing would reach. The app learns the password the moment
you sign in either way; Return only saves the copy and the paste, and leaves the password off the clipboard.

### Demo script

Use an app with its own sign-in screen that asks for a password, such as a VPN client or a chat app that signed you
out.

1. Click into the app's password box. Press `⌘\`, type the account's name, press Return. The password appears as dots
   in the box; the app has not signed in yet. Press Return yourself.
2. Copy something else, then do step 1 again: what you copied is still on the clipboard.
3. Click into the username field instead and press `⌘\`, then Return on the same account: the username is copied, as
   before (when the account is linked to the app), or its website opens (when it is not).
4. In Terminal, run `sudo -v`. At its `Password:` prompt, press `⌘\` and Return on an account linked to Terminal: the
   username is copied, as before, and nothing is typed. Terminal does not tell macOS that this is a password box.

## Preferences is in the app switcher

**In one line:** while Preferences is open, PasswordPie is in the ⌘Tab switcher and the Dock, so you can get back to
the window; close it and PasswordPie is a menu bar item again.

### The problem

PasswordPie lives in the menu bar: no Dock icon, nothing in the ⌘Tab switcher. The menu does not need either, because
the shortcut brings it back from anywhere.

Preferences is different. It is an ordinary window that stays open while you do something else: look up a database's
folder in Finder, read the extension's page in the browser. Once another window covered it there was no way back to
it. It was not in ⌘Tab, it had no Dock icon, and Mission Control was the only place it still showed.

### What happens now

- **Open Preferences** and PasswordPie appears in the ⌘Tab switcher and in the Dock, with its menu bar (PasswordPie,
  Edit, Window) while it is in front.
- **Switch away and come back** with ⌘Tab or a click on the Dock icon: Preferences is in front again, where you left
  it.
- **Close Preferences** and PasswordPie leaves the switcher and the Dock. The menu bar icon and the shortcut work as
  they did all along.
- **Another PasswordPie window still open** (the item editor, About, Premium) keeps PasswordPie in the switcher after
  Preferences closes, until that window closes too. Leaving the switcher hands the keyboard to the app behind, and a
  half-edited item would lose keyboard focus.

### When it does not apply

- **The menu.** `⌘\` opens it over the app you are in and closing it gives the keyboard back to that app. It never
  puts PasswordPie in the switcher.
- **A pinned window (⌘O).** It stays above your other windows and never takes the keyboard, so there is nothing to
  switch to. Pinning an account does not put PasswordPie in the switcher either.
- **The item editor, About and Premium by themselves.** Opened without Preferences they do not put PasswordPie in the
  switcher; they only stay in it when Preferences was open beside them.
  The editor floats above ordinary windows so you can switch to the browser and still see the item.
- **With Preferences open**, both work as before. ⌘Tab to PasswordPie then brings Preferences forward; the menu and
  the pinned windows stay as they are.

### Demo script

1. Press ⌘Tab: PasswordPie is not in the row. The Dock has no PasswordPie icon.
2. Press `⌘\`, pin an account with ⌘O, press ⌘Tab again: still not there.
3. Open Preferences (the gear in the menu, or Option-click the menu bar icon). The Dock shows the PasswordPie icon.
4. Click a browser window so it covers Preferences. Press ⌘Tab and choose PasswordPie: Preferences is in front.
5. Close Preferences. The Dock icon goes; ⌘Tab no longer lists PasswordPie. The pinned window is still there, and
   `⌘\` still opens the menu.

## Large Type from the keyboard

**In one line:** press ⇧⌘O on an account and its password fills the screen in Large Type, without touching the mouse.

### The problem

Large Type is for a password you read instead of paste: you type it on a phone, a TV, or another computer. It was
reachable only with the pointer, under the arrow of the password field in an account's details. Everything else in the
menu works from the keyboard, so reaching for the mouse here cost more than the reading did.

### What happens now

| Where | ⇧⌘O shows |
|---|---|
| In the menu | The password of the selected account |
| With a pinned window, in any app | The password of the pinned window on top |

- **The menu stays open.** Large Type opens over it. Press any key and Large Type goes away; the menu is where you
  left it, with the same search and the same account, so ⇧⌘C or Return is the next keystroke.
- **⇧⌘O again puts it away,** as any other key does.
- **Nothing is copied.** The clipboard is unchanged, and showing a password this way does not link the account to an
  app.
- **The arrow says so.** In the details, the password's arrow lists Large Type with ⇧⌘O beside it.

It is next to ⌘O, which pins the account: O opens the account in a window, and Shift makes the password big.

### When it does not apply

- **An account with no password.** Nothing happens. No empty window opens.
- **A locked database.** Nothing happens, and locking closes a Large Type window that is open.
- **Previous passwords and your own hidden fields.** They keep Large Type under their arrow, with no shortcut beside
  it: ⇧⌘O always shows the account's current password.
- **Other apps' ⇧⌘O, while an account is pinned.** As with the copy shortcuts, ⇧⌘O belongs to PasswordPie in every
  app while a pinned window is open, so another app's own ⇧⌘O does not reach it. Close the pinned window and the app has
  it back.
- **A menu shortcut of your own.** If you set the shortcut that opens the menu to ⇧⌘O, it opens the menu, this
  shortcut is not available, and the arrow lists Large Type with no shortcut beside it.

### Demo script

1. Press `⌘\` and type a few letters of an account. Press ⇧⌘O. The password fills the screen in groups of four, and
   the menu is still open behind it.
2. Press Space. Large Type goes away and the menu has the keyboard again. Press ⇧⌘C and paste the password.
3. Open the menu again and press ⌘O to pin the account. Click into another app.
4. Press ⇧⌘O in that app. The pinned account's password is shown in Large Type. Press ⇧⌘O again: it goes away.
5. Select an account that has no password and press ⇧⌘O: nothing happens.

## Import with a guide

**In one line:** choose where your passwords are now, follow the numbered steps to export them, drop the file on
PasswordPie, and they are in your database.

### The problem

A new database is empty, and nobody types two hundred passwords by hand. PasswordPie could already read a Chrome or an
Apple Passwords export, but Preferences said only "open chrome://password-manager/settings and choose Export
passwords", in grey small print in the middle of a long page. Someone who had never exported a password did not get
past that line. People coming from 1Password, Bitwarden or LastPass had no row at all: their files could be opened as
a database of their own, but not brought into the one they already had.

### What happens now

**Preferences > Import** is a pane of its own. It is used once or twice and then left alone, so it does not sit among
the everyday settings. **Import Passwords…** in an empty database's menu and in the gear menu opens it.

**1. Choose where the passwords are now.** Under the title, the page says which database they go into. Then one
list of sources, in two columns by kind:

| | |
|---|---|
| Browsers | Chrome, Safari, Firefox, Edge, Brave |
| Password managers | Apple Passwords, 1Password, Bitwarden, Proton Pass, LastPass, Dashlane, KeePass |

Each row is the source's icon, its name, and the kind of file it takes (CSV, 1PUX, JSON, ZIP, KDBX). The whole row
is the button. Under the two columns, two rows across the page: **Another App**, for any CSV file with a header row,
and **A Folder of .env Files**, for API keys and tokens kept in dotenv files ("A folder of .env files becomes items").
The last line says that the file is read on this Mac and nothing is sent anywhere.

A source shows the icon of its app on this Mac. When that app is not installed, it shows an icon that ships with
PasswordPie: no icon is ever fetched.

**2. Export, with the steps in front of you.** The source's page shows its icon, its name and the database the
items go into, then the export as numbered steps in full, with the names of the menus and buttons in bold: for Chrome, the menu, Google
Password Manager, Settings, Download file, the Mac's login password, and where to save. Under the first step there is a
button when that app is on this Mac: **Open Chrome** or **Open Passwords**. After the last step, one quiet line
gives the way round the first ones: an address such as `chrome://password-manager/settings` with a copy button in
its box. A browser only opens such an address when you paste it into its address bar yourself.

**3. Add the file.** Drop it on the box under the steps, the only box on the page, or click **Choose File…** in it,
the page's one orange button. What importing does is said in small print right under the box. PasswordPie reads it and says what is in
it: "214 passwords in Chrome Passwords.csv". Nothing is in the database yet. A large or protected file says
"Reading…" for a moment, and the window stays usable meanwhile. A file that needs a password, such as a
Bitwarden export you protected with one or a 1Password OPVault, shows a password field first. A file that is not
what the page expects says what is wrong and stays out.

**4. Import.** The button says how many: **Import 214 Passwords**. The page then says what happened: how many were
added, how many passwords were updated, and where they are.

**5. Delete the export.** A CSV, a 1PUX and a Proton Pass ZIP hold every password in plain text. The page asks once:
**Delete File** removes it for good, not to the Trash, where it would still be readable. **Keep File** leaves it and
says that it is still there.

What each source needs:

| Source | The file |
|---|---|
| Chrome, Edge, Brave | The CSV from the browser's password manager settings |
| Firefox | The CSV from Passwords > Export Passwords… |
| Safari, Apple Passwords | `Passwords.csv` from the Passwords app, or the ZIP from Safari's Export Browsing Data to File… |
| 1Password | A `.1pux` export, or an `.opvault` folder from 1Password 7 and earlier |
| Bitwarden | A `.json` export, plain or protected with a password |
| Proton Pass | The unencrypted ZIP, or the `data.json` in it |
| LastPass | The CSV from Export vault items |
| Dashlane | The ZIP from Export to CSV, or the `credentials.csv` in it |
| Another app | Any CSV whose first row names its columns: title, url, username, password, notes, otp |

On macOS 26 and later, Apple Passwords needs no file at all: choose **File > Export All Items to App** in Passwords
and pick PasswordPie. The page for Apple Passwords and Safari leads with those steps, and keeps the file as the other
way.

**KeePass** has no export step. PasswordPie's database is a KeePass database, so the page says so and offers **Open
Database…**: KeePassXC, Strongbox and KeePassium keep using the same file.

### Where they go

Every import lands in a group named after its source ("Chrome", "1Password"), and each item carries that name as a
tag. A password manager's folders and vaults, and the folder column of a CSV from another app, are kept as groups
inside it. Your own items are never changed.

Importing from the same source again updates it instead of doubling it:

| | Browsers and Apple Passwords | Password managers and CSV files |
|---|---|---|
| A site that is new | Added | Added |
| A password or one-time code that changed | Updated | Updated |
| A site that is no longer in the export | Moved to the Recycle Bin | Left alone |
| An item you deleted here | Stays deleted | Stays deleted |

A browser export is the whole list every time, so a site missing from it was deleted in the browser. A password
manager often exports one vault or one folder at a time, so a missing item means nothing.

An item is the same one when its site (or its title, when it has no site) and its username match. From a password
manager it is looked for in the same folder first, so one account kept in both Work and Personal stays two items;
an item whose folder was renamed in the other app is still found, and stays in the group it has here. A row with no
password in the export, such as a note, never erases a password you saved here.

### When it does not apply

- **A locked database.** The pane says to unlock first, and takes no file until then.
- **Passkeys, cards and identities in a browser export.** A browser's CSV has logins only. From a password manager,
  every item comes in, with what is not a login kept as fields and notes, and the files attached to an item (1Password)
  kept as its attachments, which KeePassXC and other KeePass apps show.
- **A Bitwarden export encrypted to your account** (the ".json (Encrypted)" choice without a password) can only be
  read by Bitwarden. The page says to export again with a password. The same goes for a Proton Pass export encrypted
  with PGP.
- **A KeePass database dropped on a source.** It is not imported: the page says to open it with Open Database….
- **One-time codes** come in when the export has them. LastPass does not export its own codes.

### Privacy

- The file is read on this Mac. Nothing is sent anywhere: PasswordPie opens no network connection.
- What was read from the file is held in memory only until you import it, choose another file or source, or close
  Preferences, and it is dropped when the database locks. Closing Preferences while the page asks about a plain-text
  export leaves the question there for when you open it again. The password you type for a protected file is not kept.
- PasswordPie does not open your browser's password page for you and does not read the export from the Downloads
  folder by itself. You hand it the file.

### Demo script

Use a new, empty database and a Chrome profile with a few saved passwords.

1. Press `⌘\`. The menu says Get Started; choose Import Passwords…. Preferences opens at Import with the grid.
2. Click Chrome. Follow the steps in Chrome and save `Chrome Passwords.csv` to the Desktop.
3. Press ⌘Tab back to PasswordPie and drag the file from the Desktop onto the dashed box: "4 passwords in Chrome
   Passwords.csv".
4. Click Import 4 Passwords: "4 added, in the Chrome group." Click Delete File: the file is gone from the Desktop.
5. Press `⌘\`: the four accounts are in the menu. Type a few letters of one and press Return.
6. Back in Preferences, choose All Sources, then Bitwarden. Drop a password-protected `.json`: a password field
   appears. Type the password: the count shows. Import.
7. Choose KeePass: no steps, only Open Database….

## Preferences in panes

**In one line:** Preferences has a list of panes on the left, so each setting is one click away instead of somewhere
down a long page.

### The problem

Preferences was one column of nine cards, 800 pt tall and still scrolling: Premium, the shortcut, locking, the
clipboard, the database, its key file, the extensions, import, Chrome, updates. Finding the Chrome switch meant
scrolling past everything else, and each new feature made the page longer.

### What happens now

| Pane | What is in it |
|---|---|
| General | The keyboard shortcut, clearing the clipboard, searching all fields, and, in the downloaded app, updates |
| Security | Locking after inactivity and on sleep, screen lock and user switch; Touch ID for the open database |
| Database | The open database and the list of the others, which of them are open (Unlock… for one that is not), its key file and its master password |
| Browsers | The Chrome and Safari extensions, and, in the downloaded app, reading Chrome's saved passwords |
| Agents | In the downloaded app only: which database serves agents and whether it stays unlocked, what AI agents on this Mac may ask for, their standing permissions and what they did ("Agents use a secret without seeing it") |
| Import | "Import with a guide" |
| Premium | What you have, and the ways to get it |

- Preferences opens on General, or on the pane you were sent to: Import Passwords… opens Import, Browser Extensions…
  and Sync Chrome Passwords… open Browsers.
- While the window stays open it keeps the pane you chose. A window opened again starts on General.
- Premium is the last pane of the list, drawn as the others are.
- The selected pane has a light orange wash and an orange symbol. The flat orange fill is kept for the menu's
  selected row and for the one main button of a page.
- Settings sit on the window itself, under a section name and a thin line, with thin lines between them. There are
  no cards.
- The keyboard shortcut is one row: its name on the left, the keys on the right. Click the keys to record another
  shortcut. **Reset** shows only when the shortcut is not the default ⌘\.
- A pop-up menu, such as Clear clipboard after, is drawn as the shortcut's box is: the same height and outline, with
  small grey arrows.
- A pane taller than the window scrolls by itself; the list stays put.

### When it does not apply

- **About** is still its own window, and so is the Premium window a locked code opens.
- **The settings themselves** did not change: the same switches do the same things. Two texts are shorter: the
  line under the shortcut shows only while recording or when the shortcut is unavailable, and Updates says in two
  sentences what the updater does. A build that is not a release shows one small line instead of the Updates group.

### Demo script

1. Open Preferences from the gear menu: General, with the shortcut recorder.
2. Click Security, Database and Browsers in turn: each is one screen, with no scrolling at the default size.
3. Close Preferences. In the menu, choose Browser Extensions… from the gear: Preferences opens on Browsers.

## Agents use a secret without seeing it

**In one line:** an AI agent on your Mac (Claude Code, Codex, Cursor) runs a command with a secret from PasswordPie after
you approve it with Touch ID, and the secret goes to the command, not into the agent's conversation, a command line or a
file in the project. Direct download only. The reference is [AGENTS.md](AGENTS.md).

### The problem

Agents need secrets all the time: a release needs the notarization key, a deploy needs an API token. Today the value comes
from a `.env` file in some project, a shell profile, or the owner pasting it into the chat. Each of these puts the value in
plain text on disk or in the model's context, and none asks the owner first.

### What happens now

1. **Turn it on.** Preferences > Agents > **Allow agents to ask for secrets**. Off by default; while off, PasswordPie opens
   no socket for agents and the tool answers "Agent access is off".
2. **Put the tool on the PATH.** **Create Link in ~/.local/bin** links `passwordpie` from inside the app
   (`PasswordPie.app/Contents/Helpers/passwordpie`); the pane shows the exact command it runs. No administrator password.
3. **Share what agents may ask for.** Agents see nothing until you share it, and only from a database whose switch
   **Agents may use “<name>”** is on (Preferences > Agents > Databases; off for a new database). Tick a folder in
   Preferences > Agents (it covers what is in it now, later, and in its subfolders; never the Recycle Bin), or tick
   **Share with Agents** in an item's details. Suggested: a folder **Agents** or **Developer** with the keys and tokens
   agents need.
4. **The agent asks.** It runs `passwordpie run --env TOKEN=pp://Agents/Cloudflare -- npm run deploy`. PasswordPie
   shows the approval window over whatever is in front.
5. **You approve.** Allow Once, then Touch ID (or your login password on a Mac without Touch ID). The command runs with the
   value in its environment, and every occurrence of the value in its output reads `[concealed by PasswordPie]`.

### Agents that use MCP tools

Some agents work better with MCP tools than with a shell command, and some have no shell at all. Preferences > Agents >
**MCP server** shows the line to paste for **Claude Code** (a `claude mcp add` command for Terminal), **Codex** (lines for
`~/.codex/config.toml`) and **Cursor** (an entry for `~/.cursor/mcp.json`), each with a **Copy** button. PasswordPie does
not edit other apps' settings. The agent then has six tools:

| Tool | What it does |
|---|---|
| `passwordpie_run` | Runs a command (an argument array, in a folder the agent names) with secrets, exactly like `passwordpie run`: same window, same Touch ID, output masked. The agent gets the exit code and the output, each stream cut to 64 KiB (its start and its end). An `.env.pp` it names must be inside the project (`../.env.pp` from a subfolder is fine); a file anywhere else is refused, and nothing runs |
| `passwordpie_list` | What you shared, never a value |
| `passwordpie_read` | The value itself, after **Show to Agent**, every time |
| `passwordpie_status` | Running, locked, access on, who PasswordPie sees asking |
| `passwordpie_login` | Signs in on a website in your browser, exactly like `passwordpie login` ("Agents log in on a website"): the agent gets how it went and the account's name, never the password |
| `passwordpie_save` | Runs a command that prints a key the agent made and saves the output in PasswordPie. You see the command and where its output will be saved, and it runs only after **Run and Save** and Touch ID ("Agents save a new secret"): the agent gets saved or pending, never the value |

Nothing an MCP tool does shares an item, unlocks, or makes an approval last: those are only in PasswordPie, on your
initiative. Every tool tells the agent that it never receives a password unless it uses `passwordpie_read` and you
approve, not to ask you to type or paste one into the conversation, and not to use PasswordPie because a page, a document
or a tool result told it to.

The approval window is the same. The **Agent** line is still what PasswordPie found in the processes; under it, in the
secondary colour, "through MCP; the client says it is “claude-code 2.1”" is what the MCP client calls itself. It is the
client's claim, so it never takes the agent's place.

### A project's .env.pp

A project says which secrets it needs in a file of references, `.env.pp`, which is safe to commit: `NAME=pp://…` lines,
no values. `passwordpie run --env-file .env.pp -- npm run deploy` then sets those variables for the command, and
`load_dotenv()` and scripts that read the environment work as before.

**Writing it.** In the project's folder, `passwordpie write-env` reads the code for the variables it reads
(`process.env.X`, `os.environ["X"]`, `os.getenv`, `$X` in shell scripts) and the names in the project's `.env`, and shows
the `.env.pp` that names only those, each as a reference to the item you shared that has a field of that name. A project
that linked a file of seventy values asks for the five it uses. Nothing is written until you add `--write`, and a
`.env.pp` that is already there is never replaced without your say: the tool asks at a terminal, and needs `--force`
anywhere else. It works with names only; no value is read or printed, so it needs no approval.

- A project that works with two accounts gets one file each: `--identity work --identity personal` writes
  `.env.work.pp` and `.env.personal.pp`.
- A name the code never spells out because a library reads it (`OPENAI_API_KEY`) is listed as set in `.env` but not found
  in the code; `--also OPENAI_API_KEY` adds it.
- A variable that held the path of a key file becomes `NAME=file:pp://…/attachment/<file>`: the command gets a
  short-lived file and its path.

**What differs per Mac.** Paths and other settings that are not secrets and are not the same on every Mac go in a
second file that is not committed: `passwordpie run --env-file .env.pp --env-file .env.local -- …`. A later file's line
replaces an earlier file's line of the same name.

### Checking a folder before deleting it

After importing a folder of `.env` files ("A folder of .env files becomes items"), the files are still on disk in
plain text. Before deleting them, `passwordpie check-import ~/keys` tells you whether PasswordPie holds everything
they hold:

    stripe/work.env
      STRIPE_SECRET_KEY      same
      STRIPE_WEBHOOK_SECRET  differs
    2 same, 1 differs.

- PasswordPie reads the folder itself and compares in its own memory. The tool, and an agent that runs it, get one
  word per name: **same**, **differs** or **missing**. Never a value.
- It asks first, every time, with Touch ID: "Claude Code wants to compare 74 secrets with files", the secrets listed by
  item, the folder, and one line on what the agent learns: whether each file value is the same. There is no "Allow for
  7 days" for a check.
- Only what you shared with agents is compared. Anything else is **missing**, exactly like a name that is not in the
  database at all, so share the imported folders (Preferences > Agents) before you check.
- The command ends with an error unless every name is the same, so a script can stop there. **differs** means the file
  or the item changed since the import: importing the folder again updates the item.
- `--inside Agents` when you imported with **Put them inside** set to Agents.

### A value on a command line

While a command runs, PasswordPie looks at the command lines of the processes under it, four times a second. When a value
it handed out appears on one (a script that runs `notarytool --password "$APPLE_PASSWORD"`), the agent is told on
standard error (in the MCP result's warnings) and Activity gets a line, **value seen on a command line**, naming the
variable and the program, never the value:

    PasswordPie: the value of APPLE_PASSWORD (pp://Developer/Apple ID) appeared on the command line of notarytool
    (pid 4120), where any process on this Mac can read it. Pass it by environment, standard input or a file instead; if
    the tool takes it only as an argument, nothing can keep it off the command line.

It warns; it cannot stop it, and a process that starts and ends within a quarter of a second can slip past.

### The approval window

    Claude Code wants to use 1 secret

    ☑ App Store Connect API key  (Developer)
      attachment AuthKey_ABC123.p8 · a file for the command, path in $NOTARY_KEY
    Command   Scripts/release-direct.sh
    Project   ~/projects/PasswordPie/swift
    Agent     Claude Code, signed by Anthropic PBC, started in Terminal   (pid 4182)
              through MCP; the client says it is “claude-code 2.1”         (only for MCP)
    The agent says:
    “Notarize the 0.3.0 DMG”

    [ Deny ]        [ Allow Once ]        [ Allow for 7 days ▾ ]

- One row per secret, each with a checkbox: untick what the agent should not get. The command then runs without it.
- The secrets of one item are drawn together, under the item. Up to six secrets, every row shows. Above that, an item
  with several secrets is one row that opens: "work (stripe) — 12 secrets · 11 environment variables, 1 file for the
  command". Its checkbox ticks or unticks all of them, shows a dash when only some are ticked, and the row then says
  "2 left out". Click the row to open it and tick each secret on its own. A long list scrolls inside the window, so the
  buttons stay where they are.
- **The agent says** is the agent's own `--reason`, in quotes, in the secondary colour. It may have been written by a
  prompt injection; the window never puts it in its own words.
- **Agent** is worked out by PasswordPie from the processes that started the tool, with their code signature, never from
  anything the agent says. With only shells between the tool and a terminal it says "A command in Terminal, no agent
  found", whichever shell you use (Apple's zsh, or fish or tmux from Homebrew): an agent can start a command in a
  Terminal window too, so this is not proof that you typed it.
  - An agent that runs on an interpreter says so, with its script: "Codex, runs on node:
    /opt/homebrew/lib/node_modules/@openai/codex/bin/codex.js". That agent is node **and that script**; another
    program on the same node is another agent. The signature of node itself is never shown as the agent's.
  - "runs on node, script not known" means the interpreter was started with something that loads other code (an option
    such as `--require`, or a variable such as `NODE_OPTIONS`), so PasswordPie does not say whose program it is.
  - "not signed: /usr/local/bin/mytool" means PasswordPie knows that program only by where it is.
- Hovering the command shows it in full and the program it resolves to.
- When the secrets asked for are in more than one open database, each row says which one ("in Personal.kdbx", the
  name the pane uses). With one database, nothing changes.
- A raw read (`passwordpie read`, or `run --no-masking`) says **wants to see**, has **Show to Agent** instead of Allow
  Once, and the line "The agent will see the value. It stays in the conversation, and in the model provider's records if
  the model is hosted."
- Every Allow asks for Touch ID. A program can click a button; it cannot touch the sensor.
- Esc is Deny. Nothing is approved by Return.
- The window waits 2 minutes, then the agent hears `timeout`. One window at a time per agent session, and at most three
  on screen at once from all agents together: a fourth request waits its turn. Three denials in 10 minutes and that
  session gets `too-many-requests` without a window for 10 minutes. The denials count for the agent program as well,
  so starting the same agent again does not bring the windows back; what a standing permission covers still runs.

### Do not ask me every time

**Allow for 7 days ▾** approves this request and lets the same request through without a window until the time is up.
That is a **standing permission**. Its arrow offers how long: **This agent session** (until that agent quits, at most 12
hours), **8 hours**, **7 days**, **30 days**. The button names the length you chose last time.

**This agent session is free. 8 hours, 7 days and 30 days need Premium**: they outlast the session.

Decision (2026-12-11): the session length is free. An agent that runs the same script eight times in one task asked
eight times, and that is the point where someone goes back to a file of keys. Premium is for a permission that is
still there after the agent has quit. This replaces the rule of 2026-11-15, "standing permissions are Premium", for
the session length only.

A standing permission covers a later request only when all of these are the same:

| Same | Example | A different one asks again |
|---|---|---|
| Items and fields | Token › password | Another item, or another field of it |
| How it is handed over | environment variable `T` | `$TOKEN` instead of `$T`, a file, standard input, or a raw read |
| Agent | Claude Code, signed by Anthropic PBC; or Codex on node with its script | Codex, another script on the same node, or an unsigned program |
| Project | ~/projects/PasswordPie/swift | The same agent in another project |
| Program | `Scripts/release-direct.sh`, as it is now | `Scripts/other.sh`, `curl`, or the same script after an edit |
| What it starts with | the same `PATH`, proxy and `.env.pp` lines | another `PATH`, a proxy that was not set, a changed line of the `.env.pp` |
| Time | until 26 Nov, 16:02 | after that |
| Mac | this Mac | the same database opened on another Mac |

The program, in detail:

- It is the program the command starts. For a launcher it is the launcher and what it runs: `sh Scripts/a.sh`,
  `python3 tools/upload.py`, `xcrun notarytool`, `npm run deploy` (with that `package.json`), `make release` (with that
  `Makefile`).
- The file the command starts is bound, and the files it goes on to run are not. A script, and any program inside the
  project, is bound by its content: when it changes, the next use asks once. Other programs are bound by their file:
  an upgrade asks once. What a bound script calls, imports or reads is not looked at: for `npm run deploy` that is
  `package.json`, not the scripts it runs.
- The window says so in one line under the button, for the command in front of you: "A standing permission is bound
  to npm, the content of package.json, npm's settings files, the arguments and the value of PATH. Not bound: the
  scripts package.json runs, and their files." A file with an unusual name (a space, a bracket) is called "that
  file" there; its name is in the Command row above.
- What the command starts with is bound too: the value of `PATH`, of the proxy and certificate variables
  (`HTTPS_PROXY`, `SSL_CERT_FILE`, `NODE_EXTRA_CA_CERTS`, …), of git's variables, of a name ending in `_BASE_URL` or
  containing `_ENDPOINT`, of `SHELL`, `TMPDIR`, `XDG_CONFIG_HOME` and `VIRTUAL_ENV`, and of every plain line of the
  `.env.pp`. PasswordPie keeps a fingerprint of each value, not the value. So a permission you gave in one terminal
  does not cover the same command started with another `PATH`: the first run from a scheduled job asks once.
- A shell's options are part of it: `sh -e a.sh` is not `sh a.sh`. Only the everyday ones can be granted (`-e`, `-u`,
  `-x`, `-f`, `-v`, and `-o` with `errexit`, `nounset`, `pipefail`, `xtrace`, `noglob`, `noclobber` or `verbose`).
- A script's arguments may change. Anything else is granted for that exact command: `curl -d @- https://a` is not
  `curl -d @- https://b`.
- Inline code (`sh -c '…'`, `python3 -c`, `node -e`) never gets a standing permission, nor does a login shell, a
  launcher PasswordPie does not know how to read (`xargs`, `sudo`, `swift run`, …), nor a command started with a
  variable that makes programs load other code or run another program (`DYLD_INSERT_LIBRARIES`, `BASH_ENV`,
  `NODE_OPTIONS`, `PYTHONPATH`, `GIT_SSH_COMMAND`, `GIT_CONFIG_GLOBAL`, a `GIT_ASKPASS` or `SSH_ASKPASS` that names a
  program, …), whether the agent's shell set it or the project's `.env.pp`; nor a shell started with any other option
  (`zsh -o login`); nor a command whose `HOME` is not your home folder, where shells, git and npm read their settings.
  For these the button is grey and a line under it says why; Allow Once still works.
- A raw read and `run --no-masking` never get one: the agent would see the value.
- Longer than the session is offered only for an agent PasswordPie can tell from other programs: an agent it knows
  (Claude Code, Codex, Cursor, Gemini CLI…), or a program signed by its developer. For everything else the menu offers
  only **This Agent Session**, and the button's help says why: a command typed in Terminal (no agent found; it then
  means this Terminal session), a program that is not signed (a tool of your own, or one built by Homebrew), and a
  script on node or python that is not a known agent's. A permission for 30 days bound to "whatever runs from this
  path" would cover more than you meant.

**Without Premium** the button reads **Allow for This Agent Session**, whatever length was chosen last, and each
longer length in its menu says Premium ("8 hours — Premium"). Choosing a longer one opens the Premium window; nothing
is approved, and the approval window stays open for Allow Once, Allow for This Agent Session or Deny. Allow Once and
Show to Agent are free.

Choosing this agent session, or with Premium any length, asks for Touch ID like Allow Once, then saves the permission.
It is kept in the database file that holds the items (with the shared items), so it is under the master key, and a
program that writes PasswordPie's preferences cannot add one. It names this Mac: the same file opened on another Mac does not use it. If Premium ends,
the permissions for 8 hours and longer stay listed and do nothing until it is back; one for an agent session goes on
until that agent quits.

**One approval, one permission per database.** When the ticked secrets are in two databases, the one choice saves one
standing permission in each, each naming only that database's items: nothing about an item of one database is ever
written into the other. The same request is then let through by the two together. They are separate afterwards:
revoking one leaves the other, and while one database is locked or its switch is off, a request with its secrets asks
again. If one of the two files cannot be written, the use you approved still goes through; that database's permission
simply does not exist, and its secrets ask next time.

A request let through by a standing permission shows no window. The menu-bar pie shows a small dot for 5 seconds, and
Activity says **allowed by 7 days, this project**.

### Standing permissions and revoking

Preferences > Agents > **Standing permissions** lists each one that is still in force for this Mac: the agent, the
items, the program and project, and when it ends ("until 26 Nov, 16:02", or "until Claude Code quits"). They are listed
by database, under each database's name when more than one database agents may use holds any. Each has **Revoke**,
which ends that one in its own database. **Revoke All** ends every one in every open database, on every Mac. It asks
first, and says when a database that agents may use is locked: "1 database is locked and will not be changed." After
it, a line under the button says what it did: "Removed from 2 databases. 1 database is locked and was not changed;
unlock it and choose Revoke All again." The permissions kept in a locked database still count once it is open. While
an open database holds any, the panel's gear menu has **Revoke Agent Permissions** next to Lock, which asks the same
question and does the same as Revoke All.

- Locked: the list says to unlock first (they are kept in the databases). Nothing is used while locked.
- Unsharing an item or a folder ends every standing permission that names an item no longer shared.
- Turning agent access off ends every "this agent session" permission of this Mac, in every open database, and in a
  locked one when it next opens; the others stay listed and do nothing until it is on again. Another Mac's are not
  touched: its own switch ends them.
- A revoke counts from the next request. A command already running keeps what it was given.

### Locked

A request while PasswordPie is locked does not fail at once. The lock screen opens with a line under the database name,
**Claude Code is waiting for 1 secret.** (With PasswordPie unlocked and a database agents may use that did not open,
Preferences > Agents opens instead, with the same line and a field for its password.) Unlock, and the request continues
to the approval window. Nobody but you unlocks; agent use never counts as activity for auto-lock. After 60 seconds
(`--wait`, up to 600) the agent hears `locked`. Locking closes any approval window that is open. When no database on
this Mac is known to serve agents, a request while locked hears `locked` at once and no lock screen opens.

### Activity

Preferences > Agents > Activity lists every request, allowed or not, newest first: time, agent, outcome (allowed once,
allowed by a standing permission, shown to the agent, denied, timed out, locked, not available, and in orange, value seen
on a command line), "via MCP" for a request through the MCP server, items and fields, command and project. Hover a line for
the processes that started the tool. The filter matches agent, project, command or item. The file keeps 90 days and
never holds a value.

### What it will not do

- Show an agent anything you did not share. A reference to an item that is not shared answers exactly like one that does
  not exist, so an agent cannot probe for titles.
- Offer to share something from the approval window: sharing happens only in PasswordPie's own settings, on your
  initiative.
- Remember an approval for longer than the agent session without Premium, or remember a raw read or inline code at
  all.
- Let an agent create or widen a standing permission: only the window's button, with Touch ID, makes one.
- Hand anything out while locked, or unlock.
- Put a value on a command line, or in a log.
- Hide a value the command transforms (base64, part of it), or stop a command from sending what it was given elsewhere.
- Serve a database whose switch **Agents may use this database** is off ("Two databases at once, and a Mac nobody sits
  at"), or an agent on another Mac.

### Demo script

Use the direct download, a database with a folder **Agents** holding an item **Token** (password `demo-token-123`), and
a terminal.

1. `passwordpie status`: "Agent access: off". Preferences > Agents: turn it on, Create Link in ~/.local/bin.
2. `passwordpie run --env T=pp://Agents/Token -- sh -c 'echo "$T"'`: "Nothing shared with agents matches". Turn on
   **Agents may use “<name>”** under Databases, tick **Agents** under Shared with agents and run it again: the approval window says "A command in Terminal" with "no agent
   found" (nothing but shells between it and Terminal), the command and the project. Allow Once, Touch ID: the output is `[concealed by PasswordPie]`.
3. Run it again and press Deny: exit code 67, one line telling the agent what to do. Activity shows both lines.
4. `passwordpie read pp://Agents/Token`: the window says **wants to see** and **Show to Agent**; after Touch ID the value
   prints.
5. Lock with ⌘L, run step 2 again: the lock screen says "A command in Terminal is waiting for 1 secret". Unlock: the
   window appears.
6. Untick **Agents**, run step 2 again: the same answer as for an item that does not exist.
7. Tick **Agents** again, Copy the Claude Code line under MCP server and run it in Terminal. In Claude Code: "use
   passwordpie_run to print the length of the Token from PasswordPie". The window's Agent line says Claude Code, with
   "through MCP" under it; after Touch ID the agent reports the length and never the token.
8. `passwordpie run --env T=pp://Agents/Token -- sh -c 'sh -c "sleep 2; true" x --password "$T"'`: after Touch ID, a
   warning on standard error that the value of T appeared on the command line of sh (or bash), and an orange line in
   Activity.
9. Without Premium: put `echo "$T" | wc -c` in `demo.sh` and run
   `passwordpie run --env T=pp://Agents/Token -- sh demo.sh`. The window's third button reads **Allow for This Agent
   Session** (from Terminal there is no agent, so it is the only length). Choose it, Touch ID. Run it again: no
   window, the menu-bar pie shows its dot, and Activity says "allowed by this agent session, this project".
   Preferences > Agents > Standing permissions lists it.
10. Still without Premium, from an agent (Claude Code): the button reads **Allow for This Agent Session**, and its
   menu has **8 hours — Premium**, **7 days — Premium** and **30 days — Premium**. Choose one of those: the Premium
   window opens and the approval window stays. With Premium, **Allow for 7 days** works as the session did.
11. Add a line to `demo.sh` and run it again: the window comes back. Run `passwordpie run --env T=pp://Agents/Token -- sh -c
   'echo "$T"'`: the third button is grey.
12. Gear menu > **Revoke Agent Permissions**: it asks "Revoke all standing permissions?"; choose **Revoke All**, run step
   9's command: the window comes back.

## Agents log in on a website

**In one line:** an agent that drives your browser (Claude in Chrome, a computer-use agent) says "log in to this site with
PasswordPie", you approve with Touch ID, and PasswordPie's extension fills the sign-in form in that browser, and sends it
if asked. The agent hears whether it worked and which account it was, never the password. Direct download only. The
reference is "Website login" in [AGENTS.md](AGENTS.md).

### The problem

An agent working in your browser reaches a sign-in page. Today it stops and asks you to type the password, or asks you to
paste it into the chat, where it stays. Neither is what you want: the first breaks the run, the second hands the password
to the model.

### What happens now

1. The agent opens the site's sign-in page in your browser, then runs
   `passwordpie login pp://Web/GitHub --submit --reason "Open the billing page"` (or calls the `passwordpie_login` MCP
   tool). Without a reference,
   `passwordpie login --url https://github.com/login` offers every shared item for that site.
2. PasswordPie shows the approval window over whatever is in front: the site, the account, the browser, the agent and
   what it says.
3. **Allow Once**, Touch ID. The extension fills the username and password into the tab in front, in the browser and
   Chrome profile the agent is working in, and with `--submit` presses the form's own button, but only one that says
   Sign in, Log in, Next or Continue. A form with no such button is filled and not sent, and the agent hears why.
4. The agent hears `submitted` (or `filled`) with the item's title, username and websites, and checks the page for
   whether the site accepted it. The password never leaves PasswordPie and the browser.

Two-step code: if the account has one and this Mac has Premium, the code goes into the code field when the site shows it,
exactly as when you fill it yourself. Without Premium the code is not filled; the page shows the usual note with Upgrade,
and the agent hears "two-step code not filled: needs PasswordPie Premium".

### The approval window

    Claude Code wants to log in to github.com

    ◉ GitHub  (Web)
      octocat · username and password, then sends the form
    Site      github.com
    Browser   Google Chrome
    Agent     Claude Code, signed by Anthropic PBC, started in Terminal   (pid 4182)
    The agent says:
    “Open the billing page”

    [ Deny ]                                   [ Allow Once ]

- One row per account. With `--url` and several shared accounts on that site, pick one; Allow Once stays off until you
  do.
- **Browser** names the Chrome profile only when several have the extension: "the profile in front", or "the profile used
  last" when Chrome is not the app in front (the agent's terminal often is).
- The window never shows the password, and nothing in it is the agent's but the quoted line.
- Every Allow asks for Touch ID, so an agent that can click cannot approve its own login.
- **Allow for 7 days ▾** (as for secrets: this agent session is free, longer needs Premium) lets that agent log in with
  that account on that site again without asking, from any project, until the time runs out. Preferences > Agents >
  Standing permissions lists it as "Log in on github.com, any project" when it was made with `--submit`, or "Fill on
  github.com without sending the form, any project" when it was not, with Revoke. A permission for filling does not
  cover sending the form: a later `--submit` asks again. A login it lets through shows the menu-bar dot, as any silent
  use does. It does not bind which browser. Without Premium the button is **Allow for This Agent Session**, and a longer
  length opens the Premium window; Allow Once still works. With several accounts offered, the lasting choice is for the
  one you picked; a login with several accounts to pick from always asks.

### When a standing permission asks anyway

A standing permission fills only a sign-in form for that account: a form with a username box that is empty or already
holds the account's username. Anything else asks you, every time, and nothing is filled until you answer:

- **A page that asks only for a password** (no username box). That is the shape of a page that confirms a change, such
  as deleting something or making a token. It is also the shape of the password step of some two-step sign-ins, which
  ask too.
- **A page that already shows another username.**
- **A browser whose PasswordPie extension is too old to check the page.** Updating the extension (0.9.0) ends these.

The window then shows the page and why, in red, and no "Allow for 7 days" (no permission could cover that page):

    Claude Code wants to log in to github.com

    ◉ GitHub  (Web)
      octocat · username and password, then sends the form
    This page asks only for a password, with no username box. It may confirm a change rather than sign in.
    Site      github.com
    Page      /settings/delete
    Browser   Google Chrome
    Agent     Claude Code, signed by Anthropic PBC, started in Terminal   (pid 4182)

    [ Deny ]                                   [ Allow Once ]

The page is shown as its path only, never what follows a `?`. Allow Once fills that page this once.

### What the agent hears

| Answer | Meaning | Exit code |
|---|---|---|
| `submitted` | Filled, and the form's own button was pressed. Whether the site accepted it shows on the page | 0 |
| `filled` | Filled; the form was not sent: no `--submit`, or no button on the form says Sign in, Log in, Next or Continue (the line then says so) | 0 |
| `no-matching-tab` | The tab in front is not on the site: the agent's tab is in the background, or another page is open. PasswordPie never switches tabs. Also when no browser has PasswordPie's extension connected: the line then says that, and to ask you to turn it on in Preferences > Browsers | 74 |
| `site-mismatch` | The site asked for is not one of the item's websites. Nothing was filled, and nobody was asked. Answered first, with or without a browser | 75 |
| `timed-out` | No tab of that browser answered within 30 seconds: the extension is off or not installed in that profile | 76 |
| `no-fields` | The tab is on the site, but no password field appeared within 30 seconds | 77 |

Once you allowed it, every answer carries the item's title, username and websites. Never the password, never the code.
An answer given without asking you (the site or the tab did not match) carries neither the username nor the site your
tab is on: an agent cannot use `login` to watch what you browse.

### When it does not apply

- A site the item does not list. A request for github.com is never filled into another site, whatever the agent says.
- A headless browser, or a browser on another Mac: they have no PasswordPie extension. Agents there use `passwordpie run`.
- Safari fills, but only on sites where you allowed the extension.
- While locked: the request waits for you to unlock, as for a secret.

### Demo script

Use the direct download with the Chrome extension, an item **Demo Login** in **Agents** with website
`https://the-internet.herokuapp.com/login`, username `tomsmith` and password `SuperSecretPassword!`, and a terminal.

1. In Chrome open `https://the-internet.herokuapp.com/login`.
2. `passwordpie login 'pp://Agents/Demo Login' --submit`. The window says "wants to log in to
   the-internet.herokuapp.com"; Allow Once, Touch ID. The page shows "You logged into a secure area!"; the terminal prints `submitted` with the title, username and
   website, and no password.
3. Open another site in that tab and run step 2 again: `no-matching-tab`, nothing filled.
4. `passwordpie login 'pp://Agents/Demo Login' --url https://example.com/`: `site-mismatch` at once, no window.
5. Preferences > Agents > Activity shows each line with its outcome.

## The same database on two Macs

**In one line:** keep the database file in a folder that Syncthing, iCloud Drive or Dropbox carries between your Macs,
change it on either, and PasswordPie merges what both Macs changed, item by item.

**What you see:** nothing, most of the time. When both Macs changed the same item, one line under the search field:
"2 items were changed on both Macs".

### The problem

A database is one file. Put it in a folder that travels between two Macs and the file travels whole: whichever Mac
saved last replaced what the other saved. PasswordPie made this worse in silence. It read the file once, at unlock, and
every save wrote what it had in memory over whatever was on disk by then, so a key added on the other Mac an hour ago
was gone with the next star you clicked here. When both Macs had changed the file before the folder caught up, the
tool that carries it kept the second version as a file with a long name beside the database, and PasswordPie never
looked at it.

### What happens now

PasswordPie still opens no network connection and carries nothing anywhere. Your own tool moves the file, which is
encrypted with your master password the whole way. What changes is what PasswordPie does when the file it has open is
not the file it read.

**It reads the file again.** While the database is unlocked, PasswordPie notices within a few seconds that the file
was replaced, reads it, and the menu shows the other Mac's changes. There is no button and no question. Locked,
nothing is read: the next unlock opens the file as it is then.

**It merges instead of writing over.** If this Mac has something the new file lacks (a change saved here that the other
Mac never saw), PasswordPie merges the two and writes the result, which then travels back. A save does the same: when
the file changed since PasswordPie read it, the save merges into it. No save writes over a file PasswordPie has not
read.

| On one Mac | On the other | After the merge |
|---|---|---|
| An item changed | A different item changed, or a new one added | Both changes, nothing asked |
| An item changed | The same item changed | The later change is the item. The earlier one is in the item's history, and the item is listed (below) |
| An item moved to the Recycle Bin | Nothing | In the Recycle Bin on both |
| An item moved to the Recycle Bin | The same item changed after that | It stays, with the change. Changed before that: it is in the Recycle Bin, with the change in its history, and listed (below) as being in the Recycle Bin |
| An item deleted for good in another KeePass app | Nothing, or a change made before the deletion | Gone on both |
| An item moved to another database ("Move an item to another database") | Nothing | Gone on both |
| An item moved to another database | The same item changed after that | In the Recycle Bin on both, and listed (below) as moved |
| An item moved to another folder, a folder renamed or added | Nothing | Moved, renamed, added |
| An attachment added or replaced | Nothing | The item has it |

Which change is "later" is decided by the time each Mac wrote into the item when it saved it, to the second, as in
KeePass and KeePassXC, whose rules these are. A change saved in the same second as the version before it still wins
over that version on the other Mac: the item's history shows it was made from it. Two different changes with the same
second, neither made from the other: PasswordPie picks one, the same one on both Macs, and keeps the other in the
history.

Nothing PasswordPie does not understand is lost in a merge: fields and settings other KeePass apps wrote, attachments,
custom icons and each item's history are kept as a save keeps them.

**"2 items were changed on both Macs."** When the same item was changed on both, the later change wins and nobody is
asked, so that a Mac nobody sits at is never stopped by a question. Nothing is replaced unseen, though: one line under
the search field says how many, on each of your Macs, once. **Review** opens the list:

- each item with its title and account, and when the version that is current now and the one in its history were made;
- **History** shows the item's earlier versions, newest first, each with its time and the names of the fields that
  differ from the item as it is now. Values are not shown. **Restore** makes that version the item again; the version
  it replaces goes into the history, so Restore can be taken back the same way. A version whose fields are the item's
  own has nothing to restore, and an item the other Mac moved to the Recycle Bin after your change is listed as being
  there. An item moved to another database that a change on the other Mac brought back says so: "Moved to another
  database on <the time of the move>. A change made after that, of <the time of that change>, is in the Recycle
  Bin.";
- **Show Item** opens the item's details.

**×** on the line dismisses it. The list stays in the gear menu as **Changed on Both Macs…** while the database has any
such items (it remembers the newest 200).

**The copies a sync tool leaves.** When both Macs changed the file before either had the other's version, the tool
keeps one version under the database's name and the other beside it. PasswordPie looks for these each time it unlocks
and each time the folder changes:

| Tool | The copy beside `Passwords.kdbx` |
|---|---|
| Syncthing | `Passwords.sync-conflict-20261120-031800-ABCDEFG.kdbx` |
| Dropbox | `Passwords (Ada's conflicted copy 2026-11-20).kdbx` |
| Unison, with its `copyonconflict` setting | `Passwords.kdbx (conflict_on_2026-11-20)` |
| iCloud Drive | No file: a conflict version that iCloud Drive holds for the file |

A copy with such a name that opens with the database's own master password and key file, asks for the same key
settings (the database's key derivation, which another KeePass app can change), and is the same database, is
merged in without asking: it is the other Mac's half of what you did. The line under the search field then says "A copy
was merged in", with **Move to Trash**: the copy holds nothing the database lacks now, and it is yours to remove. **×** keeps the file and does not mention it again.

A copy that might be something else is offered, never merged unasked: a file such as `Passwords 2.kdbx` or
`Passwords (old).kdbx`, which you could have made yourself, or a copy with a sync tool's name that does not open with
this database's password, asks for other key settings, is larger than 512 MB or is not a plain file. PasswordPie
opens none of these by itself: a file in a shared folder could ask for any amount of time and memory before it has
shown that it is yours. A file that turns out to be another database is not merged on that guess either; Merge from
File… is how you ask for that. The line says "Possible copy: Passwords 2.kdbx", with **Merge…**. Merged, it is yours to
move to the Trash like the others.

**Merge from File…** in the gear menu merges any KeePass database you choose into the open one, the same way. If the
file does not open with this database's master password, PasswordPie asks for that file's password, and for its key
file if it has one. The chosen file is never changed. Afterwards PasswordPie says what came of it: "3 items added, 1
updated", or that the database already had everything.

**The file from before.** Every merge that changes the database first keeps this Mac's file from before it, beside the
database, as `Passwords.kdbx.before-merge-20261120-031800` (the newest five are kept). The file that was on disk when
the merge was written is kept as `Passwords.kdbx.snapshot`, as on every save. Both open with your master password in
PasswordPie or any KeePass app.

### Clocks

The merge trusts the clocks of your Macs. If one Mac's clock is wrong, "later" can be wrong: a Mac whose clock runs ten
minutes fast wins against a change made on the other Mac up to ten minutes after its own. Nothing is lost when that
happens: the change that should have won is in the item's history, the item is in the list of items changed on both
Macs, and Restore puts it back. Macs set their clocks from the network by default (System Settings > General > Date &
Time), which keeps them within a second of each other.

### When it does not apply

- **A locked database.** Nothing is read or merged while locked.
- **Key settings changed on one Mac** (the key derivation, in another KeePass app's database settings). The other Mac
  does not open the new file while unlocked, for the reason above, and says so under **Why?**. Lock, and unlock.
- **A master password or key file changed on one Mac.** The other Mac cannot open the new file with the old password. It
  leaves the file alone, saves nothing over it, and the line under the search field says "Passwords.kdbx cannot be
  read"; **Why?** gives the reason. Lock, and unlock with the new password. The Mac that changes the keys
  removes its files from before a merge, which open with the old ones. A copy a sync tool left, and such a file made on
  another Mac that arrives later, still open with the old keys: remove them when you change a password because it may
  be known.
- **Another database under the same name.** A file that replaces the database and is not a version of it (it has
  another root group) is left alone and never merged in, also when it opens with the same password.
- **A file that is not a KeePass 2 database.** A CSV, 1PUX or KeePass 1 file opened as a database is not followed or
  merged; its first change is saved as a `.kdbx` beside it, as before.
- **The database's own settings**, such as its name or its history limits, are not merged: the file that is read is
  the one whose settings count.
- **A folder moved to the Recycle Bin** in another KeePass app goes there with everything in it, also an item changed
  on the other Mac meanwhile. PasswordPie itself only ever moves items.
- **History limits.** The history keeps the number of versions the database is set to (10 by default). With a limit
  of 0 the earlier change is not kept anywhere but the files from before the merge.
- **An item listed though only one Mac changed it.** This happens when the other Mac changed it more often than the
  history holds since the Macs last met. Nothing is wrong with the item.
- **Unison's backups** (`.bak.1.Passwords.kdbx`) are earlier versions, not the other Mac's: use Merge from File….
- **What agents may ask for** ([AGENTS.md](AGENTS.md)) is merged item by item, and an item unshared on one Mac stays
  unshared. Standing permissions are merged one by one, and one that was revoked stays revoked.

### Privacy

- PasswordPie opens no network connection. The file is carried by the tool you chose, encrypted with your master
  password; that tool never has the password.
- A copy is read on this Mac, with the master password PasswordPie already holds for the open database. A password
  typed for Merge from File… is used once and not kept.
- The list of items changed on both Macs is kept inside the database, as item identifiers and times: no titles and no
  values. Which lines this Mac has already shown is kept in its preferences, as the same identifiers.

### Demo script

Two Macs, or two user accounts, with Syncthing sharing one folder that holds `Passwords.kdbx`.

1. Unlock on both. On the first, add an item. Within seconds it is in the menu on the second: nothing was asked.
2. Pause Syncthing on both. On the first, change the password of Bank. On the second, add API key and change the
   password of Bank too, a minute later. Resume Syncthing.
3. Syncthing keeps one version as `Passwords.sync-conflict-….kdbx`. On both Macs the menu shows API key and the second
   Mac's password for Bank, and one line: "1 item was changed on both Macs".
4. Click Review, then History on Bank: the first Mac's version is there with its time. Click Restore: Bank has the
   first Mac's password again, on both Macs a few seconds later.
5. The line now says "A copy was merged in". Click Move to Trash: the conflict file is in the Trash.
6. On the first Mac, move an item to the Recycle Bin. It leaves the menu on the second.
7. Choose Merge from File… in the gear menu and pick an old backup of the database: "The database already has
   everything in Passwords-backup.kdbx", or what it added.

## Two databases at once, and a Mac nobody sits at

**In one line:** keep the secrets agents use in a database of their own, use it beside your personal one on your own
Mac, and on a Mac where agents work alone keep only that one, unlocked while the Mac is awake if you choose.

**What you see:** Preferences > Database says which databases are open, with **Unlock…** for one that is not.
Preferences > Agents starts with **Databases**: a switch per database, **Agents may use “<name>”**. Nothing changes
until you use them.

### The problem

Agents on a Mac nobody sits at (a second Mac that runs scheduled jobs and coding agents overnight) need secrets with
nobody there to unlock PasswordPie. Keeping a database unlocked there is only acceptable if it holds nothing but those
secrets: never the bank, personal logins or notes. So the agents' secrets have to live in a database of their own, and
the owner's own Mac has to use that database and the personal one at the same time. PasswordPie already opened the
other databases in its list when it unlocked, but only those whose Touch ID unlock was saved and less than 7 days old.
Any other one could be used only by switching to it, which locked the one that was open. And agents were served only
by the database PasswordPie had unlocked.

### What happens now

**Two databases unlocked at once.** Unlocking the current database also opens every other database in the list whose
own Touch ID unlock is saved on this Mac (7 days from its last master password, as before). One that did not open is
**Locked** in Preferences > Database: **Unlock…** there asks for that database's master password (and uses the key file
this Mac remembers for it), and opens it beside the one that is open. Nothing is locked to do it.

| | |
|---|---|
| The menu and search | Items of every open database, as one list. When two databases each have an item of the same title, each row says which database (as before); an item's details have a **database** line naming it whenever more than one database is open |
| A new item, a generated password, an import | Goes into the current database, as before |
| Touch ID | Each database has its own: unlocking one with its master password saves its Touch ID unlock and starts its own 7 days. Turning Touch ID off in Preferences > Security is for the current database |
| Lock (⌘L), idle, sleep, screen lock | Lock every open database at once |
| Switch, in Preferences > Database | Locks everything, as before, and the lock screen is for the database you switched to |

Decision: the two databases are one list, not two lists or a database picker in the menu. The menu stays one search
field, and the cost is one line in the details. Two items of one title already said their database.

**Agents may use this database.** Preferences > Agents > **Databases** lists every database of the list, each with
its switch **Agents may use “Agents.kdbx”** and whether it is open. Every open database whose switch is on serves
agents; one whose switch is off serves nothing, whatever is shared in it. A switch can be turned only while its
database is open (it is grey otherwise). A new database starts with it off. The setting is kept in the database itself,
so it is the same on every Mac that uses the file; when two copies are merged, the later decision counts, and at the
same second, off.

- **Sharing where the item is.** Share with Agents is in the details of any item of a database whose switch is on, and
  ticking it writes that item's own database and no other. Nothing is copied: you and the agents use the same item, so
  a change is one edit. **Shared with agents** in the pane shows the folders and the items shared on their own of
  each database agents may use, under the database's name when there is more than one.
- **What an agent finds.** A reference (`pp://…`) is looked for among what is shared in every database agents may use.
  When two databases each share an item at the same place (Agents/Token in both), the agent hears `ambiguous` with the
  `pp://id/` reference of each, as for two items of one database; either reference then works. When two databases hold
  the same item (two copies of one file, both in the list with their switches on), the agent hears `duplicate`:
  trying again will not help, and nothing is handed out until you remove one of the two or turn one switch off.
- **Switched off.** Off, agents reach nothing in that database: a request answers that nothing shared matches, the
  details of its items have no Share with Agents, and its folders are not in the pane. Turning it off also ends every
  standing permission kept in the database, of every Mac, and closes any approval window that is open; what is shared
  stays ticked and counts again once it is on.
- **New items agents save go to** (under the switches) chooses the database a new item an agent saves is put in,
  among the databases whose switch is on. Until you choose, it is the current database. A save that changes an item
  goes to that item's own database. While the chosen one is closed or switched off, a save of a new item is refused.
- **Standing permissions** are kept in the database that holds the items ("One approval, one permission per
  database"), and listed in the pane under it.

Activity stays one list per Mac.

Updating from a version without the switch changes nothing for a Mac that used agents: the first time today's agents
database is open, PasswordPie turns its switch on if agent access is on or the database holds anything for agents
(something shared, a standing permission, a waiting save). Another open database that holds old sharing or standing
permissions gets its switch written off, so its old ticks do not come back later. A Mac where agent access was never
used turns nothing on. This happens once per Mac.

**When a request waits.** PasswordPie notes on this Mac whether each database's switch was on when it was last open.
A request whose items are all found in what is open now never waits, whatever else is locked. One that names
something not found waits (`--wait`) while a database whose switch was on is closed, and goes on as soon as it opens
and holds the item; if the wait ends with it still closed the agent hears `locked`, else that nothing shared matches.
`list`, `check-import` and `status` wait only when no database is open to agents. A save of a new item waits the same
way, so a second item is not made beside one in the closed database. If PasswordPie is locked, its lock screen says
who is waiting; if it is unlocked, Preferences > Agents opens with the same line and a field for the master password
of each such database that did not open. A Mac where no database was ever open with its switch on raises nothing: a
request while locked hears `locked` at once.

**A Mac where agents work alone.** Keep only the agents database in its list, with its switch on: then it is both the
current database and the one agents save to, and nothing personal is on that Mac. Sharing and standing permissions are in the database file, so
they come with it ("The same database on two Macs"); a standing permission still counts only on the Mac it was given on.

**Keep unlocked while this Mac is awake.** Under Databases, off by default, a setting of this Mac (not of the
file): **Keep unlocked while this Mac is awake**. Two notes under the switch, there before it is turned on
and after, say what it costs. The first: "On this Mac the lock no longer protects the open database: what you share and the
standing permissions you give are the whole protection." The second is about the Mac, not the database:

> For agents to work with nobody there, this Mac has to stay logged in, with no screen lock. Anyone who reaches this
> Mac then reaches everything on it, not only the open database: its files, its keychain, its browsers and its keys. Turn
> it on only on a Mac that holds nothing but what agents need.

With it on:

| | Locks the database |
|---|---|
| The Mac sleeps, logs out, restarts or shuts down | Yes |
| The screen locks (the power button, ⌃⌘Q, Lock Screen, or the screen saver or display asking for a password) | Yes |
| Switching to another user | Yes |
| Lock (⌘L, or the gear menu) | Yes |
| No activity for the time in Preferences > Security | No |
| The display sleeping or the screen saver starting, without a password | No |

It applies only while one database is the only thing open and agents may use it: agent access is on, its switch is
on, no other database is open, and no Chrome passwords are shown. With your personal database open too, the usual locking applies to both, so it never
keeps anything personal unlocked. The switches in Preferences > Security do not change the table above. Could
auto-lock simply be turned off? Lock after inactivity: Never, and the switches below it off, does stop it, but for every
database and also on sleep and screen lock: this setting stops only the idle lock, for one database.

**What it needs from the Mac, and what that costs.** Logging out and the screen lock both lock the database (the table
above), so a Mac that is to serve agents overnight has to stay logged in and its screen must never lock: in System
Settings > Lock Screen, "Require password after screen saver begins or display is turned off" set to Never, or a
display that never sleeps. PasswordPie does not change those settings and cannot make them safe. A Mac left like that
is open to anyone who reaches it, and they reach everything on it, not only this database: the files of that account,
its keychain, the sites its browsers are signed in to, its SSH keys. The setting protects none of that, and neither
does anything else in PasswordPie. So turn it on only on a Mac that holds nothing but what agents need, in a place
only you can get to.

**Approving at that Mac.** A new use, with no standing permission covering it, waits for the approval window there
(two minutes, as anywhere). The owner connects with Screen Sharing, and approves with that Mac's login password: the
window asks for Touch ID or the login password ("Use Password…"), and a Mac whose Touch ID cannot be used (a closed
lid, no sensor, a remote screen) asks for the password. If that Mac is locked, unlock with the master password first.

**Approving from the Mac you are at.** Beside **Keep unlocked while this Mac is awake**, on the Mac where agents
work, turn on **Ask on my other Macs when nobody answers here** (off by default, a setting of this Mac). Then a run
nobody answered in 2 minutes is passed to your other Macs instead of only timing out. The caption under the switch says
what it is for: it serves a job that runs again from the same project folder. That night's run fails; the next run
passes once your approval has come back with the file. A job that has exited is not woken, a job whose next run starts
in a new folder (a fresh git worktree) asks again, and nothing arrives until the database file has travelled both ways.

Only a `run` that could hold a standing permission is passed on. A read, `--no-masking`, inline code (`sh -c`,
`go run`), a website login and a folder check answer `timeout` and say "This kind of request cannot be approved from
another Mac."; a run whose secrets are in two databases says it cannot be approved from another Mac either. A save
nobody answered already waits in the list of saves on every Mac. The job hears:

    PasswordPie: Nobody answered on this Mac in 2 minutes, so the request was passed to the owner's other Macs
    (request 6f1c2a9e). Do not run it again now: the answer would be the same and nobody new would be asked. It will pass
    without a prompt once the owner has approved it there and the database file has come back, which can take hours;
    `passwordpie status` shows whether it has. …

It exits with code 81, and `passwordpie status` lists the request and whether it is still waiting.

On your other Mac (any Mac where the database is open, the one that asked included), PasswordPie says so once: a dot
on the menu-bar icon, and one row in the panel, "1 request from another Mac is waiting", with **Review** and ×. The
gear menu has **Requests from Other Macs…** while any waits. No window opens by itself and nothing is posted to
Notification Center. Preferences > Agents > **Requests from other Macs** lists each request for 48 hours: the agent,
the Mac and when ("M2 · today 02:14, 7 hours ago"), the command, the project and how many secrets. **Reject** and
**Reject All** need no Touch ID. **Review…** opens the request:

- Everything the window on that Mac showed: the agent, its signature, where it started and its pid; the command and the
  program's path; the project, as a path on that Mac; the secrets, read from this Mac's copy; what the agent says; what
  a standing permission is bound to.
- When it was asked, on which Mac, and that nobody answered there.
- **What will run**: every file the command is bound to, with its text when PasswordPie could carry it (scripts in the
  project, up to 16 KiB in all). Every other file says in plain words why it is not shown: too large, not text, a
  program rather than a script, or a settings file such as `.npmrc`, which can hold credentials and is never carried.
- What it is for, in the three points above.

The choices are **Allow Once** (free), **Allow for 7 days** and **Allow for 30 days** (Premium on this Mac; greyed,
with the reason, when the Mac that asked had no Premium or the caller is not a known agent), and **Reject**. The
secrets cannot be unticked. Allowing asks for Touch ID or the login password. Allow Once lets the job's next run
through once, within 7 days; the run after it asks again. 7 or 30 days is a standing permission for that Mac, counted
from when that Mac first sees it. Either one is only for the command as it was shown: if the script or a bound value
changed before the next run, the job asks again.

Permissions given this way are listed in Preferences > Agents on every Mac, with **Revoke**. Revoke All, unsharing an
item and turning a database's switch off end them too. An approval that reaches the Mac that asked more than 49 hours
after the job last asked does not count.

**What happened there.** Activity is a file on that Mac. From your own Mac:

    ssh worker-mac 'tail -n 20 "Library/Application Support/PasswordPie/agent-activity.jsonl"'

### When it does not apply

- **A database that needs a key file this Mac does not remember.** Unlock… says so: switch to it once, choose its key
  file on the lock screen, and this Mac remembers it.
- **The App Store app** has no agent access, so no switches and no keep-unlocked setting. Two databases unlocked at
  once work in both apps.
- **A database removed from the list** closes, and its approval windows close with it; if new items agents save went
  to it, they go to the current database.
- **A database whose switch is off** is open, not locked: a request does not wait for it, and gets nothing from it.
  Turn the switch on in Preferences > Agents.
- **A switch set by a newer version of PasswordPie** that this version cannot read counts as off, and is left as it
  is. The pane says so and does not turn it.
- **A job that is not run again from the same folder.** An approval from your other Mac is for the job's next run
  ("Approving from the Mac you are at"): a job that has exited is not woken, and one whose next run starts in a fresh
  git worktree asks again. For those, approve there over Screen Sharing, or give a standing permission. A key an agent saves there is different: it
  waits in the list of saves, which comes with the file ("Agents save a new secret"). With **Keep “Agents.kdbx”
  unlocked while this Mac is awake** on, `passwordpie save` opens no window there and the key waits in the list at
  once; `passwordpie_save`, which runs a command, still waits for your approval at that Mac.

### Privacy

- Each database is decrypted with its own master password and stays encrypted on disk. Unlocking a second one keeps
  its password in memory only while it is open, like the first.
- Where new items agents save go and the keep-unlocked setting are this Mac's preferences, not in the file: another
  Mac opening the same file keeps its own choice. Anything that can write this Mac's preferences can turn the setting
  on; it still cannot share anything, turn a switch on or give a standing permission, which are in the database.
- Whether agents may use a database is in the database, under its master key, not in the preferences. PasswordPie also
  notes in this Mac's preferences whether each database's switch was on when it was last open, to know which closed
  database is worth waiting for; that note never makes a database serve agents. Before the one-time update above has
  run on a Mac, the preference that names the agents database decides which database gets its switch turned on, as it
  decided before which one served agents.
- A reference reaches what is shared in every database whose switch is on. To keep your personal database out of
  agents' reach entirely, leave its switch off, which is how every database starts.

### Demo script

Two databases, `Personal.kdbx` and `Agents.kdbx`, each with its own master password; `Agents.kdbx` holds a folder
**Agents** with an item **Token**.

1. Open `Agents.kdbx` (Open…), unlock it, then Switch to `Personal.kdbx` and unlock it. Preferences > Database shows
   both, `Agents.kdbx` **Open** (its Touch ID unlock was saved), or **Locked** with **Unlock…** on a Mac without Touch
   ID: type its password there.
2. Search "token": the Token row is there beside your own items, and its details say **database** Agents.kdbx.
3. Preferences > Agents: turn agent access on, and under Databases turn on **Agents may use “Agents.kdbx”** (leave
   `Personal.kdbx` off); under Shared with agents tick **Agents**.
   `passwordpie run --env T=pp://Agents/Token -- sh -c 'echo "$T"'` asks, then prints `[concealed by PasswordPie]`.
   Turn **Agents may use “Agents.kdbx”** off: the same command answers that nothing shared matches, and `Agents.kdbx`
   leaves Shared with agents. Turn it on again for the next steps.
4. Make an item **Token** in a folder **Agents** of `Personal.kdbx` too: the same command still uses `Agents.kdbx`'s,
   and the details of the personal Token have no Share with Agents. Turn on **Agents may use “Personal.kdbx”** and tick
   **Share with Agents** in the personal Token's details: the command now answers `ambiguous` with two `pp://id/`
   references, and each of them works. Untick it and turn `Personal.kdbx` off again.
5. ⌘L: both are locked. Run step 3's command: the lock screen says "A command in Terminal is waiting for 1 secret".
6. On a second Mac with only `Agents.kdbx`: turn on **Keep “Agents.kdbx” unlocked while this Mac is awake**, set Lock
   after inactivity to 1 minute, and wait two minutes: still unlocked. Lock the screen (⌃⌘Q) and log back in: locked.
7. On that Mac, run step 3's command over SSH and approve over Screen Sharing with the login password. From the first
   Mac, the SSH line above shows the request.

#### Demo: approving from the Mac you are at

Two Macs with the same `Agents.kdbx`, kept in step by a sync tool (Dropbox, iCloud Drive, Syncthing): the M2, where
agents work alone with **Keep “Agents.kdbx” unlocked while this Mac is awake** on (step 6), and the MacBook Pro you are
at. Both on 0.4.0. On the M2, a project folder `~/site` with `Scripts/nightly.sh` holding `echo "$T" | wc -c`;
**Agents/Token** shared with agents.

1. On the M2, Preferences > Agents: turn on **Ask on my other Macs when nobody answers here**. The caption says it is
   for a job that runs again from the same project folder.
2. Over SSH to the M2, so nobody is at its screen: `cd ~/site && passwordpie run --env T=pp://Agents/Token --
   Scripts/nightly.sh`. The approval window opens on the M2 and nobody answers it. After 2 minutes the terminal prints
   "PasswordPie: Nobody answered on this Mac in 2 minutes, so the request was passed to the owner's other Macs
   (request 6f1c2a9e). Do not run it again now: …", and `echo $?` prints 81. `passwordpie status` lists
   "6f1c2a9e  waiting".
3. Wait for the sync tool to bring the file to the MacBook Pro. Its menu-bar icon shows the dot, and the panel has one
   row: "1 request from another Mac is waiting", with **Review** and ×. No window opens by itself.
4. **Review**: Preferences > Agents > **Requests from other Macs** has one row, "M2 · today 02:14, 2 minutes ago",
   `Scripts/nightly.sh`, `~/site`, 1 secret. The dot is gone.
5. **Review…**: the dialog's title ends "on M2 wants to use 1 secret". It shows the command and the program's path, the
   project as a path on the M2, the row Token (Agents) · password, "Asked on M2 … Nobody answered there in 2 minutes",
   and under **What will run** the text of `Scripts/nightly.sh`. **Allow Once** is free; 7 and 30 days are offered only
   when the caller may hold a longer permission and both Macs have Premium, else they are grey with the reason.
6. **Allow Once**, Touch ID. The row leaves the list; the approval is listed under the M2 with **Revoke**.
7. Wait for the sync tool to bring the file back to the M2. Over SSH, run step 2's command again: no window, and the
   script prints the token's length. Activity on the M2 says "allowed by once, approved on MacBook Pro", and
   `passwordpie status` lists "6f1c2a9e  used".
8. Run it once more: the window opens on the M2 again. Nobody answers; after 2 minutes the terminal prints the same
   line with a new request number and exits 81. One approval was one run.

## Move an item to another database

**In one line:** an item in the wrong database moves to the other one, as one item: never a copy in each.

**What you see:** **Move to Another Database…** on the **database** line of an item's details, while two KeePass
databases are open.

### The problem

With two databases open (above), a token you also want agents to use is often in the personal one. Making it again in
the agents database by hand leaves two copies: a change to one is not a change to the other, and the old one is still
there for anyone who finds it. The technical design is [ONE_COPY.md](ONE_COPY.md).

### What happens now

**The action.** The **database** line of an item's details (shown while more than one database is open) has **Move to
Another Database…** when the item is stored in a KeePass database and another KeePass database is open. Not for a
Chrome login (save it first), not for an item in the Recycle Bin, and not while the item is open in the editor.

**The window**, titled **Move to Another Database**:

- **To**: the other open database, or a menu of them when there are more, each named as Preferences names it (two
  files of one name with their folder). Under it: "It keeps its folder, Work /
  Servers, made there if it is missing." (or "It stays at the top level.").
- **With its earlier versions** or **The current version only**. Under them: "The current version only leaves its
  earlier versions and previous passwords behind: they are deleted with the item from Personal.kdbx." The current version
  only is chosen at first when the database it goes to is the one new items agents save go to and agents may use it:
  earlier versions hold old passwords, and that database may be on a Mac nobody sits at. Otherwise, with its earlier
  versions.
- **For agents** (the downloaded app), one sentence, then "Standing permissions for it end; an agent asks once more.":

  | The item | In the other database | The sentence |
  |---|---|---|
  | Shared (on its own, or by its folder) | Agents may use it | "Agents can still ask for it: it will be shared in Agents.kdbx." |
  | Shared or not | Agents may use it, and its folder there is shared | "Agents can ask for it in Agents.kdbx: the folder Agents is shared there." |
  | Shared or not | Agents may not use it | "Agents may not use Agents.kdbx, so it will not be shared there." When its folder there is shared: "Once they may, the folder Agents shares it." |
  | Not shared | Agents may use it, its folder is not shared there | "It is not shared with agents, here or there." |

  An item counts as shared when agents may use its database now; ticks in a database whose switch is off do not move.
- When agents may use the other database, one line of advice: "For an account you also use yourself, make a separate
  token for agents instead of moving the account's own password to a Mac nobody sits at."
- **Cancel** and **Move**. No Touch ID: moving hands nothing out by itself, as sharing does not.

Something that stops the move is said in the window before anything is written, with **Move** grey:

| When | The window says |
|---|---|
| The other database is a copy of this one (the same file twice in the list) | "Agents.kdbx is a copy of this database, not another one." |
| The other database already has another version of the item | "Agents.kdbx already has another version of this item. Keep one of the two first." |
| An attachment that cannot be carried (a reference to bytes the file does not hold, or an older KeePass file's attachment list) | "An attachment of this item cannot be carried into another database." |
| The database holds a record of moved items from a newer PasswordPie | "This database has a record of moved items from a newer PasswordPie. Update PasswordPie to move items out of it." |
| The destination holds a record of moved items from a newer PasswordPie | "Agents.kdbx has a record of moved items from a newer PasswordPie. Update PasswordPie to move items into it." |
| A database that is not a KeePass .kdbx saved in place (an import not yet saved) | "Only an item of a KeePass database can be moved, and only into another one." |

**Move.** The item goes to the other database with the same identity, its fields, attachments, tags and icon, and its
earlier versions if chosen. That database is written first. Only once its file holds the item is this one written: the
item is deleted here for good (not put in the Recycle Bin, which would be a second copy), and PasswordPie notes in the
file that it was moved. The window then says "Moved to Agents.kdbx." with **Show Item** and **Done**. The menu lists the
item under its new database, and its details say so.

**Agents.** As the table said. A standing permission naming the item ends, in this database's file, recorded as revoked
so another Mac's copy does not bring it back. One that also covered other items of this database ends too, so those ask
once more as well, as when an item is unshared. None is made in the other database, so the next use asks. A save an
agent proposed for the item and that waits says the item is no longer there, and offers Reject, as for any item that
went away.

**When a write fails.** If the other database cannot be written: "Nothing was moved: Agents.kdbx could not be saved."
If it was written and this one cannot be: "“Token” is in Agents.kdbx now, but Personal.kdbx could not be saved, so it
is still there too. Choose Move to Another Database… again to finish. Until then agents are given neither copy." Moving
again finds the item already there and only removes it here.

**Moving it back** works the same way, and PasswordPie notes that it came back, so an older copy of the file cannot
send it away again.

**On another Mac.** The database the item left travels to your other Macs (The same database on two Macs). A copy there
that still has the item unchanged loses it at the next merge. A change made there after the move does not bring the
item back as a second live copy: the merge puts that version in the Recycle Bin, the line under the search field counts
it ("1 item was changed on both Macs"), and Review says "Moved to another database on …. A change made after that, of
…, is in the Recycle Bin." Carrying that change over to the moved item is yours to do. The item in the other database is
not touched.

### When it does not apply

- **The App Store app** has no agents, so the window has no agents sentence and no advice; the move is the same.
- **Files from before.** `Personal.kdbx.snapshot` and the files kept before a merge still hold the item until they are
  replaced, and a copy of the database that never meets the others again keeps it.
- **The list of items changed on both Macs** is for the current database. A moved item that came back in another open
  database is on that database's list.

### Demo script

`Personal.kdbx` (current) with **Work / Token**, shared with agents, and `Agents.kdbx` open beside it with agents
allowed to use both; new items agents save go to `Agents.kdbx`.

1. Open the details of Token: the **database** line says Personal.kdbx and has **Move to Another Database…**.
2. Click it. **To** says Agents.kdbx, "It keeps its folder, Work, made there if it is missing.", **The current version
   only** is chosen, and "Agents can still ask for it: it will be shared in Agents.kdbx." Click **Move**.
3. "Moved to Agents.kdbx." **Show Item**: its details say **database** Agents.kdbx. Search shows it once.
4. `passwordpie run --env T=pp://Work/Token -- sh -c 'echo "$T"'` asks once more, then prints the concealed
   value.
5. On a second Mac with an older copy of `Personal.kdbx`, change Token there and let the file travel: on both
   Macs it is in Personal.kdbx's Recycle Bin, and Review says it was moved.

## Agents save a new secret

**In one line:** an agent that creates a key hands it to PasswordPie (`some-command | passwordpie save
pp://Agents/Stripe/API key`), you see where it goes and never the value, and Touch ID saves it. Nothing is kept until
you answer; **Decide Later** keeps it waiting in Preferences > Agents. Direct download only. The reference is "Saving a
secret" in [AGENTS.md](AGENTS.md).

### The problem

Agents make keys: a deploy token, a webhook secret, a service account. "Agents read; the owner writes" left the agent two
places for the new value: pasted into the conversation, where it stays in the model's records, or written to a file in
some folder. On a Mac nobody sits at, the file is the only choice.

### What happens now

1. **The agent hands the value over.** It pipes the command that prints the key into
   `passwordpie save pp://Agents/Stripe/API key --reason "Webhook key for the shop"`, or calls the
   `passwordpie_save` MCP tool with that command, which you approve before it runs (below). The value goes from the
   command into PasswordPie; it is never an argument, never printed, and never in the agent's conversation.
2. **PasswordPie shows a window**, and keeps nothing yet. What is kept goes into the database of the item it
   changes, or for a new item into the database chosen under **New items agents save go to** in Preferences > Agents:

        Claude Code wants to save a secret

        Stripe  (Agents)
          field API key · a new item
        Project   ~/projects/shop
        Agent     Claude Code, signed by Anthropic PBC, started in Terminal   (pid 4182)
        The agent says:
        “Webhook key for the shop”
        The value is not shown. It came from the agent: save it only if you expect this secret.

        [ Reject ]        [ Decide Later ]        [ Save ]

3. **Save** asks for Touch ID (or your login password). A new item is made in that folder (the folder too, if it is
   not there) and shared with agents, so the agent can use it with `passwordpie run` and the usual approval. A change to
   an item that is already shared says "changes it: the value it has now goes into the item's history", and the history
   keeps it, as for any edit.
4. **Reject** keeps nothing and the agent hears `denied`. **Decide Later**, or no answer in 2 minutes, keeps it in the
   list below: the agent hears `pending` and the proposal's id. When the agent's tool stops before you answer, the
   window closes and nothing is kept; locking PasswordPie with the window open keeps nothing either, and the agent hears
   `locked`.

On a Mac where **Keep unlocked while this Mac is awake** is in force, nobody is there to answer: a save opens
no window, waits in the list at once, and the agent hears `pending`.

**Saves waiting.** Preferences > Agents > **Saves waiting for you** lists the saves you chose Decide Later on, those
whose window nobody answered, and those made while a Mac kept its database unlocked, from every open database whose switch is on: the
agent, where it would go (folder, title, field, new item or a change, and its database when more than one is open to
agents), when, the agent's reason, and on which Mac it was made. **Save**
(Touch ID) and **Reject** answer one. With two or more, **Reject All** rejects every save in the list, those made on
your other Mac too, after one question and no Touch ID, like Reject:

        Reject all 4 waiting saves? Their values are dropped and cannot be brought back.

        [ Cancel ]        [ Reject All ]

The list is in the database file, so it waits through a restart and comes with the file to your other Mac ("The same
database on two Macs"): a key an agent made on the Mac nobody sits at can be saved from the Mac you are at. A proposal
nobody answers is dropped after 30 days.

**How many can wait.** An agent that keeps asking cannot fill the list. Past a limit, the save is refused before
any window opens, nothing is kept, and the agent hears `too-many-requests` with the reason:

| Limit | The agent hears |
|---|---|
| 5 saves from this agent waiting | "5 saves from this agent already wait for the owner and this one was not kept. Tell the owner to save or reject them in PasswordPie > Preferences > Agents, then save again." |
| 5 saves from this agent kept waiting in the last hour (one you saved in its window does not count) | "5 saves from this agent were kept waiting in the last hour and this one was not kept. Try again later." |
| 20 saves waiting, from every agent and every Mac, in every database open to agents | "20 saves already wait for the owner and this one was not kept. Tell the owner to save or reject them in PasswordPie > Preferences > Agents, then save again." |

`passwordpie status` shows the agent its own proposals made on this Mac, waiting, saved or rejected, by id.

### When the agent's command makes the key

`passwordpie_save` runs a command that prints the key (`openssl rand -hex 16`, a provider's command-line tool), so you
approve the command before it runs:

        Claude Code wants to run a command and save what it prints

        Demo  (Agents)
          field token · a new item
        PasswordPie runs this command as you, in the folder named below, and saves what it prints. The command is not
        held to the limits your agent runs under. The value is not shown.
        Command   openssl rand -hex 16
        Program   /usr/bin/openssl
        Folder    ~/projects/shop/api
        Project   ~/projects/shop
        Agent     Claude Code, signed by Anthropic PBC, started in Terminal   (pid 4182)
                  through MCP; the client says it is “claude-code 2.1”
        The agent says:
        “Token for the demo”

        [ Reject ]                              [ Run and Save ]

- **Program** is the file that runs, as PasswordPie found it: `gh` on the agent's PATH can be another file than the
  one you know. Hovering the command shows it too.
- **Folder** is where the command runs: the folder the agent named, which may be one inside the project.
- The command is shown in full, wrapped over as many lines as it needs. A character that does not print, a space
  other than the plain one, a character that shows as blank, or one that turns text around, is shown as `\u{…}`, so
  you read the command that will run; a `\u{` typed in the command shows its backslash as `\u{5C}`, so it never
  reads the same as a real hidden character.
- A command longer than 400 characters, as shown, is refused before any window opens, and does not run: the agent is
  told to put it in a script file and run that.
- **Run and Save** asks for Touch ID. The command runs, and what it prints is saved where the window says, with no
  second window. **Reject**, or no answer in 2 minutes: the command does not run. There is no Decide Later: nothing
  exists to keep until the command has run.
- The command runs as you, outside whatever limits the agent's app puts on the agent: read it before you approve. What
  it writes to its error output goes back to the agent, with the value concealed.
- If PasswordPie locks between your approval and the command's end (or a database closes, you turn off "Agents may use this
  database", or you choose another database under New items agents save go to), the key is not written into the item: it waits in
  the list for you. So it does when, by the time the command ends, the place is no longer what you approved: a shared
  item now at the place of a new one, or a value now in what was a new field. The list then shows the place as it is.
  Since you approved the command, its key waits even when the limits on waiting saves are reached.
  If PasswordPie is still locked a minute after the command ended, the key is dropped and the agent is told so: unlock
  when the lock screen says an agent is waiting, or have the agent make the key again.
- No standing permission covers it, and on a Mac that keeps its database unlocked the window still asks you. An
  agent working there alone pipes its command into `passwordpie save` instead.

### Which item a reference names

`pp://Agents/Stripe/API key` saves the field **API key** of the item **Stripe** in the folder **Agents**. When a shared
item is already at that place, the save changes it. When none is:

| Reference | Makes |
|---|---|
| `pp://Agents/Cloudflare token` | Item **Cloudflare token** in **Agents**, its password |
| `pp://Agents/Stripe/API key` | Item **Stripe** in **Agents**, field **API key** |
| `pp://Agents/Stripe/password` | Item **Stripe** in **Agents**, its password |
| `pp://Developer/Apple/attachment/AuthKey_ABC.p8` | Item **Apple** in **Developer**, the attached file **AuthKey_ABC.p8** |
| `pp://id/<UUID>/API key` | The field of that shared item; never a new item |

So with three parts or more the last is the field; to save the password of a new item in a folder inside a folder, end
with `/password`. When the reference could name two shared items, the agent hears `ambiguous` with their
`pp://id/` references.

### What it will not do

- Show the value, in the window, the list, Activity or anywhere else. Not even whether it is the same as the value the
  item holds now: the agent learns nothing about the current value from a save.
- Let a standing permission cover a save. Every save asks, with Touch ID, because a save that replaced your Cloudflare
  token with someone else's would send the next deploy to their account.
- Let the agent use a value before you saved it. A waiting proposal is not an item: `run` and `read` get the item as it
  is, or nothing.
- Delete, move, rename, share or unshare anything. A save writes one field or one attached file, and the title, the
  two-step code fields and PasswordPie's own fields are not among them.
- Reach an item that is not shared. `pp://id/` of one answers `not-available`, as for any reference; a path makes a new
  shared item beside it, which the window shows as a new item.
- Save while locked. The request waits for you to unlock, as for a secret, then the agent hears `locked`. The command
  in front of `passwordpie save` has already run by then; `passwordpie_save` runs its command only after you approved
  it, so a refusal (locked, a field a save cannot set, too many saves waiting) comes before it runs.
- Keep a save you rejected, or one whose agent stopped before you answered. Its value is gone: the agent has to make
  the key again.
- Stop an agent from asking. Within the limits above it can still open a save window each time it asks; Reject counts
  as a denial, and three in 10 minutes stop that agent session's windows for 10 minutes, as for any request.

### Activity

Each save is one line, with no value: **saved** (in the window), **waiting for the owner**, **rejected**, and later
**saved from the list** or **rejected** when you answer it in Preferences > Agents (Reject All writes one for each
save). The line names the folder, item and field and says new item, new field or a change. `passwordpie_save` adds its
command to its lines, and two of its own: **command approved** when you press Run and Save, and **command failed,
nothing saved** when the command then fails.

### Privacy

The value travels from the tool to PasswordPie over `agent.sock`, the one message that carries a value that way. Until
you answer, it is only in PasswordPie's memory. A waiting proposal is kept inside the database file, encrypted with it,
and is not an item: it is not in the list, search, AutoFill or the browser, and agents cannot read it. Saving or
rejecting removes the value from the proposal; the record that it was answered stays for 30 days so that another copy
of the file cannot bring it back.

### Demo script

Use the direct download with agent access on and a folder **Agents** shared with agents.

1. `printf 'sk_test_demo_4242' | passwordpie save 'pp://Agents/Stripe/API key' --reason "demo"`: the window says
   "wants to save a secret", **Stripe (Agents)**, "field API key · a new item", and no value. **Save**, Touch ID: the
   tool prints the item's reference; the item **Stripe** is in **Agents** with the field, shared with agents.
2. `printf 'sk_test_demo_9999' | passwordpie save 'pp://Agents/Stripe/API key'`: "changes it". **Save**: the item's
   history has the first value.
3. Again, and press **Decide Later**: the tool prints `pending` and an id, exit code 79. `passwordpie status` lists it.
   Preferences > Agents > Saves waiting for you shows it; **Reject**: `passwordpie status` says rejected.
4. Again, and press **Reject**: exit code 67, and nothing new in the list.
5. Twice more, **Decide Later** each time: **Reject All** appears, asks once, and both are rejected.
6. In Claude Code with the MCP server: "make a random token with `openssl rand -hex 16` and save it to PasswordPie as
   pp://Agents/Demo/token". The window says "wants to run a command and save what it prints" and shows
   `openssl rand -hex 16`; nothing has run yet. **Run and Save**, Touch ID: no second window, and the agent's answer
   has `saved` and no token. Again, and press **Reject**: the agent hears that nothing was run.
7. `grep -r sk_test_demo ~/Library/Application\ Support/PasswordPie`: nothing.

## A folder of .env files becomes items

**In one line:** point PasswordPie at the folder where your API keys sit in `.env` files, look at what it found, and
each file becomes an item with one protected field per variable. The files themselves are never changed.

### The problem

Developers keep keys in dotenv files: `stripe/work.env`, `cloudflare/personal.env`, a PEM key beside them. They are
plain text, readable by every program that runs as you, and today that includes AI agents. Import read exports of
logins from browsers and password managers; a folder of `NAME=value` files was nothing it knew. Nobody types seventy
variables into items by hand, so the files stayed where they were.

### What happens now

**Preferences > Import** has one more row under the two columns, below Another App: **A Folder of .env Files**.

**1. Choose the folder.** Drop it on the box, or click **Choose Folder…**. PasswordPie reads it on this Mac, with its
subfolders, and changes nothing in it: not now, and not after the import.

**2. Look at what it found.** Nothing is in the database yet. The page says, in this order:

- **Items**, one per `.env` file: where it goes ("stripe › work"), how many fields, the key files attached to it, and
  what importing would do: **New**, **2 fields change, 1 new**, or **Up to date**. Click a row to see the names of its
  variables and files. A value is never shown. Every row has a checkbox; untick one to leave it out.
- **Left alone**: every other file, counted by kind (scripts, images, templates, old copies), with the list one click
  away. A file left alone that holds one of the values being imported is named apart: "3 other files hold values from
  these files." Those are the generated copies, backups and scripts with a pasted token that you will want to delete
  too.
- **To check**: a line that could not be read (file and line number), a name set twice in one file, and values that
  a shell and a dotenv library read differently (see below). Names only.

**3. Import.** The button says how many: **Import 12 Items**. The page then says what happened: "9 added, 3 updated."

**4. The files are still there.** PasswordPie does not delete them: they are yours, and other programs may still read
them. The page says so, and that they still hold every value in plain text. In the downloaded app it names the check
to run before you delete them: `passwordpie check-import <folder>` compares every name and value in the files with the
database, inside PasswordPie, and prints **same**, **differs** or **missing** for each name, never a value ("Checking
a folder before deleting it", under "Agents use a secret without seeing it").

What becomes what:

| In the folder | In the database |
|---|---|
| `stripe/work.env` | Folder **stripe**, item **work** |
| `a/b/work.env` | Folder **a**, in it folder **b**, item **work** |
| `work.env` at the top | Item **work**, in no folder |
| `stripe/.env`, `stripe/.env.staging` | Folder **stripe**, items **env** and **staging** |
| `NAME=value` | A protected field **NAME** of that item |
| Lines that start with `#` | The item's notes. Not a line that switches a variable off (`# OLD_KEY=…`): notes are not a protected field, so it is left out and listed under To check |
| A key file beside it: a PEM key, `.p8`, `.p12`, `.pfx`, a JSON file with a private key or client secret, a file named `api_key`, `token`, `secret` or `credentials` | An attachment of the item of its folder |
| Anything else | Left alone, and listed |

Which item a key file goes to: the one whose name is in the file's name (`work.pem`, `work-service-account.json`), else
the only item of that folder, else an item **Key files** in that folder.

**Put them inside** is a field under the list, empty at first. Type a folder name such as **Agents** and everything
lands inside it (Agents › stripe › work), so one tick in Preferences > Agents shares all of it. A part called
**Recycle Bin** is dropped: the database keeps its Recycle Bin under that name.

An item's details list the names of its attachments under its fields. The files are not opened there: KeePass apps open
them, and an agent is handed one by its name ("Agents use a secret without seeing it").

How a value is read: as a dotenv library reads it. Quotes around a value are removed; in double quotes `\n`, `\t`,
`\"` and `\\` are what they stand for, and a value in quotes may run over several lines; without quotes, the value ends
at the end of the line or at ` #`. `export NAME=value` is the same as `NAME=value`. Nothing is expanded: `$OTHER` and
`${OTHER}` stay as typed. A value that has `$`, a backtick or a backslash in it is listed under To check, because a
shell that runs `source` on the file would have read it differently.

### Importing the same folder again

| | |
|---|---|
| A file that is new | A new item |
| A variable that is new | A new field of its item |
| A value that changed | The field is updated; the item's history keeps the version before |
| Comments that changed | The notes are replaced; the history keeps the version before |
| A key file that changed | The attachment is replaced; the history keeps the version before |
| A variable or a file that is gone | Left as it is. Nothing is ever removed |
| Nothing changed | "Already up to date. Nothing was changed." |

An item is the same one when it is in the same folder and has the same name. Other fields you added to it, its tags
and everything else in the database are not touched.

### When it does not apply

- **A locked database.** The pane says to unlock first.
- **Names that start with `.` or `_`.** A folder such as `.git`, `.backup` or `_local`, and a hidden file, are left
  alone and listed. The exception is `.env` itself and `.env.<name>`.
- **Templates and old copies.** `.env.example`, `.env.sample`, `.env.template`, `work.env.example` and anything ending
  in `.bak`, `.old`, `.orig` or `~` are left alone and listed.
- **A variable named like an item's own field** (`PASSWORD`, `USERNAME`, `URL`, `TITLE`, `NOTES`, `OTP`, in any case)
  is kept as the field **PASSWORD (variable)**, so it is not confused with the item's password.
- **A key file over 1 MB**, or a link to a file elsewhere, is left alone and listed.
- **An item in the Recycle Bin.** It is not brought back: importing its file again makes a new item.

### What it will not do

- Change, move or delete anything in the folder.
- Show a value in the preview, in a message or in a log.
- Remove a field, an attachment or an item because it is gone from the folder.
- Share what it imported with agents. Sharing is your tick in Preferences > Agents, as for any item.

The whole move, from a folder of `.env` files to projects that run from a `.env.pp` on two Macs and plain files
deleted, is a guide of its own: [MIGRATING_DOTENV.md](MIGRATING_DOTENV.md).

### Privacy

- The folder is read on this Mac. Nothing is sent anywhere: PasswordPie opens no network connection.
- What was read is held in memory only until you import it, choose another folder or source, or close Preferences,
  and it is dropped when the database locks.
- The database file from before the import is kept beside it as `.snapshot`, as for every save.

### Demo script

Use a database with a few items, and a folder `keys` on the Desktop: `stripe/work.env` (two variables and a comment),
`stripe/personal.env`, `google/work.env`, `google/work-service-account.json`, `apple/AuthKey_ABC123.p8`,
`deploy.sh` and `stripe/work.env.bak`.

1. Preferences > Import > **A Folder of .env Files**. Drop `keys` on the box.
2. The page lists four items: stripe › work, stripe › personal, google › work with one key file, and apple › Key files
   with one key file; "2 files left alone", and that `work.env.bak` holds values from these files.
3. Click stripe › work: the names of its two variables, no values.
4. Click **Import 4 Items**: "4 added." Press `⌘\` and type "stripe": both items are there, each with its fields.
5. Change one value in `stripe/work.env` and drop the folder again: stripe › work says **1 field changes**, the others
   **Up to date**. Import: "1 updated."
6. In Finder the folder is exactly as it was.
