# Approving a request from another Mac: technical design

Status: design, 2026-12-11. Nothing in this file is built yet. It is built in four stages, each a pull request of its
own ("Stages"). [AGENTS.md](AGENTS.md) and [UX.md](UX.md) stay the as-built references and change with each stage; when
the last stage has merged, this file is kept as the record of why the pieces are the way they are.

Direct download only, like the rest of agent access, except the merge rule ("In the core library"), which every build
carries.

It builds on three things that are not on `main` yet: the program rule that binds a command's environment values, the
rule for which callers may hold a standing permission longer than their session, and standing permissions kept per
database ([ONE_COPY.md](ONE_COPY.md), stage 3). Code for this design starts when they are.

## What it is for

A job that runs again from the same project folder on a Mac nobody sits at: a scheduled job, a nightly script. Today a
request no standing permission covers shows its window on the Mac it came from, waits 2 minutes and answers `timeout`.
On a Mac nobody sits at, that is always a failure.

With this design the job still fails that night. Its request is recorded in the database, the owner approves it on the
Mac they are at, and the job's next run passes. Nobody touches the other Mac.

What it does not do, said in the setting, the dialog, AGENTS.md and UX.md:

- It does not keep a job waiting, and it does not wake a worker that has exited.
- A job whose next run starts in a new folder (a fresh git worktree) asks again: a permission is bound to the project
  folder.
- The approval arrives only when the database file has travelled to the owner's Mac and back. PasswordPie moves no
  file; the owner's sync tool does.

## What happens

1. **On the worker.** A request no standing permission covers shows the approval window, as today. Nobody answers for
   2 minutes. When the Mac's setting is on and the request is of a kind that can be recorded ("Recording"), PasswordPie
   writes a **waiting request** into the database that holds the items, and the caller hears `asked-owner` instead of
   `timeout`.
2. **The file travels.** On every Mac that opens the database, Preferences > Agents lists **Requests from other Macs**,
   and PasswordPie says so once, in a row of its panel.
3. **The owner answers** in a dialog that shows what the window on the worker showed, the Mac, the time and the
   script's text. **Allow Once**, **Allow for 7 days** or **30 days** (Touch ID), or **Reject**. Allowing writes a
   standing permission for the worker, bound to that agent, project, program and exactly those secrets.
4. **The file travels back.** The worker reads the changed file by itself and merges it. The job's next run is covered.
   A one-use permission is used up by that run; the run after it asks again.

## 1. The record

**Where.** Custom data key `PasswordPie.AgentRequests`, in the database that holds the items the request names. JSON:

    {"version":1,"requests":[{
      "id":"6F1C2A9E0B7D4C53A1E08F2B9D3C7A10",
      "ask":{"mac":"<this Mac's identifier>","macName":"M2","agent":"<identity>","agentName":"Claude Code",
             "signature":"signed by …","pid":4120,"startedIn":"Terminal","via":"through MCP; …",
             "longGrants":true,"premium":true,"project":"/Users/…/site","command":"Scripts/deploy.sh --prod",
             "program":{ … the program binding … },"reason":"…",
             "secrets":[{"item":"<UUID>","field":["password"],"delivery":"env","name":"CF_TOKEN"}],
             "subject":"<SHA-256>"},
      "first":1765400000,"asked":1765400000,"state":"waiting",
      "texts":{"/Users/…/site/Scripts/deploy.sh":"#!/bin/sh\n…"}
    }]}

| Field | What it is |
|---|---|
| `id` | 16 random bytes in hex, made by the Mac that records. The caller and the owner see its first 8 digits |
| `ask` | What was asked. Written once and never changed |
| `ask.mac`, `ask.macName` | The recording Mac: its identifier as a grant keeps it (`AgentMacIdentity`), and its computer name as System Settings shows it, cut to 64 characters with control and direction-changing characters removed. The name is for the owner's eyes; the identifier is what a permission is bound to |
| `ask.agent`, `agentName`, `signature`, `pid`, `startedIn`, `via` | The agent as the worker worked it out from its processes, in the same words its window shows |
| `ask.longGrants` | Whether that caller may hold a permission longer than its session (a known agent host, or a valid signature of its own) |
| `ask.premium` | Whether PasswordPie on the worker had Premium when it recorded |
| `ask.project`, `ask.command` | The project folder, and the command as its window shows it |
| `ask.program` | The program binding, whole, as a grant keeps it: the program, what it runs, the SHA-256 or disk identity of each bound file, the SHA-256 of each bound environment value, and the words for what is bound and what is not. Its `key` is what a grant must equal |
| `ask.secrets` | Item UUID, field, delivery and variable name of each secret, as a grant keeps them |
| `ask.reason` | The agent's own words, shown as its claim |
| `ask.subject` | SHA-256 over the Mac, the agent, the project, the program key and the sorted secrets, each written with its length. Two requests with the same subject are the same request |
| `first`, `asked` | When it was first recorded and when it was last asked, in seconds since 1970, by the recording Mac's clock |
| `state` | `waiting`, `approved`, `expired`, `rejected` or `used` |
| `texts` | While waiting only: the text of each file the binding binds by content, by path ("Script text") |
| `withoutText` | While waiting only: the bound files whose text is not carried, each with why (`too large`, `not text`, `unreadable`) |
| `answer` | Once answered: `at`, the answering Mac's identifier and name, and for an approval `length` (`once`, `7d`, `30d`), the grant's `id` and its `ends` |
| `used` | For a one-use approval: when the worker used it |

**What it never holds.** A secret's value. The value of any environment variable or of any line of an `.env.pp`: only
their SHA-256, inside the binding, as a grant holds them. An item's title, folder or user name: the Mac that shows the
record reads those from its own copy of the item.

**Script text.** For each file the binding binds by content (a project script, the script a shell or interpreter runs,
a `package.json`, a makefile), the worker reads the file once more when it records, checks that its SHA-256 is the one
in the binding, and carries its text. The files of one request together may be at most 16 KiB (16,384 bytes) of UTF-8
text. A file that would pass that, is not UTF-8 text, or cannot be read is listed in `withoutText` instead. A file
whose SHA-256 no longer matches means the command changed while the window was up: nothing is recorded.

Script text is dropped from the record when it is answered or expires. It is never written to Activity.

**Compared with waiting saves.**

| | A waiting save (`PasswordPie.AgentProposals`) | A waiting request (`PasswordPie.AgentRequests`) |
|---|---|---|
| Kept in | The database's custom data, under the master key | The same |
| Why in the database | It must outlive a restart, and the owner may answer on another Mac | The same |
| Holds a value | Yes, while pending | Never |
| Identifier | 8 hex digits | 16 bytes: an approval of one record must never be read as an approval of another |
| Answered by | Save or Reject | Allow (with a length) or Reject |
| Ends by itself | After 30 days | After 48 hours |
| Two Macs answer differently | Saved counts (the item holds it by then) | Rejected counts |
| What an approval makes | An item, or a changed field | A standing permission for the recording Mac |
| Limits | 20 waiting (and, on its branch today, 5 per agent and 5 an hour per agent) | 5 waiting per Mac, 10 new a day per Mac |

**Size.**

| What | At most | Over it |
|---|---|---|
| Script text of one request | 16 KiB | Recorded without the text; the dialog says the owner cannot see what will run |
| One record without its texts, as JSON | 16 KiB | Not recorded |
| Records in one database | 100 | The oldest answered one that may be dropped (below) is dropped early; when none may be, not recorded |

An answered record is kept for 30 days after its last change. It is never dropped while the permission it made is in
force (the permission counts only while its record is there, "What counts") or while its rejection still keeps the same
request from being recorded. After that the next write of the record drops it.

## 2. Merging

In the core library, in every build (`AgentRequestsRecord` beside the other records in `KDBXCustomDataMerge.swift`,
read as plain JSON as they are). Two copies of the database are merged record by record, by `id`:

- A record only one copy has is kept.
- A record both have: the state further along counts, in this order:

      waiting  <  approved  <  expired  <  rejected  <  used

  So a record never goes back: a copy that still holds it waiting cannot make an answered one wait again, and a copy
  that holds it approved cannot bring back one that was used.
- **Approved on one Mac and rejected on another is rejected.** An approval that meets an expiry is expired: it came too
  late.
- **Two approvals that differ** (two Macs both allowed it): the one whose permission ends sooner counts; with the same
  end, the one whose `answer` sorts first as text. The other Mac's permission stops counting ("What counts"). Two
  rejections that differ: the `answer` that sorts first as text.
- `first` is the earlier of the two and `asked` the later; `used` the earlier. `texts` and `withoutText` are kept only
  while the merged state is waiting.
- **Two copies of one record that differ in what was asked** (`ask`, or the texts while it waits) are not the same
  request. The merged record keeps the `ask` that sorts first as text, and its state is rejected, or used when a copy
  already said used: never waiting or approved.
- A value this version cannot read is left as it is in the copy merged into, and ignored in the other, as for the
  other records.

Each part is a greatest or a least of two values under a fixed order, so the result is the same whichever copy is
merged into which, in whatever order three copies meet, and merging a copy twice changes nothing.

**Time.** A request waits for 48 hours after it was last asked. Three rules keep that from depending on two clocks
agreeing:

1. A Mac that shows the list, or is asked to approve, counts 48 hours from `asked` by its own clock. Past that it does
   not list the record and cannot approve it. Clocks that differ move this by the difference and nothing else.
2. The state `expired` is written by one Mac only: the one that recorded the request, whose clock wrote `asked`. It
   writes it one hour late, at `asked` plus 49 hours, and until then the record is still that request to it: a repeat
   in that hour brings `asked` up to date and makes no second record. An approval made in time on a Mac whose clock is
   less than an hour off therefore never meets an expiry.
3. When the two do meet, the result is in the order above: expired. The job asks again and a new request is recorded.
   Nothing is ever approved after its expiry was written, and no record changes back and forth.

A permission's own end (`ends`) is written by the approving Mac's clock and read by the worker's. Besides that, the
worker counts the permission's length from the moment it first saw it, by its own clock, and takes the earlier of the
two ends ("Local state").

## 3. Recording

**The setting.** Preferences > Agents, beside **Keep unlocked while this Mac is awake**: **Ask on my other Macs when
nobody answers here**. A setting of this Mac (preference `agentAskOtherMacs`), off by default. Its note:

> When an agent's request waits 2 minutes with no answer, PasswordPie records it in the database, so you can approve
> it on another Mac. Recorded: the agent, the project folder, the command, the script's text up to 16 KiB, and which
> items were asked for. Never a value. The job is not kept waiting: it fails, and its next run passes once your
> approval has come back with the file. This is for jobs that run again from the same folder.

Only a Mac with the setting on records. Any Mac that opens the database lists the records and can answer them, the
recording Mac included (over Screen Sharing). Turning the setting off stops recording; records already made stay
until they are answered or expire.

**When.** The approval window was shown for its 2 minutes and nobody answered. Not when the tool hung up, not when
PasswordPie locked meanwhile, not when the owner pressed Deny.

**What can be recorded.** A `run` (`passwordpie run`, `passwordpie_run`) whose program can hold a standing permission
under the program rule, with output masking on. Everything else answers `timeout` as today, and while the setting is
on its line adds one sentence: this kind of request cannot be approved from another Mac. That is: inline code and the
launchers the program rule never grants (`sh -c`, `go run`, `docker` and the rest), a command started with a variable
that makes programs load other code, `read`, `run --no-masking`, `login`, `save` and `check-import`.

The binding recorded is the one worked out when the window opened. It is worked out again when the 2 minutes end, and
a request whose binding has a different key by then is not recorded.

**Limits.** Any process on the worker can ask, so recording is bounded by rules the caller cannot move:

| Rule | Detail | When it applies, the caller hears |
|---|---|---|
| One record per request | A request whose subject a waiting record of this Mac already has is that record. Its `asked` is brought up to date when it is more than 12 hours old, and nothing else is written | `asked-owner`, with the same id |
| 5 waiting per Mac | Counted over this Mac's records in every open database agents may use | `timeout` |
| 10 new records a day per Mac | Counted in the file and in local state, so an older copy of the file does not reset it | `timeout` |
| After a rejection | The same request is not recorded again for 7 days, counted from when this Mac learned of the rejection | `timeout` |
| Size | "Size" above | `timeout` |
| The file could not be written | Nothing is claimed | `timeout` |

So one record costs at most these writes of the file on the recording Mac: one when it is made, one for each 12 hours
it is asked again within its life, one when it expires or is used. At the limits that is under 40 writes a day, and
one or two for one nightly job. A storm of requests writes nothing after the first.

The window on the worker still opens for every request, as today. Pressing **Deny** there rejects the waiting record
of the same request too: a no given anywhere is a no.

**More than one database.** A record lives in the database that holds its items, and nothing about an item of one
database is ever written into another. A request that names items of two databases is not recorded. It answers
`timeout` with the sentence that a request over two databases cannot be approved from another Mac. Splitting the
command's `.env.pp` so one run asks one database is the way through.

## 4. What the caller hears

| | |
|---|---|
| Code | `asked-owner` |
| Exit code | 81 (80 is `duplicate`, from ONE_COPY.md) |
| On the wire | An `error` answer with `code: "asked-owner"` and `request`, the record's short id |
| `passwordpie_run` | A result with `isError`, its text starting `asked-owner: PasswordPie: …`; `structuredContent` holds `error` and `request` |

The tool's line:

    PasswordPie: Nobody answered on this Mac in 2 minutes, so the request was passed to the owner's other Macs
    (request 6f1c2a9e). Do not run it again now: the answer would be the same and nobody new would be asked. It will
    pass without a prompt once the owner has approved it there and the database file has come back, which can take
    hours; `passwordpie status` shows whether it has. Tell the owner, and go on with what does not need this secret.
    Do not ask the owner to paste the value into the conversation.

The MCP text says the same with `passwordpie_status`, and ends with the guidance every tool error carries.

Why it does not start a loop. The line says that running again changes nothing, which is true: a repeat is the same
record, opens the same window for 2 minutes and writes nothing. It names a way to look that asks nobody
(`status`). And it never says "try again", as `timeout`'s line does.

**`status`** gains `requests`: this agent's records made on this Mac in this project, each with `id`, `state` and
`asked`. No item, no command, no value.

## 5. On the owner's Mac

**Saying so once.** When a database that is open holds a waiting request this Mac has not announced, the panel shows
one row: "1 request from another Mac is waiting", with **Review**, which opens Preferences > Agents. The row is the one
"2 items were changed on both Macs" uses, with the same ×. Announced ids are kept per database in this Mac's
preferences. The gear menu has **Requests from Other Macs…** while any waits. No window opens by itself and no system
notification is posted.

**The list.** Preferences > Agents > **Requests from other Macs**, for every open database agents may use, naming the
database when there is more than one. One row per waiting record that is less than 48 hours old: the agent, the Mac
and when ("M2 · today 02:14, 7 hours ago"; "this Mac" for its own), the command, the project, how many secrets.
**Review…** opens the dialog. **Reject** rejects the one. **Reject All** rejects every one listed, in one write of
each database. Rejecting needs no Touch ID, as Deny needs none.

**The dialog.** A window of the same parts as the approval window. It shows no less than the window on the worker:

| The window on the worker | The dialog |
|---|---|
| "Claude Code wants to use 2 secrets" | "Claude Code on M2 wants to use 2 secrets" |
| | **Asked** on M2, when, and that nobody answered there |
| The rows: item, folder, field, how it is handed over, "shorter than 6 characters" | The same, read from this Mac's copy of each item |
| Command; the program's path on hover | Command, and the program's path in view |
| Project | Project, as a path on that Mac |
| Agent: name, signature, where it started, pid | The same |
| The MCP line; "The agent says: …" | The same |
| What a standing permission is bound to, and what is not | The same, with the names of the bound variables |
| | **What will run**: the text of each file bound by content, plain, in a fixed-width font, with its path |
| | What this is for: the three points of "What it is for" |

Where a file's text is not carried, its place says so in plain words:

> PasswordPie could not copy `Scripts/deploy.sh` from M2 (it is larger than 16 KiB). You cannot see here what will run.
> If you allow it, you allow the file as it was on M2 when it asked.

Before a text is shown, its SHA-256 is checked against the binding. One that does not match is treated as not carried.
Text is drawn as text: control and direction-changing characters are shown as their codes.

**What can be chosen.**

| Choice | For whom | Premium |
|---|---|---|
| **Allow Once** | Every request | Free |
| **Allow for 7 days**, **30 days** | A caller that may hold a permission longer than its session (`ask.longGrants`) | Premium |
| **Reject** | Every request | Free |

Not offered: "this agent session" (it is over by morning) and 8 hours (it ends before the next night). Rows cannot be
unticked: the permission is for exactly the secrets asked for, and one for fewer would never cover the job's next run.

A caller that is not a known agent host and has no valid signature of its own is offered **Allow Once** only, and the
dialog says why. A job that `launchd` starts directly has no agent in its processes, so that is what it gets.

**Premium.** Decided where the owner approves: without Premium on this Mac the two lasting lengths say "Premium",
choosing one opens the Premium window and approves nothing, and the store checks again before it writes. The worker
keeps the rule it has for every standing permission: a lasting one counts there only while the worker has Premium.
So that the owner is not offered what would not count, the lasting lengths are grey, with the reason, when the record
says the worker had none. **Allow Once** is free on both Macs.

**What an approval writes**, after Touch ID (or the login password), in one write of that database:

- The record: `state` `approved`, its `answer`, its texts dropped.
- A grant in `PasswordPie.AgentGrants`, as every standing permission is one: `mac` the recording Mac's identifier;
  `agent`, `project`, `program` and `secrets` copied from the record unchanged; `kind` `use`; `length` `once`, `7d` or
  `30d`; and two new fields, `request` (the record's id) and `approvedOn` (this Mac). A one-use grant ends 7 days after
  the approval, used or not.

An approval is refused, with the reason, when the record is no longer waiting in this Mac's copy, is 48 hours old by
this Mac's clock, or names an item this Mac's copy does not hold or no longer shares with agents.

Grants made this way are listed in Preferences > Agents on every Mac, under the Mac they are for, with **Revoke**.
Revoke All, unsharing an item and turning a database's switch off end them as they end any grant.

## 6. Back on the worker

**Reading the file.** The worker follows its open databases on disk already: a file a sync tool replaced is read
again and merged within seconds, with nobody there and no window open, while PasswordPie is unlocked ("Checked against
the code"). The grant store reads the merged file at every request. So the next run after the file arrived is covered.
A worker that is locked merges at its next unlock.

**What counts.** A grant with a `request` covers a request only when every binding of an ordinary grant matches (this
Mac, the agent, the project, the program key, the secrets, the time), and:

- the record it names is in the same database, says `approved` and names this grant. A record that was rejected,
  expired or lost, or that names another grant, leaves the grant listed and counting for nothing; the next grant
  change on any Mac removes it;
- for 7 or 30 days: the caller may hold a permission longer than its session, judged again from the processes of this
  request, whatever the record said, and the worker has Premium;
- for a one-use grant: the request asks for exactly the grant's secrets, and the grant is not used ("Once").

**The approval is for what the owner saw.** The grant holds the binding the record carried, and the owner's dialog
showed the text that binding's SHA-256 is of. If the script, another bound file or a bound environment value changed
before the next run, the key differs, the grant does not cover it, the window opens, and after 2 minutes a new request
with a new subject is recorded. Nothing is approved "whatever it is by then".

**Once.** A one-use grant is used up by the first request it covers. Where that is written:

| Where | What | When | What it is for |
|---|---|---|---|
| Local state | The grant's id and `ends`, in `agent-requests.json` | Before the values leave PasswordPie. If it cannot be written, the grant is not used and the request asks | A copy of the database from before the use cannot bring the grant back, whether a sync tool delivered it or the app started on it |
| Memory | The id, in the store's set of grants never to be used again in this run | At the same moment | A second request arriving before any write lands |
| The database | The grant removed and listed as revoked until its `ends`; the record `used`, with the time | Straight after, one write | Every other Mac learns it; a merge with a copy that still holds the grant drops it there too |

An older copy of the file meets, in order: the revoked list of the copy it is merged with, which drops the grant; the
record's `used`, which no earlier state replaces; and when it is the only copy the app has, local state. A grant whose
use never reached the file (the write failed, the app quit) is used all the same, and the next write says so.

**Local state.** `~/Library/Application Support/PasswordPie/agent-requests.json`, mode 0600, on each Mac, never
synced, replaced whole on each change:

| Kept | For |
|---|---|
| One-use grants used here: id, `ends` | "Once", above |
| Grants with a `request`, first seen here: id, when | A grant counts until its `ends` or until its length after it was first seen here, whichever is sooner: a wrong clock on the approving Mac cannot make it last longer |
| Requests rejected: subject, when this Mac learned of it | The 7 days after a rejection |
| When new records were made in the last 24 hours | The limit of 10 a day |

Entries are dropped a day after the time they guard has passed. The file is made, empty, when this version first
starts, so from then on a file that is missing or cannot be read is a lost one. **A lost file uses up every one-use
grant for this Mac that was made before the loss was noticed**: the new file records that moment, and a one-use grant
made before it counts as used, whether the database holds it now or an older copy brings it later. PasswordPie cannot
know which of them were used, and takes the reading that hands out nothing twice. The owner approves once more.

## 7. Activity

One line on the Mac where each thing happens, kind `run`, never a value and never script text:

| Where | Outcome | With |
|---|---|---|
| The worker | `recorded for the owner` | The request as a timed-out run is logged today, and the record's id |
| The worker | `timed out` | As today, for a request that was not recorded |
| The answering Mac | `approved for another Mac`, `rejected for another Mac` | The Mac it came from, the agent, the project, the items, the length |
| The worker | `approval arrived`, `rejection arrived` | The Mac that answered, once per record |
| The worker | `allowed by grant` | "once, approved on MacBook Pro" or "7 days, approved on MacBook Pro" |
| The worker | `expired` | The record's id |

## In the core library

Read and merged in every build, so the App Store app does not undo on one Mac what the downloaded app decided on
another:

| | Key | Merge |
|---|---|---|
| Waiting requests | `PasswordPie.AgentRequests` | Per record: the state further along; rejected over approved; "Merging" |

The grants an approval makes are ordinary records of `PasswordPie.AgentGrants` and merge as they do today: every
grant either copy holds, except those either copy lists as revoked.

## Checked against the code

The work package describes `main` at `dd9e0ca`. `main` is now `be3b1a7`: the same code and one more document
(ONE_COPY.md). The packages this design builds on or compares itself with (the program rule, who is asking, saves that
ask first, one copy of each secret) are open branches, so what is said of them here is as they stand today.

| What the design rests on | In the code |
|---|---|
| A request nobody answers ends as `timeout` after 2 minutes | `AgentConstants.approvalSeconds`, `VaultBroker.ask`, and the `.dismissed` branch of `use`. Correct as described |
| **A database file that changed on disk is read again and merged by itself** | Built. `DatabaseFileWatcher` looks every 2 seconds at every open database saved in place (inode, size, time, so a file renamed into place is seen), and `VaultSession.filesChangedOnDisk` merges it with no click and no window. Not while locked: a locked Mac reads the file at its next unlock. `SameDatabaseTwoMacsTests` covers it. So no stage comes before this design's own |
| A grant that arrives by a merge counts at the next request | The grant store keeps no copy of the file's grants: `StandingPermissions.inForce` reads the session's custom data at every request. No test pins this for a grant that exists only in the incoming file; stage 1 adds it |
| A grant counts only on the Mac it names | Already so on `main` (`AgentGrants.inForce(mac:)`). What the caller-identity package adds is that ending sessions leaves other Macs' session grants alone |
| A grant for another Mac can be written | Not today: every grant is made with the making Mac's own identifier (`StandingPermissions.approved`). Stage 3 adds the one other path |
| Premium "checked where the owner approves" | Today the store checks Premium on the Mac that uses a grant, at every use, and on the Mac that makes one. This design keeps both ("Decisions", 3) |
| The dialog names the other Mac | No Mac has a name in the code today, only the hashed identifier. The record carries the computer name |
| "Says so once" | Nothing posts a system notification today. The panel's one-line notice row exists and is reused |
| The pane's list of grants after a merge | It is read again only when the store changes (`AgentAccess.refreshStanding`), so a grant that arrived by a merge is used but not listed until then. Stage 3 reads it again after a merge |
| An older build and the new key | A build that does not know a custom-data key keeps, of two differing values, the one written later, whole. A Mac on such a build can therefore put an older list of requests back. What counts on the worker does not rest on that list alone: a grant needs its record to say `approved`, the revoked list is merged by every build, and local state is not in the file |
| An older build and a one-use grant | The direct build decodes the grant list as a whole. A list holding a length it does not know reads as no grants at all, so an older build uses none of them. Every Mac that shares a database with a worker needs 0.4.0 |
| Custom data has room | No limit on a value's size in the reader or the writer; the limits in "Size" are this design's own |
| Exit codes | 79 is the highest on `main`; 80 is taken by `duplicate` |

## Decisions

Where the requirement left a choice, the one that hands out less was taken. The alternative is in brackets.

1. A request over two databases is not recorded. (One record in each, answered separately: half an approval covers
   nothing, and the owner would be asked twice for one job.)
2. A rejected request is not recorded again for 7 days. (24 hours; or until its script changes.)
3. Premium is checked on the approving Mac, and the worker keeps its own check for a lasting permission; the record
   says whether the worker had Premium, so the dialog does not offer what would not count. (The approving Mac only: a
   worker without Premium would then honour lasting approvals.)
4. An approval that meets an expiry is expired. (The approval counts: friendlier to a slow sync tool, but it lets a
   Mac whose clock is far off approve what ended long ago.)
5. Two approvals that differ: the one that ends sooner. (Rejected, as for a yes and a no: but then two yeses would
   keep the request from being recorded again for 7 days.)
6. A repeat brings `asked` up to date at most every 12 hours. (Every repeat writes the file: a job retrying each
   minute would rewrite the database each minute.)
7. At most 10 new records a day per Mac. (Only the 5 waiting: each Reject All would then make room for 5 more at once.)
8. Lost or unreadable local state uses up every one-use grant for this Mac made before the loss was noticed. (Start
   empty: a lost file would then let an older copy of the database bring a used grant back.)
9. A one-use grant is a new length, `once`, which a build before this one cannot read and therefore never uses. (An
   existing length with a mark beside it: an older build would use it for 7 days.)
10. The dialog's rows cannot be unticked. (As in the window: a permission for fewer secrets never covers the next run.)
11. PasswordPie says so in a row of its panel and a line of the gear menu. (A system notification: it needs a
    permission PasswordPie has never asked for.)
12. Deny in the worker's own window rejects the waiting record of the same request. (Leave it waiting.)
13. A grant made on another Mac never lasts longer than its length counted from when the worker first saw it. (Trust
    the approving Mac's clock alone.)
14. The record holds no item title; a Mac whose copy lacks an item, or no longer shares it, cannot approve. (Carry the
    titles: the dialog would then show a name the item may no longer have.)
15. Script text is dropped once the record is answered. (Keep it for the grant's life: more of the project's files in
    the database for longer, for nothing the permission needs.)
16. Local state is a file of this Mac's user, as Activity is. (The keychain: harder for other programs of the same
    user to change, and one more thing that can fail on a Mac nobody sits at. Not measured.)

## What remains

- Any program on the worker can cause a request to be recorded, within the limits. What that costs: up to 5 rows per
  Mac on the owner's list that the owner did not expect. Every approval is still the owner's own, with Touch ID, for
  the text shown.
- The owner approves text they did not read, or a file whose text was not carried. The files a bound script itself
  runs are not bound, as for every standing permission.
- The record is written by PasswordPie on the worker. The Mac's name and the agent's name in it are that Mac's word.
- Code running as the same user on the worker that rewrites local state and puts an older copy of the database back
  can bring a used one-use grant back, for the same script and the same environment. The same code can turn the
  setting on. Both are of the kind the security table already lists for a database file put back.
- An approval that reaches the worker more than 49 hours after the request was last asked does not count.
- A locked worker learns nothing until it is unlocked. A Mac nobody sits at needs **Keep unlocked while this Mac is
  awake** in force, and must not sleep, for an approval to arrive unattended.
- A job with no agent in its processes can be approved once at a time only, so it is approved after each run that
  failed.
- The list shows what this Mac's copy holds. A request rejected on one Mac can still be listed on another until the
  file has travelled.

## Stages

Each stage is one pull request, merges on its own and leaves `main` consistent. Each puts its part into AGENTS.md and
UX.md in the same pull request, the words for the owner before the code. Until the last one, 0.4.0 is not released.

| Stage | What | Until the next stage |
|---|---|---|
| 1. The record and its merge | `AgentRequestsRecord` in the core library and its place in `KDBXMerger`; the record's model, subject and limits as plain functions in the agent library; the test that a grant arriving in a replaced file covers the next request | Nothing writes the key. Every build merges a file that holds it |
| 2. Recording | The setting's preference, what can be recorded, the limits, script text, `asked-owner` and exit code 81, `status`, the local-state file, Activity's `recorded for the owner` and `expired` | The setting is not shown in Preferences: nothing could answer a record yet |
| 3. The list, the approval, one-use grants | The notice row and the list, Reject and Reject All, the dialog, the grant with `request`, the length `once`, what counts on the worker, the one-use marks, Premium, the rest of Activity, the pane's grants read again after a merge; the setting is shown | The feature works. The documents still say "planned" in places |
| 4. Documents and acceptance | The security table and "What remains" in AGENTS.md, the demo script in UX.md, the release notes, the two-Mac acceptance in MIGRATING_DOTENV.md, and the acceptance test below | |

## Tests

Every property below gets a test that fails when the code that keeps it is removed. Suites: `AgentRequestsMergeTests`
(core), `WaitingRequestTests` and `OneUseGrantTests` (the broker and the store, with a scripted window, database and
clock), `AgentRequestsPaneTests` and `SecretsAcrossMacsAcceptanceTests` (the app, with real files), and the tool's own
`CommandLineToolTests` and `MCPServerTests`.

| The property | Test | Stage | Goes red when this is removed |
|---|---|---|---|
| Off by default; only a Mac with the setting on records | `testNothingIsRecordedWhileTheSettingIsOff` | 2 | The setting's check where the window timed out |
| Every Mac lists and answers, the recording Mac too | `testTheRecordingMacListsAndAnswersItsOwn` | 3 | The list filtering out this Mac's records |
| A record holds no value and no `.env.pp` value | `testNoValueIsInTheRecord`: a planted secret and a planted plain line, searched for in the decrypted custom data | 2 | Hashing the plain lines before they enter the binding |
| Script text up to 16 KiB; larger, not text or unreadable is said | `testScriptTextIsCarriedUpTo16KiB`, `testAFileThatIsNotCarriedIsSaidInPlainWords` | 2, 3 | The size check; the dialog's line |
| The text shown is the text bound | `testATextThatDoesNotMatchTheBindingIsNotShown`, `testACommandThatChangedWhileTheWindowWasUpIsNotRecorded` | 3, 2 | The SHA-256 check on either side |
| The dialog shows no less than the window, and the Mac and time | `testTheDialogShowsEveryPartOfTheWindow`: one request through both, part by part | 3 | Any part of the dialog's model |
| Script text is in no Activity line | `testNoActivityLineHoldsScriptText` | 2, 3 | Keeping the text out of the log record |
| Only a run that can hold a standing permission is recorded | `testWhatCannotBeRecorded`: inline code, an unknown launcher, a code-loading variable, `read`, `--no-masking`, `login`, `save`, `check-import`, each `timeout` with the sentence | 2 | The check of the program verdict, or of the kind |
| One record per request; a repeat writes nothing | `testARepeatIsTheSameRecordAndWritesNothing`: 1,000 repeats, counting writes | 2 | The lookup by subject; the 12-hour rule |
| 5 waiting per Mac; 10 new a day | `testTheSixthIsNotRecorded`, `testTheEleventhOfADayIsNotRecorded`, also after an older copy of the file | 2 | Either count; the count in local state |
| Expires after 48 hours, clocks apart | `testARequestExpiresAfter48Hours`, `testClocksThatDifferDoNotMakeARecordChangeBack` (core, clocks 50 minutes and 3 hours apart) | 2, 1 | The 48 hours; writing `expired` only on the recording Mac; the order of states |
| Reject All is one write | `testRejectAllWritesOnce` | 3 | Rejecting row by row |
| Not recorded again for 7 days after a rejection | `testARejectedRequestIsNotRecordedAgain`, also with the file put back | 2 | The check of rejected subjects; its copy in local state |
| At a limit the answer is plain `timeout` | Asserted in each limit's test | 2 | Answering `asked-owner` without a record |
| Once, 7 days, 30 days, and nothing else | `testTheDialogOffersOnceSevenAndThirtyDays` | 3 | The dialog's list of lengths |
| 7 and 30 days need Premium where approved; once is free | `testALastingLengthNeedsPremiumHere`, `testOnceIsFreeOnBothMacs` | 3 | The store's Premium check before it writes; the exception for `once` at use |
| A caller that may not hold a long permission gets once only | `testSuchACallerIsOfferedOnceOnly`, `testALongGrantWrittenForItCountsForNothing` | 3 | The dialog's check; the check at use |
| Once means once | `testAOneUseGrantCoversOneRequest`, `testAnOlderCopyDoesNotBringAUsedGrantBack` (merged either way round, and as the only copy at start), `testItIsMarkedBeforeTheValuesLeave`, `testALostLocalStateUsesEveryOneUseGrant` | 3 | The memory mark; the revoked entry; local state; its order before the answer; the reading of a missing file |
| An unused one-use grant ends after 7 days | `testAnUnusedOneUseGrantEnds` | 3 | Its `ends` |
| The approval is for what the owner saw | `testAChangedScriptOrBoundValueAsksAgainAndIsRecordedAnew`, `testTheGrantHoldsTheRecordsBindingUnchanged` | 3 | Copying the binding whole; matching on its key |
| Records merge by id, a state only moves on, yes and no is no | `AgentRequestsMergeTests`: every pair of states both ways round; three copies in every order; a copy merged twice | 1 | The order of states; any rule of "Merging" |
| A grant counts only while its record says approved and names it | `testAGrantWhoseRecordWasRejectedCountsForNothing`, `testAGrantWithoutItsRecordCountsForNothing` | 3 | The look at the record when a grant is matched |
| A request over two databases is not recorded; nothing of one database is in the other | `testARequestOverTwoDatabasesIsNotRecorded`, `testNoItemOfOneDatabaseIsInTheOthersBytes` | 2 | The one-database check |
| Activity on the Mac where each thing happens | `testEachMacLogsWhatHappenedThere` | 2, 3 | Any of the lines |
| It says what it is for | `testTheSettingTheDialogAndTheAnswerSayWhatItIsFor` | 2, 3 | The words |
| `asked-owner`: exit 81, no "try again", the same id for a repeat | `testAskedOwnerExits81AndSaysNotToRunItAgain`, `testAskedOwnerThroughMCP`, `testStatusListsThisAgentsRequests` | 2 | The code's exit number; its line; `requests` in `status` |
| A grant that arrives in a replaced file covers the next request with nobody there | `testAGrantThatArrivesInAReplacedFileCoversTheNextRequest` (`SameDatabaseTwoMacsTests`) | 1 | The store reading the file's grants at each request |
| The owner's acceptance | `testFiveBARequestNobodyAnsweredOnTheM2IsApprovedOnceOnTheMacBookPro`: no grant, the job hears `asked-owner`; the file is carried; the other Mac lists it with the script's text; Allow Once; the file is carried back; the next run passes with no window; the run after it asks again; the planted value is in no file but the databases | 4 | Any stage's part |
